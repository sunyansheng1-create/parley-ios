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
    const val CH_CALL = "calls4"
    const val CH_SVC = "service2"
    const val ID_SVC = 1
    const val ID_CALL = 2001

    fun ensureChannels(ctx: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CH_MSG, "消息", NotificationManager.IMPORTANCE_HIGH))
        runCatching { nm.deleteNotificationChannel("calls") }
        runCatching { nm.deleteNotificationChannel("calls2") }
        runCatching { nm.deleteNotificationChannel("calls3") }
        nm.createNotificationChannel(
            NotificationChannel(CH_CALL, "来电", NotificationManager.IMPORTANCE_HIGH).apply {
                // The system itself plays the ringtone (a 30 s tone shipped with the app, looped by FLAG_INSISTENT
                // when we post the notification): it keeps ringing even when the phone freezes our process, and it
                // is also what a Huawei Push *notification message* uses when the app is not running at all.
                description = "语音来电提醒"
                setSound(
                    android.net.Uri.parse("android.resource://" + ctx.packageName + "/" + R.raw.ring),
                    android.media.AudioAttributes.Builder()
                        .setUsage(android.media.AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                        .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
                )
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 800, 700, 800, 700)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                setBypassDnd(true)
            }
        )
        nm.createNotificationChannel(NotificationChannel(CH_SVC, "后台运行", NotificationManager.IMPORTANCE_LOW))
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
            .setPriority(NotificationCompat.PRIORITY_LOW)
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

    /** The dedicated call screen: declared show-when-locked + turn-screen-on, so it can appear over the lock screen. */
    private fun openCall(ctx: Context): PendingIntent {
        val i = Intent(ctx, CallActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NO_USER_ACTION
        }
        return PendingIntent.getActivity(ctx, 8, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun incomingCall(ctx: Context, caller: String) {
        val full = openCall(ctx)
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
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setTimeoutAfter(60_000)
            .build()
        n.flags = n.flags or Notification.FLAG_INSISTENT or Notification.FLAG_NO_CLEAR
        runCatching { NotificationManagerCompat.from(ctx).notify(ID_CALL, n) }
    }

    fun cancelCall(ctx: Context) {
        NotificationManagerCompat.from(ctx).cancel(ID_CALL)
    }
}


