package com.hkkaifu.parley

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** All notifications of the app. */
object Notifier {
    const val CH_MSG = "messages"
    const val CH_CALL = "calls"
    const val CH_SVC = "service"
    const val ID_SVC = 1
    const val ID_CALL = 2001

    fun ensureChannels(ctx: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CH_MSG, "消息", NotificationManager.IMPORTANCE_HIGH))
        nm.createNotificationChannel(
            NotificationChannel(CH_CALL, "来电", NotificationManager.IMPORTANCE_HIGH).apply {
                setSound(null, null)          // the call manager rings by itself
                enableVibration(false)
            }
        )
        nm.createNotificationChannel(NotificationChannel(CH_SVC, "后台运行", NotificationManager.IMPORTANCE_MIN))
    }

    private fun openApp(ctx: Context, roomId: String?, call: Boolean = false): PendingIntent {
        val i = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            if (roomId != null) putExtra("roomId", roomId)
            if (call) putExtra("call", true)
        }
        return PendingIntent.getActivity(
            ctx, if (call) 7 else (roomId?.hashCode() ?: 0), i,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun serviceNotification(ctx: Context): Notification =
        NotificationCompat.Builder(ctx, CH_SVC)
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle("Parley 正在运行")
            .setContentText("保持连接，以便及时收到消息和来电")
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setContentIntent(openApp(ctx, null))
            .build()

    fun message(ctx: Context, roomId: String, title: String, text: String) {
        if (!NotificationManagerCompat.from(ctx).areNotificationsEnabled()) return
        val n = NotificationCompat.Builder(ctx, CH_MSG)
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setAutoCancel(true)
            .setContentIntent(openApp(ctx, roomId))
            .build()
        runCatching { NotificationManagerCompat.from(ctx).notify(roomId.hashCode(), n) }
    }

    fun cancelRoom(ctx: Context, roomId: String) {
        NotificationManagerCompat.from(ctx).cancel(roomId.hashCode())
    }

    fun incomingCall(ctx: Context, caller: String) {
        val full = openApp(ctx, null, call = true)
        val n = NotificationCompat.Builder(ctx, CH_CALL)
            .setSmallIcon(android.R.drawable.stat_sys_phone_call)
            .setContentTitle(caller)
            .setContentText("Parley 语音来电")
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setOngoing(true)
            .setAutoCancel(false)
            .setFullScreenIntent(full, true)
            .setContentIntent(full)
            .build()
        runCatching { NotificationManagerCompat.from(ctx).notify(ID_CALL, n) }
    }

    fun cancelCall(ctx: Context) {
        NotificationManagerCompat.from(ctx).cancel(ID_CALL)
    }
}

/** Keeps the process alive in the background: Matrix sync keeps running and incoming calls are polled. */
class KeepAliveService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var loop: Job? = null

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
        loop = scope.launch {
            while (true) {
                if (Matrix.phase.value == Phase.LoggedIn) Calls.pollPending()
                delay(2000)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onDestroy() {
        loop?.cancel()
        scope.coroutineContext[Job]?.cancel()
        super.onDestroy()
    }

    companion object {
        fun start(ctx: Context) {
            runCatching { ContextCompat.startForegroundService(ctx, Intent(ctx, KeepAliveService::class.java)) }
        }

        fun stop(ctx: Context) {
            runCatching { ctx.stopService(Intent(ctx, KeepAliveService::class.java)) }
        }
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // The Application object (and with it the stored session) is created before this runs.
        if (context.getSharedPreferences("session", Context.MODE_PRIVATE).contains("s")) {
            KeepAliveService.start(context)
        }
    }
}
