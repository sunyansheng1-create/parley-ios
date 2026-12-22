package com.hkkaifu.parley

import android.content.Context
import com.huawei.hms.aaid.HmsInstanceId
import com.huawei.hms.push.HmsMessageService
import com.huawei.hms.push.RemoteMessage
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject
import org.matrix.rustcomponents.sdk.HttpPusherData
import org.matrix.rustcomponents.sdk.PushFormat
import org.matrix.rustcomponents.sdk.PusherIdentifiers
import org.matrix.rustcomponents.sdk.PusherKind

/** Huawei Push Kit: the only thing that reliably wakes a Huawei phone with the screen off. */
object Hms {
    const val APP_ID = "120389383"
    private const val PUSH_URL = "https://im.koifortune.top/_matrix/push/v1/notify"
    private const val PUSH_APP = "com.hkkaifu.parley.hms"

    private fun prefs(ctx: Context) = ctx.getSharedPreferences("hms", Context.MODE_PRIVATE)

    fun token(ctx: Context): String? = prefs(ctx).getString("token", null)

    fun status(ctx: Context): String {
        val p = prefs(ctx)
        val t = p.getString("token", null)
        val base = if (t != null) "华为推送：已注册" else "华为推送：未注册（${p.getString("err", "尚未尝试")}）"
        val last = p.getString("last", null)
        val core = runCatching {
            val i = ctx.packageManager.getPackageInfo("com.huawei.hwid", 0)
            i.versionName ?: "?"
        }.getOrDefault("未找到")
        val notif = runCatching {
            androidx.core.app.NotificationManagerCompat.from(ctx).areNotificationsEnabled()
        }.getOrDefault(true)
        val tail = if (t != null) "，令牌尾号 ${t.takeLast(6)}" else ""
        val info = "\nHMS Core：$core，应用通知：${if (notif) "开" else "关"}$tail"
        return if (last != null) "$base$info\n最近一次：$last" else "$base$info\n还没有收到过推送"
    }

    /** Remember the last thing a push did (shown in the background-settings dialog, for diagnosis). */
    fun note(ctx: Context, text: String) {
        val at = java.text.SimpleDateFormat("MM-dd HH:mm:ss", java.util.Locale.getDefault()).format(java.util.Date())
        prefs(ctx).edit().putString("last", "$at $text").apply()
    }

    /** Ask HMS Core for a push token (needs the network and Huawei Mobile Services on the phone). */
    fun fetchToken(ctx: Context) {
        Thread {
            try {
                val t = HmsInstanceId.getInstance(ctx).getToken(APP_ID, "HCM")
                if (!t.isNullOrEmpty()) onToken(ctx, t)
                else prefs(ctx).edit().putString("err", "暂未取得令牌").apply()
            } catch (e: Throwable) {
                prefs(ctx).edit().putString("err", e.message ?: e.javaClass.simpleName).apply()
            }
        }.apply { isDaemon = true; name = "parley-hms" }.start()
    }

    fun onToken(ctx: Context, token: String) {
        val old = token(ctx)
        prefs(ctx).edit().putString("token", token).remove("err").apply()
        if (old != token) prefs(ctx).edit().putBoolean("pusher", false).apply()
        if (Matrix.phase.value == Phase.LoggedIn) {
            Calls.registerDevice()
            registerPusher(ctx)
        }
    }

    /** Matrix pusher: the homeserver notifies our gateway, which forwards a wake-up through Huawei Push. */
    fun registerPusher(ctx: Context) {
        val t = token(ctx) ?: return
        Matrix.scope.launch {
            val c = Matrix.client ?: return@launch
            runCatching {
                c.setPusher(
                    identifiers = PusherIdentifiers(pushkey = t, appId = PUSH_APP),
                    kind = PusherKind.Http(
                        data = HttpPusherData(url = PUSH_URL, format = PushFormat.EVENT_ID_ONLY, defaultPayload = "{}")
                    ),
                    appDisplayName = "Parley",
                    deviceDisplayName = android.os.Build.MODEL ?: "Android",
                    profileTag = null,
                    lang = "zh",
                    append = false,
                )
                prefs(ctx).edit().putBoolean("pusher", true).apply()
            }
        }
    }
}

class HmsService : HmsMessageService() {
    override fun onNewToken(token: String?) {
        if (token.isNullOrEmpty()) return
        Hms.onToken(applicationContext, token)
    }

    override fun onMessageReceived(message: RemoteMessage?) {
        val ctx = applicationContext
        val data = runCatching { JSONObject(message?.data ?: "{}") }.getOrDefault(JSONObject())
        val type = data.optString("type")
        Hms.note(ctx, "收到推送 $type")
        if (!ctx.getSharedPreferences("session", Context.MODE_PRIVATE).contains("s")) return
        // Keep the CPU awake while we handle this (Huawei freezes the process right after the callback).
        runCatching {
            ctx.getSystemService(android.os.PowerManager::class.java)
                .newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "parley:hms").acquire(30_000)
        }
        Notifier.ensureChannels(ctx)
        if (type == "incoming") {
            // Ring right away, straight from the push payload: no need to wait for the Matrix session.
            val name = data.optString("caller_name").ifEmpty { Config.shortName(data.optString("caller_id")) }
            Notifier.incomingCall(ctx, name)
            Hms.note(ctx, "已弹出来电通知 $name")
        } else if (type == "cancel") {
            Notifier.cancelCall(ctx)
            Hms.note(ctx, "对方已取消来电")
        }
        runCatching { KeepAliveService.start(ctx) }
        Matrix.scope.launch {
            // The process may have just been started by this push: wait for the session to come up.
            var waited = 0
            while (Matrix.phase.value == Phase.Loading && waited < 150) { delay(100); waited++ }
            if (Matrix.phase.value != Phase.LoggedIn) return@launch
            Matrix.resumeSync()
            if (type == "incoming") {
                // The call is already registered on the server; fetch it and start ringing.
                for (i in 0 until 12) {
                    Calls.pollPending()
                    if (Calls.phase.value != CallPhase.Idle) break
                    delay(1000)
                }
            } else {
                delay(8000) // give sync time to deliver the new message before the process is frozen again
            }
        }
    }
}
