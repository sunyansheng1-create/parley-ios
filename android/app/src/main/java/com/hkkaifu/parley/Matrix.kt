package com.hkkaifu.parley

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import org.matrix.rustcomponents.sdk.Client
import org.matrix.rustcomponents.sdk.HttpCertificate
import org.matrix.rustcomponents.sdk.HttpSettings
import org.matrix.rustcomponents.sdk.ClientBuilder
import org.matrix.rustcomponents.sdk.ClientSessionDelegate
import org.matrix.rustcomponents.sdk.CreateRoomParameters
import org.matrix.rustcomponents.sdk.CrossProcessLockConfig
import org.matrix.rustcomponents.sdk.LatestEventValue
import org.matrix.rustcomponents.sdk.LogLevel
import org.matrix.rustcomponents.sdk.Membership
import org.matrix.rustcomponents.sdk.MessageType
import org.matrix.rustcomponents.sdk.MsgLikeKind
import org.matrix.rustcomponents.sdk.ProfileDetails
import org.matrix.rustcomponents.sdk.Room
import org.matrix.rustcomponents.sdk.RoomListEntriesDynamicFilterKind
import org.matrix.rustcomponents.sdk.RoomListEntriesListener
import org.matrix.rustcomponents.sdk.RoomListEntriesUpdate
import org.matrix.rustcomponents.sdk.RoomListEntriesWithDynamicAdaptersResult
import org.matrix.rustcomponents.sdk.RoomLoadSettings
import org.matrix.rustcomponents.sdk.RoomPreset
import org.matrix.rustcomponents.sdk.RoomVisibility
import org.matrix.rustcomponents.sdk.Session
import org.matrix.rustcomponents.sdk.SlidingSyncVersion
import org.matrix.rustcomponents.sdk.SlidingSyncVersionBuilder
import org.matrix.rustcomponents.sdk.SqliteStoreBuilder
import org.matrix.rustcomponents.sdk.SyncService
import org.matrix.rustcomponents.sdk.SyncServiceState
import org.matrix.rustcomponents.sdk.SyncServiceStateObserver
import org.matrix.rustcomponents.sdk.TaskHandle
import org.matrix.rustcomponents.sdk.TimelineItemContent
import org.matrix.rustcomponents.sdk.TracingConfiguration
import org.matrix.rustcomponents.sdk.initPlatform
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyStore
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

enum class Phase { Loading, LoggedOut, LoggedIn }

data class RoomRow(
    val id: String,
    val name: String,
    val last: String,
    val ts: Long,
    val unread: Long,
    val isInvite: Boolean,
    val isDirect: Boolean,
    val avatarUrl: String? = null,
    val peerId: String? = null,
    val lastIsOwn: Boolean = false,
    val lastSender: String = "",
    val members: Int = 0,
)

object Config {
    const val homeserver = "https://matrix.koifortune.top"
    const val serverName = "matrix.koifortune.top"
    const val registrationToken = "6f31e9d19e356158bf9ef520cec6e807"

    fun fullUserId(input: String): String {
        var s = input.trim().lowercase()
        if (s.startsWith("@")) s = s.substring(1)
        if (s.contains(":")) return "@$s"
        return "@$s:$serverName"
    }

    fun shortName(userId: String): String {
        var s = userId
        if (s.startsWith("@")) s = s.substring(1)
        val i = s.indexOf(':')
        if (i >= 0 && s.substring(i + 1) == serverName) s = s.substring(0, i)
        return s
    }
}

fun describe(c: TimelineItemContent): String = when (c) {
    is TimelineItemContent.MsgLike -> when (val k = c.content.kind) {
        is MsgLikeKind.Message -> when (k.content.msgType) {
            is MessageType.Image -> "[图片]"
            is MessageType.Audio -> "[语音]"
            is MessageType.Video -> "[视频]"
            is MessageType.File -> "[文件]"
            else -> k.content.body
        }
        is MsgLikeKind.Sticker -> "[表情]"
        is MsgLikeKind.Redacted -> "消息已撤回"
        is MsgLikeKind.UnableToDecrypt -> "[无法解密]"
        else -> ""
    }
    else -> ""
}

/** Everything that talks to the Matrix SDK: login, sync, room list. */
object Matrix {
    lateinit var ctx: Context
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    val phase = MutableStateFlow(Phase.Loading)
    val rooms = MutableStateFlow<List<RoomRow>>(emptyList())
    val loginError = MutableStateFlow<String?>(null)
    val busy = MutableStateFlow(false)
    val syncState = MutableStateFlow("")
    val userId = MutableStateFlow("")

    var client: Client? = null
        private set
    private var syncService: SyncService? = null
    private var entries: RoomListEntriesWithDynamicAdaptersResult? = null
    private var entriesHandle: TaskHandle? = null
    private var stateHandle: TaskHandle? = null
    private var listener: RoomListEntriesListener? = null
    private var stateListener: SyncServiceStateObserver? = null
    private val roomObjects = mutableListOf<Room>()
    private val roomsById = ConcurrentHashMap<String, Room>()
    private var refreshJob: Job? = null
    private val autoJoined = mutableSetOf<String>()
    private var tracing = false

    fun init(context: Context) {
        ctx = context.applicationContext
        scope.launch { bootstrap() }
    }

    // ---------------------------------------------------------------- session storage

    private val prefs get() = ctx.getSharedPreferences("session", Context.MODE_PRIVATE)

    private fun saveSession(s: Session, passphrase: String) {
        val o = JSONObject()
        o.put("accessToken", s.accessToken)
        o.put("refreshToken", s.refreshToken ?: JSONObject.NULL)
        o.put("userId", s.userId)
        o.put("deviceId", s.deviceId)
        o.put("homeserverUrl", s.homeserverUrl)
        o.put("oauthData", s.oauthData ?: JSONObject.NULL)
        o.put("slidingSync", s.slidingSyncVersion.name)
        o.put("passphrase", passphrase)
        prefs.edit().putString("s", o.toString()).apply()
    }

    private fun loadSession(): Pair<Session, String>? {
        val raw = prefs.getString("s", null) ?: return null
        return try {
            val o = JSONObject(raw)
            val session = Session(
                accessToken = o.getString("accessToken"),
                refreshToken = if (o.isNull("refreshToken")) null else o.getString("refreshToken"),
                userId = o.getString("userId"),
                deviceId = o.getString("deviceId"),
                homeserverUrl = o.getString("homeserverUrl"),
                oauthData = if (o.isNull("oauthData")) null else o.getString("oauthData"),
                slidingSyncVersion = SlidingSyncVersion.valueOf(o.getString("slidingSync")),
            )
            Pair(session, o.getString("passphrase"))
        } catch (e: Exception) {
            null
        }
    }

    private fun clearSession() {
        prefs.edit().clear().apply()
        File(ctx.filesDir, "matrix-data").deleteRecursively()
        File(ctx.cacheDir, "matrix-cache").deleteRecursively()
    }

    private val sessionDelegate = object : ClientSessionDelegate {
        override fun retrieveSessionFromKeychain(userId: String): Session =
            loadSession()?.first ?: throw IllegalStateException("no stored session")

        override fun saveSessionInKeychain(session: Session) {
            saveSession(session, loadSession()?.second ?: "")
        }
    }

    // ---------------------------------------------------------------- client

    private fun startTracing() {
        if (tracing) return
        tracing = true
        runCatching {
            initPlatform(TracingConfiguration(LogLevel.INFO, emptyList(), emptyList(), true, null, null), false)
        }
    }

    /**
     * The Rust SDK normally verifies TLS through rustls-platform-verifier, which needs a Kotlin helper that
     * is not part of the SDK package ("expect rustls-platform-verifier to be initialized"). Hand it the
     * phone's own trusted CA list instead and switch the built-in verifier off.
     */
    private val systemRoots: List<HttpCertificate> by lazy {
        val out = mutableListOf<HttpCertificate>()
        runCatching {
            val ks = KeyStore.getInstance("AndroidCAStore")
            ks.load(null)
            for (alias in ks.aliases()) {
                val der = ks.getCertificate(alias)?.encoded ?: continue
                val cert = runCatching { HttpCertificate.fromBytes(der) }.getOrNull()
                    ?: runCatching {
                        val b64 = android.util.Base64.encodeToString(der, android.util.Base64.NO_WRAP)
                        HttpCertificate.fromBytes(
                            ("-----BEGIN CERTIFICATE-----\n" + b64.chunked(64).joinToString("\n") + "\n-----END CERTIFICATE-----\n").toByteArray()
                        )
                    }.getOrNull()
                if (cert != null) out.add(cert)
            }
        }
        out
    }

    private fun builder(passphrase: String): ClientBuilder {
        startTracing()
        val data = File(ctx.filesDir, "matrix-data").apply { mkdirs() }
        val cache = File(ctx.cacheDir, "matrix-cache").apply { mkdirs() }
        return ClientBuilder()
            .sqliteStore(SqliteStoreBuilder(data.path, cache.path).passphrase(passphrase))
            .crossProcessLockConfig(CrossProcessLockConfig.SingleProcess)
            .slidingSyncVersionBuilder(SlidingSyncVersionBuilder.DISCOVER)
            .autoEnableCrossSigning(true)
            .autoEnableBackups(true)
            .setSessionDelegate(sessionDelegate)
            .httpSettings(
                HttpSettings(
                    disableSslVerification = false,
                    proxy = null,
                    userAgent = null,
                    additionalRootCertificates = systemRoots,
                    disableBuiltInRootCertificates = true,
                )
            )
    }

    private suspend fun bootstrap() {
        val stored = loadSession()
        if (stored == null) {
            phase.value = Phase.LoggedOut
            return
        }
        try {
            val c = builder(stored.second).homeserverUrl(stored.first.homeserverUrl).build()
            c.restoreSessionWith(stored.first, RoomLoadSettings.All)
            attach(c)
        } catch (e: Throwable) {
            loginError.value = "登录已失效，请重新登录：${errText(e)}"
            phase.value = Phase.LoggedOut
        }
    }

    suspend fun login(username: String, password: String) {
        if (busy.value) return
        busy.value = true
        loginError.value = null
        try {
            performLogin(username.trim().lowercase(), password)
        } finally {
            busy.value = false
        }
    }

    suspend fun register(username: String, password: String) {
        if (busy.value) return
        busy.value = true
        loginError.value = null
        try {
            val name = username.trim().lowercase()
            try {
                registerAccount(name, password)
            } catch (e: Exception) {
                // The account may already exist (earlier attempt succeeded but the answer got lost,
                // or the name is taken). Try signing in with these credentials before giving up.
                performLogin(name, password)
                if (phase.value == Phase.LoggedIn) {
                    runCatching { client?.setDisplayName(name) }
                    return
                }
                val why = e.message ?: errText(e)
                loginError.value = if (e is NameTaken) "这个用户名已经被占用了；如果是你自己注册的，请检查密码是否一致，或点下面的“去登录”。" else "$why\n${loginError.value ?: ""}"
                return
            }
            performLogin(name, password)
            if (phase.value == Phase.LoggedIn) runCatching { client?.setDisplayName(name) }
        } finally {
            busy.value = false
        }
    }

    private suspend fun performLogin(username: String, password: String) {
        try {
            clearSession()
            val pass = UUID.randomUUID().toString() + UUID.randomUUID().toString()
            val c = builder(pass).homeserverUrl(Config.homeserver).build()
            c.login(username, password, "Parley Android", null)
            saveSession(c.session(), pass)
            attach(c)
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            loginError.value = "登录失败：${errText(e)}"
            clearSession()
        }
    }

    suspend fun logout() {
        runCatching { Calls.unregisterDevice() }
        KeepAliveService.stop(ctx)
        refreshJob?.cancel()
        runCatching { syncService?.stop() }
        syncService = null
        entriesHandle = null
        entries = null
        stateHandle = null
        synchronized(roomObjects) { roomObjects.clear() }
        roomsById.clear()
        rooms.value = emptyList()
        runCatching { client?.logout() }
        client = null
        clearSession()
        phase.value = Phase.LoggedOut
    }

    private suspend fun attach(c: Client) {
        client = c
        userId.value = runCatching { c.userId() }.getOrDefault("")
        phase.value = Phase.LoggedIn
        startSync()
        Notifier.ensureChannels(ctx)
        KeepAliveService.start(ctx)
        Calls.registerDevice()
        Hms.fetchToken(ctx)
        scope.launch { loadMyProfile() }
    }

    /** Set by a notification tap: the room the UI should open. */
    val pendingRoom = MutableStateFlow<String?>(null)
    val showGuide = MutableStateFlow(false)

    // ---------------------------------------------------------------- sync + room list

    private suspend fun startSync() {
        val c = client ?: return
        try {
            val service = c.syncService().finish()
            syncService = service
            stateListener = object : SyncServiceStateObserver {
                override fun onUpdate(state: SyncServiceState) {
                    syncState.value = state.name
                }
            }
            stateHandle = service.state(stateListener!!)
            val list = service.roomListService().allRooms()
            listener = object : RoomListEntriesListener {
                override fun onUpdate(roomEntriesUpdate: List<RoomListEntriesUpdate>) {
                    apply(roomEntriesUpdate)
                }
            }
            val result = list.entriesWithDynamicAdapters(200u, listener!!)
            entries = result
            entriesHandle = result.entriesStream()
            result.controller().setFilter(
                RoomListEntriesDynamicFilterKind.All(
                    listOf(RoomListEntriesDynamicFilterKind.NonLeft, RoomListEntriesDynamicFilterKind.NonSpace)
                )
            )
            service.start()
        } catch (e: Exception) {
            syncState.value = "同步失败：${e.message}"
        }
    }

    suspend fun resumeSync() {
        if (phase.value == Phase.LoggedIn) runCatching { syncService?.start() }
    }

    suspend fun pauseSync() {
        runCatching { syncService?.stop() }
    }

    private fun apply(updates: List<RoomListEntriesUpdate>) {
        synchronized(roomObjects) {
            for (u in updates) {
                when (u) {
                    is RoomListEntriesUpdate.Append -> roomObjects.addAll(u.values)
                    is RoomListEntriesUpdate.Clear -> roomObjects.clear()
                    is RoomListEntriesUpdate.PushFront -> roomObjects.add(0, u.value)
                    is RoomListEntriesUpdate.PushBack -> roomObjects.add(u.value)
                    is RoomListEntriesUpdate.PopFront -> if (roomObjects.isNotEmpty()) roomObjects.removeAt(0)
                    is RoomListEntriesUpdate.PopBack -> if (roomObjects.isNotEmpty()) roomObjects.removeAt(roomObjects.lastIndex)
                    is RoomListEntriesUpdate.Insert -> roomObjects.add(minOf(u.index.toInt(), roomObjects.size), u.value)
                    is RoomListEntriesUpdate.Set -> if (u.index.toInt() < roomObjects.size) roomObjects[u.index.toInt()] = u.value
                    is RoomListEntriesUpdate.Remove -> if (u.index.toInt() < roomObjects.size) roomObjects.removeAt(u.index.toInt())
                    is RoomListEntriesUpdate.Truncate -> while (roomObjects.size > u.length.toInt()) roomObjects.removeAt(roomObjects.lastIndex)
                    is RoomListEntriesUpdate.Reset -> { roomObjects.clear(); roomObjects.addAll(u.values) }
                }
            }
        }
        scheduleRefresh()
    }

    private fun scheduleRefresh() {
        refreshJob?.cancel()
        refreshJob = scope.launch {
            delay(120)
            val snapshot = synchronized(roomObjects) { roomObjects.toList() }
            val out = mutableListOf<RoomRow>()
            for (room in snapshot) {
                val row = summary(room) ?: continue
                roomsById[row.id] = room
                out.add(row)
            }
            out.sortByDescending { it.ts }
            rooms.value = out
            runCatching { notifyNew(out) }
            // One-to-one invites are accepted automatically, like adding a friend.
            for (r in out) {
                if (r.isInvite && r.isDirect && autoJoined.add(r.id)) runCatching { roomsById[r.id]?.join() }
            }
        }
    }

    private suspend fun summary(room: Room): RoomRow? {
        val info = try { room.roomInfo() } catch (e: Exception) { return null }
        var last = ""
        var ts = 0L
        var own = false
        var sender = ""
        when (val l = room.latestEvent()) {
            is LatestEventValue.Remote -> {
                last = describe(l.content); ts = l.timestamp.toLong(); own = l.isOwn
                sender = (l.profile as? ProfileDetails.Ready)?.displayName ?: Config.shortName(l.sender)
            }
            is LatestEventValue.Local -> { last = describe(l.content); ts = l.timestamp.toLong(); own = true }
            is LatestEventValue.RemoteInvite -> last = "邀请你加入"
            else -> {}
        }
        val hero = if (info.isDirect) info.heroes.firstOrNull() else null
        return RoomRow(
            id = info.id,
            name = info.displayName ?: info.rawName ?: info.id,
            last = last,
            ts = ts,
            unread = info.notificationCount.toLong(),
            isInvite = info.membership == Membership.INVITED,
            isDirect = info.isDirect,
            avatarUrl = info.avatarUrl ?: hero?.avatarUrl,
            peerId = hero?.userId,
            lastIsOwn = own,
            lastSender = sender,
            members = info.joinedMembersCount.toInt(),
        )
    }

    // ---------------------------------------------------------------- notifications

    /** Room currently shown on screen (no notification for it) and whether the app is in front. */
    @Volatile var openRoomId: String? = null
    @Volatile var appVisible: Boolean = false
    private val notifiedTs = ConcurrentHashMap<String, Long>()
    private var notifiedLoaded = false

    private fun loadNotified() {
        if (notifiedLoaded) return
        notifiedLoaded = true
        runCatching {
            val o = JSONObject(ctx.getSharedPreferences("notified", Context.MODE_PRIVATE).getString("m", "{}") ?: "{}")
            for (k in o.keys()) notifiedTs[k] = o.getLong(k)
        }
    }

    private fun saveNotified() {
        val o = JSONObject()
        for ((k, v) in notifiedTs) o.put(k, v)
        ctx.getSharedPreferences("notified", Context.MODE_PRIVATE).edit().putString("m", o.toString()).apply()
    }

    private fun notifyNew(rows: List<RoomRow>) {
        loadNotified()
        var changed = false
        val first = notifiedTs.isEmpty()
        for (r in rows) {
            if (r.isInvite || r.ts <= 0) continue
            val prev = notifiedTs[r.id]
            if (prev == null || r.ts > prev) {
                notifiedTs[r.id] = r.ts
                changed = true
                val seen = appVisible && openRoomId == r.id
                if (prev != null && !first && !r.lastIsOwn && r.unread > 0 && !seen) {
                    val body = if (r.isDirect || r.lastSender.isEmpty()) r.last else "${r.lastSender}: ${r.last}"
                    Notifier.message(ctx, r.id, r.name, body)
                }
            }
            if (isOnScreen(r)) Notifier.cancelRoom(ctx, r.id)
        }
        if (changed) saveNotified()
    }

    private fun isOnScreen(r: RoomRow) = appVisible && openRoomId == r.id

    fun accessToken(): String? = loadSession()?.first?.accessToken

    fun room(id: String): Room? = roomsById[id] ?: runCatching { client?.getRoom(id) }.getOrNull()

    suspend fun acceptInvite(id: String) {
        runCatching { room(id)?.join() }
    }

    suspend fun openDirectChat(input: String): String {
        val c = client ?: throw IllegalStateException("尚未登录")
        val uid = Config.fullUserId(input)
        c.getDmRoom(uid)?.let { return it.id() }
        val id = c.createRoom(
            CreateRoomParameters(
                name = null,
                topic = null,
                isEncrypted = false,
                isDirect = true,
                visibility = RoomVisibility.Private,
                preset = RoomPreset.TRUSTED_PRIVATE_CHAT,
                invite = listOf(uid),
            )
        )
        runCatching { c.awaitRoomRemoteEcho(id) }
        return id
    }

    suspend fun createGroup(name: String, members: List<String>): String {
        val c = client ?: throw IllegalStateException("尚未登录")
        val id = c.createRoom(
            CreateRoomParameters(
                name = name.trim(),
                topic = null,
                isEncrypted = false,
                isDirect = false,
                visibility = RoomVisibility.Private,
                preset = RoomPreset.PRIVATE_CHAT,
                invite = members.map { Config.fullUserId(it) }.filter { it != userId.value },
            )
        )
        runCatching { c.awaitRoomRemoteEcho(id) }
        return id
    }

    suspend fun declineInvite(id: String) {
        runCatching { room(id)?.leave() }
    }

    val myName = MutableStateFlow("")
    val myAvatar = MutableStateFlow<String?>(null)

    suspend fun loadMyProfile() {
        val c = client ?: return
        runCatching {
            val p = c.getProfile(c.userId())
            myName.value = p.displayName ?: Config.shortName(userId.value)
            myAvatar.value = p.avatarUrl
        }
    }

    suspend fun setMyName(name: String) {
        runCatching { client?.setDisplayName(name.trim()) }
        loadMyProfile()
    }

    suspend fun setMyAvatar(mime: String, bytes: ByteArray) {
        runCatching { client?.uploadAvatar(mime, bytes) }
        loadMyProfile()
    }

    // ---------------------------------------------------------------- sign-up over the plain Matrix API

    private class NameTaken : Exception("这个用户名已经被占用了，换一个试试")

    private fun errText(e: Throwable): String = "${e.javaClass.simpleName}: ${e.message ?: e.toString()}"

    private suspend fun registerAccount(username: String, password: String) = withContext(Dispatchers.IO) {
        fun post(body: JSONObject): Pair<Int, JSONObject> {
            val conn = URL("${Config.homeserver}/_matrix/client/v3/register").openConnection() as HttpURLConnection
            conn.requestMethod = "POST"
            conn.connectTimeout = 30000
            conn.readTimeout = 90000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            conn.outputStream.use { it.write(body.toString().toByteArray()) }
            val code = conn.responseCode
            val text = (if (code < 400) conn.inputStream else conn.errorStream)?.bufferedReader()?.readText() ?: "{}"
            return Pair(code, runCatching { JSONObject(text) }.getOrDefault(JSONObject()))
        }

        fun explain(o: JSONObject, code: Int): String = when (o.optString("errcode")) {
            "M_USER_IN_USE" -> "这个用户名已经被占用了，换一个试试"
            "M_INVALID_USERNAME" -> "用户名只能包含小写字母、数字和 . _ -"
            "M_WEAK_PASSWORD" -> "密码太简单，请至少 8 位并包含字母和数字"
            "M_FORBIDDEN" -> "当前不开放注册"
            else -> "注册失败（$code）：${o.optString("error", "请稍后重试")}"
        }

        val body = JSONObject()
            .put("username", username).put("password", password)
            .put("inhibit_login", true).put("initial_device_display_name", "Parley Android")
        val (c1, o1) = post(body)
        if (c1 == 200) return@withContext
        if (o1.optString("errcode") == "M_USER_IN_USE") throw NameTaken()
        if (c1 != 401 || !o1.has("session")) throw Exception(explain(o1, c1))
        body.put(
            "auth",
            JSONObject().put("type", "m.login.registration_token")
                .put("token", Config.registrationToken).put("session", o1.getString("session"))
        )
        val (c2, o2) = post(body)
        if (c2 == 200) return@withContext
        if (o2.optString("errcode") == "M_USER_IN_USE") throw NameTaken()
        throw Exception(explain(o2, c2))
    }
}
