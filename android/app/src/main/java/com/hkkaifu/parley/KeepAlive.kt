package com.hkkaifu.parley

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Records when the system froze the app in the background (gaps in the 2 s polling loop). */
object Diag {
    private fun p(ctx: Context) = ctx.getSharedPreferences("diag", Context.MODE_PRIVATE)

    fun gap(ctx: Context, ms: Long) {
        val pr = p(ctx)
        pr.edit()
            .putInt("freezes", pr.getInt("freezes", 0) + 1)
            .putLong("lastGapMs", ms)
            .putLong("lastGapAt", System.currentTimeMillis())
            .apply()
    }

    fun summary(ctx: Context): String {
        val pr = p(ctx)
        val n = pr.getInt("freezes", 0)
        val pm = ctx.getSystemService(PowerManager::class.java)
        val ign = runCatching { pm.isIgnoringBatteryOptimizations(ctx.packageName) }.getOrDefault(false)
        val sb = StringBuilder()
        sb.append("电池优化：").append(if (ign) "已忽略（好）" else "未忽略（请打开）").append('\n')
        sb.append(Hms.status(ctx)).append('\n')
        sb.append("后台被系统冻结次数：").append(n)
        if (n > 0) {
            val at = SimpleDateFormat("MM-dd HH:mm:ss", Locale.getDefault()).format(Date(pr.getLong("lastGapAt", 0)))
            sb.append("\n最近一次：").append(at).append("，停了 ").append(pr.getLong("lastGapMs", 0) / 1000).append(" 秒")
        }
        return sb.toString()
    }
}

/** A silent, endless audio stream: phones such as Huawei do not freeze apps that are playing audio. */
object SilentAudio {
    @Volatile private var running = false
    private var thread: Thread? = null

    @Synchronized
    fun start() {
        if (running) return
        running = true
        thread = Thread {
            var track: AudioTrack? = null
            try {
                val rate = 8000
                val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
                track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder().setSampleRate(rate)
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build()
                    )
                    .setBufferSizeInBytes(maxOf(min, 4096) * 2)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()
                track.setVolume(0f)
                track.play()
                val buf = ShortArray(maxOf(min, 4096))
                while (running) track.write(buf, 0, buf.size)
            } catch (e: Throwable) {
                // ignore: best effort
            } finally {
                runCatching { track?.stop() }
                runCatching { track?.release() }
                running = false
            }
        }.apply { isDaemon = true; name = "parley-silence"; start() }
    }

    @Synchronized
    fun stop() {
        running = false
        thread = null
    }
}

/** Wakes the app up every minute even when the process was frozen or killed, and checks for calls. */
object Watchdog {
    private const val EVERY_MS = 60_000L

    private fun pi(ctx: Context): PendingIntent =
        PendingIntent.getBroadcast(
            ctx, 91, Intent(ctx, WatchdogReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    fun schedule(ctx: Context) {
        val am = ctx.getSystemService(AlarmManager::class.java) ?: return
        val at = System.currentTimeMillis() + EVERY_MS
        runCatching {
            // An "alarm clock" alarm is exempt from Doze and app-standby, and may start a foreground service.
            val show = PendingIntent.getActivity(
                ctx, 92, Intent(ctx, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            am.setAlarmClock(AlarmManager.AlarmClockInfo(at, show), pi(ctx))
        }
    }

    fun cancel(ctx: Context) {
        runCatching { ctx.getSystemService(AlarmManager::class.java)?.cancel(pi(ctx)) }
    }
}

class WatchdogReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!context.getSharedPreferences("session", Context.MODE_PRIVATE).contains("s")) return
        Watchdog.schedule(context)
        KeepAliveService.start(context)
        val pending = goAsync()
        Matrix.scope.launch {
            try {
                var waited = 0
                while (Matrix.phase.value == Phase.Loading && waited < 100) { delay(100); waited++ }
                if (Matrix.phase.value == Phase.LoggedIn) {
                    Matrix.resumeSync()
                    Calls.pollPending()
                }
            } finally {
                pending.finish()
            }
        }
    }
}

/** Keeps the process alive in the background: Matrix sync keeps running and incoming calls are polled. */
class KeepAliveService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var loop: Job? = null
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        Notifier.ensureChannels(this)
        val n = Notifier.serviceNotification(this)
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(Notifier.ID_SVC, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING)
            } else {
                startForeground(Notifier.ID_SVC, n)
            }
        } catch (e: Exception) {
            stopSelf()
            return
        }
        runCatching {
            val pm = getSystemService(PowerManager::class.java)
            wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "parley:keepalive").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
        runCatching {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION")
            wifi = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "parley:wifi").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
        Watchdog.schedule(this)
        loop = scope.launch {
            var last = SystemClock.elapsedRealtime()
            while (true) {
                val now = SystemClock.elapsedRealtime()
                if (now - last > 15_000) Diag.gap(this@KeepAliveService, now - last)
                last = now
                if (Matrix.phase.value == Phase.LoggedIn) {
                    // Silent audio only while no call is going on (a call has real audio of its own).
                    if (Calls.phase.value == CallPhase.Idle) SilentAudio.start() else SilentAudio.stop()
                    Calls.pollPending()
                }
                delay(2000)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Swiping the app away must not stop the background service.
        Watchdog.schedule(this)
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        loop?.cancel()
        scope.coroutineContext[Job]?.cancel()
        SilentAudio.stop()
        runCatching { wake?.takeIf { it.isHeld }?.release() }
        runCatching { wifi?.takeIf { it.isHeld }?.release() }
        super.onDestroy()
    }

    companion object {
        fun start(ctx: Context) {
            runCatching { ContextCompat.startForegroundService(ctx, Intent(ctx, KeepAliveService::class.java)) }
        }

        fun stop(ctx: Context) {
            Watchdog.cancel(ctx)
            runCatching { ctx.stopService(Intent(ctx, KeepAliveService::class.java)) }
        }
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // The Application object (and with it the stored session) is created before this runs.
        if (context.getSharedPreferences("session", Context.MODE_PRIVATE).contains("s")) {
            KeepAliveService.start(context)
            Watchdog.schedule(context)
        }
    }
}
