package com.hkkaifu.parley

import android.content.Context
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import io.livekit.android.ConnectOptions
import io.livekit.android.LiveKit
import io.livekit.android.events.RoomEvent
import io.livekit.android.events.collect
import io.livekit.android.room.Room as LkRoom
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

enum class CallPhase { Idle, Outgoing, Incoming, Active, Ended }

/** Voice calls: the Parley call service (same as iOS) for signalling, LiveKit for the audio. */
object Calls {
    private const val BASE = "https://im.koifortune.top/call/v1"

    val phase = MutableStateFlow(CallPhase.Idle)
    val peerName = MutableStateFlow("")
    val peerId = MutableStateFlow("")
    val muted = MutableStateFlow(false)
    val speaker = MutableStateFlow(false)
    val duration = MutableStateFlow(0)
    val mediaConnected = MutableStateFlow(false)
    val peerStatus = MutableStateFlow("online")
    val endMessage = MutableStateFlow<String?>(null)
    val toast = MutableStateFlow<String?>(null)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var callId = ""
    private var join: Pair<String, String>? = null
    private var room: LkRoom? = null
    private var joining = false
    private var isOutgoing = false
    private var activeSince = 0L
    private var pingJob: Job? = null
    private var tickJob: Job? = null
    private var ringtone: Ringtone? = null
    private val handled = mutableSetOf<String>()
    var appVisible = false

    private val ctx: Context get() = Matrix.ctx

    // ------------------------------------------------------------ HTTP

    private suspend fun api(path: String, method: String = "POST", body: JSONObject? = null, timeoutMs: Int = 8000): Pair<Int, JSONObject>? =
        withContext(Dispatchers.IO) {
            val token = Matrix.accessToken() ?: return@withContext null
            try {
                val conn = URL(BASE + path).openConnection() as HttpURLConnection
                conn.requestMethod = method
                conn.connectTimeout = timeoutMs
                conn.readTimeout = timeoutMs
                conn.setRequestProperty("Authorization", "Bearer $token")
                if (method != "GET") {
                    conn.doOutput = true
                    conn.setRequestProperty("Content-Type", "application/json")
                    conn.outputStream.use { it.write((body ?: JSONObject()).toString().toByteArray()) }
                }
                val code = conn.responseCode
                val text = (if (code < 400) conn.inputStream else conn.errorStream)?.bufferedReader()?.readText() ?: "{}"
                Pair(code, runCatching { JSONObject(text) }.getOrDefault(JSONObject()))
            } catch (e: Exception) {
                null
            }
        }

    /** Tell the call service this phone takes Parley calls (it polls for them; there is no push on Android). */
    fun registerDevice() {
        scope.launch {
            val prefs = ctx.getSharedPreferences("call", Context.MODE_PRIVATE)
            var id = prefs.getString("device", null)
            if (id == null) {
                id = java.util.UUID.randomUUID().toString().replace("-", "") + java.util.UUID.randomUUID().toString().replace("-", "").take(16)
                prefs.edit().putString("device", id).apply()
            }
            val body = JSONObject().put("voip_token", id).put("android", true)
            Hms.token(ctx)?.let { body.put("hms_token", it) }
            api("/device", body = body, timeoutMs = 10000)
        }
    }

    suspend fun unregisterDevice() {
        api("/device", method = "DELETE", timeoutMs = 4000)
    }

    // ------------------------------------------------------------ incoming

    suspend fun pollPending() {
        if (phase.value != CallPhase.Idle) return
        val r = api("/pending", method = "GET", timeoutMs = 5000) ?: return
        if (r.first != 200) return
        val arr = r.second.optJSONArray("calls") ?: return
        for (i in 0 until arr.length()) {
            val c = arr.getJSONObject(i)
            val id = c.optString("call_id")
            if (id.isEmpty() || id in handled) continue
            val callerId = c.optString("caller_id")
            val name = c.optString("caller_name").ifEmpty { Config.shortName(callerId) }
            withContext(Dispatchers.Main) {
                if (phase.value == CallPhase.Idle) onIncoming(id, callerId, name)
            }
            return
        }
    }

    private fun onIncoming(id: String, callerId: String, name: String) {
        begin(id, outgoing = false, who = callerId, name = name)
        phase.value = CallPhase.Incoming
        Notifier.incomingCall(ctx, peerName.value)     // the system rings (insistent notification sound)
    }

    fun answer() {
        if (phase.value != CallPhase.Incoming) return
        stopRing()
        Notifier.cancelCall(ctx)
        val id = callId
        scope.launch {
            for (attempt in 0 until 5) {
                if (id != callId || phase.value != CallPhase.Incoming) return@launch
                val r = api("/$id/accept", timeoutMs = 6000)
                if (r != null && r.first == 200) {
                    val url = r.second.optString("livekit_url")
                    val token = r.second.optString("token")
                    join = Pair(url, token)
                    phase.value = CallPhase.Active
                    activeSince = System.currentTimeMillis()
                    connect()
                    return@launch
                }
                if (r != null && (r.first == 409 || r.first == 404)) {
                    remoteEnded(r.second.optString("reason", "cancelled"))
                    return@launch
                }
                delay(1500)
            }
            teardown("网络太差，无法接通")
        }
    }

    fun decline() {
        if (phase.value != CallPhase.Incoming) return
        val id = callId
        scope.launch { api("/$id/decline", timeoutMs = 5000) }
        teardown("已拒绝")
    }

    // ------------------------------------------------------------ outgoing

    fun start(userId: String, name: String, roomId: String?) {
        if (phase.value != CallPhase.Idle) return
        scope.launch {
            val r = api("/invite", body = JSONObject().put("callee", userId).put("room_id", roomId ?: ""), timeoutMs = 12000)
            if (r == null) { toast.value = "呼叫失败，网络不通或服务器无响应"; return@launch }
            when (r.first) {
                409 -> { toast.value = "对方正在通话中，请稍后再拨"; return@launch }
                422 -> {
                    toast.value = if (r.second.optString("error") == "encrypted")
                        "这个会话开启了端到端加密，无法与对方的 Element 通话。" else "找不到与对方的单聊会话，请先发一条消息再拨打。"
                    return@launch
                }
            }
            val id = r.second.optString("call_id")
            if (r.first != 200 || id.isEmpty()) { toast.value = "呼叫失败，请检查网络后重试"; return@launch }
            begin(id, outgoing = true, who = userId, name = name)
            join = Pair(r.second.optString("livekit_url"), r.second.optString("token"))
            phase.value = CallPhase.Outgoing
            connect()
        }
    }

    // ------------------------------------------------------------ common

    private fun begin(id: String, outgoing: Boolean, who: String, name: String) {
        callId = id
        isOutgoing = outgoing
        handled.add(id)
        peerId.value = who
        peerName.value = name
        phase.value = if (outgoing) CallPhase.Outgoing else CallPhase.Incoming
        muted.value = false
        speaker.value = false
        duration.value = 0
        mediaConnected.value = false
        peerStatus.value = "online"
        endMessage.value = null
        activeSince = 0L
        join = null
        startPing()
        startTick()
    }

    fun hangUp() {
        val id = callId
        val p = phase.value
        if (id.isEmpty() || p == CallPhase.Idle || p == CallPhase.Ended) return
        if (p == CallPhase.Incoming) { decline(); return }
        scope.launch(Dispatchers.IO) {
            for (i in 0 until 4) {
                val r = api("/$id/end", timeoutMs = 5000)
                if (r != null && r.first < 500) break
                delay(1200)
            }
        }
        teardown("通话已结束")
    }

    fun toggleMute() {
        val m = !muted.value
        muted.value = m
        scope.launch { runCatching { room?.localParticipant?.setMicrophoneEnabled(!m) } }
    }

    fun toggleSpeaker() {
        speaker.value = !speaker.value
        applySpeaker()
    }

    private fun applySpeaker() {
        val am = ctx.getSystemService(AudioManager::class.java) ?: return
        val on = speaker.value
        runCatching {
            if (Build.VERSION.SDK_INT >= 31) {
                if (on) {
                    am.availableCommunicationDevices
                        .firstOrNull { it.type == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                        ?.let { am.setCommunicationDevice(it) }
                } else {
                    am.clearCommunicationDevice()
                }
            } else {
                @Suppress("DEPRECATION")
                am.isSpeakerphoneOn = on
            }
        }
    }

    private fun connect() {
        val j = join ?: return
        if (joining || room != null) return
        joining = true
        scope.launch {
            var attempt = 0
            while (attempt < 4 && callId.isNotEmpty() && (phase.value == CallPhase.Active || phase.value == CallPhase.Outgoing)) {
                try {
                    val r = LiveKit.create(ctx.applicationContext)
                    room = r
                    scope.launch {
                        r.events.collect { ev ->
                            if (ev is RoomEvent.Disconnected && room === r && callId.isNotEmpty()) {
                                mediaConnected.value = false
                                room = null
                                joining = false
                                if (phase.value == CallPhase.Active || phase.value == CallPhase.Outgoing) connect()
                            }
                        }
                    }
                    r.connect(j.first, j.second, ConnectOptions(singlePeerConnection = false))
                    r.localParticipant.setMicrophoneEnabled(!muted.value)
                    mediaConnected.value = true
                    joining = false
                    applySpeaker()
                    return@launch
                } catch (e: Throwable) {
                    if (e is kotlinx.coroutines.CancellationException) throw e
                    runCatching { room?.disconnect() }
                    room = null
                    attempt++
                    delay(2000)
                }
            }
            joining = false
            if (callId.isNotEmpty() && phase.value != CallPhase.Idle) {
                toast.value = "语音通道连接失败，请检查网络"
                hangUp()
            }
        }
    }

    private fun startPing() {
        pingJob?.cancel()
        val id = callId
        pingJob = scope.launch {
            var lastOk = System.currentTimeMillis()
            while (id == callId) {
                val app = if (appVisible) "active" else "background"
                val r = api("/$id/ping", body = JSONObject().put("app_state", app).put("net", "good"), timeoutMs = 4000)
                if (id != callId) return@launch
                if (r == null) {
                    if (System.currentTimeMillis() - lastOk > 40_000) { teardown("网络中断，通话已结束"); return@launch }
                } else if (r.first == 404) {
                    remoteEnded("cancelled"); return@launch
                } else if (r.first == 200) {
                    lastOk = System.currentTimeMillis()
                    apply(r.second)
                }
                delay(2000)
            }
        }
    }

    private fun apply(j: JSONObject) {
        peerStatus.value = j.optString("peer", "online")
        val state = j.optString("state")
        if (state == "ended") { remoteEnded(j.optString("reason", "hangup")); return }
        if (state == "active") {
            if (phase.value == CallPhase.Outgoing) {
                phase.value = CallPhase.Active
                connect()
            }
            val d = j.optDouble("duration", -1.0)
            if (d >= 0) activeSince = System.currentTimeMillis() - (d * 1000).toLong()
        }
    }

    private fun remoteEnded(reason: String) {
        val outgoing = isOutgoing
        val text = when (reason) {
            "declined" -> "对方已拒绝"
            "missed" -> if (outgoing) "对方无人接听" else "未接来电"
            "cancelled" -> if (outgoing) "已取消" else "对方已取消"
            "lost" -> "通话因网络中断而结束"
            "busy" -> "对方正在通话中"
            else -> "对方已挂断"
        }
        teardown(text)
    }

    private fun startTick() {
        tickJob?.cancel()
        tickJob = scope.launch {
            while (true) {
                delay(1000)
                if (phase.value == CallPhase.Active && mediaConnected.value && activeSince > 0) {
                    duration.value = ((System.currentTimeMillis() - activeSince) / 1000).toInt().coerceAtLeast(0)
                }
            }
        }
    }

    private fun teardown(message: String?) {
        pingJob?.cancel(); pingJob = null
        tickJob?.cancel(); tickJob = null
        stopRing()
        Notifier.cancelCall(ctx)
        val r = room
        room = null
        joining = false
        join = null
        callId = ""
        mediaConnected.value = false
        runCatching { r?.disconnect() }
        runCatching { r?.release() }
        runCatching { ctx.getSystemService(AudioManager::class.java)?.clearCommunicationDevice() }
        if (phase.value == CallPhase.Idle) return
        phase.value = CallPhase.Ended
        endMessage.value = message ?: "通话已结束"
        scope.launch {
            delay(1500)
            if (phase.value == CallPhase.Ended && callId.isEmpty()) {
                phase.value = CallPhase.Idle
                endMessage.value = null
            }
        }
    }

    // ------------------------------------------------------------ ringing

    private fun startRing() {
        stopRing()
        runCatching {
            val r = RingtoneManager.getRingtone(ctx, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE))
            if (Build.VERSION.SDK_INT >= 28) r.isLooping = true
            r.play()
            ringtone = r
        }
        runCatching {
            val v = ctx.getSystemService(Vibrator::class.java)
            v?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 800, 700), 0))
        }
    }

    private fun stopRing() {
        runCatching { ringtone?.stop() }
        ringtone = null
        runCatching { ctx.getSystemService(Vibrator::class.java)?.cancel() }
    }
}
