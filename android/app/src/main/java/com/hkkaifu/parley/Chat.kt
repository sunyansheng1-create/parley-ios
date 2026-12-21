package com.hkkaifu.parley

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import org.matrix.rustcomponents.sdk.AudioInfo
import org.matrix.rustcomponents.sdk.EmbeddedEventDetails
import org.matrix.rustcomponents.sdk.EventOrTransactionId
import org.matrix.rustcomponents.sdk.FileInfo
import org.matrix.rustcomponents.sdk.ImageInfo
import org.matrix.rustcomponents.sdk.MediaSource
import org.matrix.rustcomponents.sdk.MembershipState
import org.matrix.rustcomponents.sdk.MessageType
import org.matrix.rustcomponents.sdk.MsgLikeKind
import org.matrix.rustcomponents.sdk.ProfileDetails
import org.matrix.rustcomponents.sdk.ReceiptType
import org.matrix.rustcomponents.sdk.Room
import org.matrix.rustcomponents.sdk.TaskHandle
import org.matrix.rustcomponents.sdk.Timeline
import org.matrix.rustcomponents.sdk.TimelineDiff
import org.matrix.rustcomponents.sdk.TimelineItem
import org.matrix.rustcomponents.sdk.TimelineItemContent
import org.matrix.rustcomponents.sdk.TimelineListener
import org.matrix.rustcomponents.sdk.TypingNotificationsListener
import org.matrix.rustcomponents.sdk.UploadParameters
import org.matrix.rustcomponents.sdk.UploadSource
import org.matrix.rustcomponents.sdk.messageEventContentFromMarkdown

enum class Kind { Text, Image, File, Voice, Notice }

class ReplyRef(val sender: String, val text: String)

class ReactionUi(val key: String, val count: Int, val mine: Boolean)

class ChatMsg(
    val id: String,
    val eot: EventOrTransactionId?,
    val eventId: String?,
    val sender: String,
    val senderId: String,
    val text: String,
    val kind: Kind,
    val isOwn: Boolean,
    val ts: Long,
    val sending: Boolean,
    val failed: Boolean,
    val source: MediaSource? = null,
    val filename: String = "",
    val mime: String? = null,
    val size: Long = 0,
    val width: Int = 0,
    val height: Int = 0,
    val durationMs: Long = 0,
    val waveform: List<Float> = emptyList(),
    val reply: ReplyRef? = null,
    val reactions: List<ReactionUi> = emptyList(),
    val read: Boolean = false,
    val isCallRecord: Boolean = false,
)

class MemberUi(val userId: String, val name: String, val avatar: String?)

/** Timeline of one room. */
class ChatModel(private val room: Room) {
    val messages = MutableStateFlow<List<ChatMsg>>(emptyList())
    val title = MutableStateFlow("")
    val loadingOlder = MutableStateFlow(false)
    val typing = MutableStateFlow(false)
    val error = MutableStateFlow<String?>(null)
    val isDirect = MutableStateFlow(false)
    val peerId = MutableStateFlow<String?>(null)
    val avatarUrl = MutableStateFlow<String?>(null)
    val memberCount = MutableStateFlow(0)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val items = mutableListOf<TimelineItem>()
    private var timeline: Timeline? = null
    private var handle: TaskHandle? = null
    private var typingHandle: TaskHandle? = null
    private var listener: TimelineListener? = null
    private var typingListener: TypingNotificationsListener? = null
    private var lastRead = 0L
    private var lastTypingSent = 0L
    private var typingOn = false
    private val me: String get() = Matrix.userId.value

    fun start() {
        scope.launch {
            refreshInfo()
            val tl = room.timeline()
            timeline = tl
            val l = object : TimelineListener {
                override fun onUpdate(diff: List<TimelineDiff>) { apply(diff) }
            }
            listener = l
            handle = tl.addListener(l)
            val tyl = object : TypingNotificationsListener {
                override fun call(typingUserIds: List<String>) {
                    typing.value = typingUserIds.any { it != me }
                }
            }
            typingListener = tyl
            typingHandle = runCatching { room.subscribeToTypingNotifications(tyl) }.getOrNull()
            runCatching { tl.paginateBackwards(40u) }
            markRead()
        }
    }

    suspend fun refreshInfo() {
        runCatching {
            val i = room.roomInfo()
            title.value = i.displayName ?: i.rawName ?: i.id
            isDirect.value = i.isDirect
            avatarUrl.value = i.avatarUrl ?: (if (i.isDirect) i.heroes.firstOrNull()?.avatarUrl else null)
            peerId.value = if (i.isDirect) i.heroes.firstOrNull()?.userId else null
            memberCount.value = i.joinedMembersCount.toInt()
        }
    }

    fun stop() {
        setTyping(false)
        handle = null
        typingHandle = null
        listener = null
        typingListener = null
        timeline = null
        scope.cancel()
    }

    fun loadOlder() {
        val tl = timeline ?: return
        if (loadingOlder.value) return
        loadingOlder.value = true
        scope.launch {
            runCatching { tl.paginateBackwards(30u) }
            loadingOlder.value = false
        }
    }

    // ------------------------------------------------------------ sending

    private fun fail(what: String, e: Throwable) {
        error.value = "$what：${e.message ?: e.javaClass.simpleName}"
    }

    fun send(text: String, replyTo: ChatMsg? = null) {
        val t = text.trim()
        val tl = timeline ?: return
        if (t.isEmpty()) return
        setTyping(false)
        scope.launch {
            try {
                val content = messageEventContentFromMarkdown(t)
                val rid = replyTo?.eventId
                if (rid != null) tl.sendReply(content, rid) else tl.send(content)
            } catch (e: Throwable) { fail("发送失败", e) }
        }
    }

    private fun params(path: String, replyTo: ChatMsg?) = UploadParameters(
        source = UploadSource.File(path),
        caption = null,
        formattedCaption = null,
        mentions = null,
        inReplyTo = replyTo?.eventId,
    )

    fun sendImage(img: PreparedImage, replyTo: ChatMsg? = null) {
        val tl = timeline ?: return
        scope.launch {
            try {
                val info = ImageInfo(
                    height = img.height.toULong(), width = img.width.toULong(), mimetype = img.mime,
                    size = img.size.toULong(), thumbnailInfo = null, thumbnailSource = null,
                    blurhash = null, isAnimated = if (img.mime == "image/gif") true else null,
                )
                tl.sendImage(params(img.file.path, replyTo), null, info).join()
            } catch (e: Throwable) { fail("图片发送失败", e) }
        }
    }

    fun sendFile(f: PickedFile, replyTo: ChatMsg? = null) {
        val tl = timeline ?: return
        scope.launch {
            try {
                val info = FileInfo(mimetype = f.mime, size = f.size.toULong(), thumbnailInfo = null, thumbnailSource = null)
                tl.sendFile(params(f.file.path, replyTo), info).join()
            } catch (e: Throwable) { fail("文件发送失败", e) }
        }
    }

    fun sendVoice(r: VoiceRecorder.Result, replyTo: ChatMsg? = null) {
        val tl = timeline ?: return
        scope.launch {
            try {
                val info = AudioInfo(
                    duration = java.time.Duration.ofMillis(r.durationMs),
                    size = r.file.length().toULong(),
                    mimetype = "audio/mp4",
                )
                tl.sendVoiceMessage(params(r.file.path, replyTo), info, r.waveform).join()
            } catch (e: Throwable) { fail("语音发送失败", e) }
        }
    }

    fun delete(m: ChatMsg) {
        val tl = timeline ?: return
        val id = m.eot ?: return
        scope.launch { runCatching { tl.redactEvent(id, null) }.onFailure { fail("撤回失败", it) } }
    }

    fun react(m: ChatMsg, key: String) {
        val tl = timeline ?: return
        val id = m.eot ?: return
        scope.launch { runCatching { tl.toggleReaction(id, key) } }
    }

    /** Call while the user types; sends the "typing" indicator at most every 4 s. */
    fun setTyping(on: Boolean) {
        val now = System.currentTimeMillis()
        if (on) {
            if (typingOn && now - lastTypingSent < 4000) return
            typingOn = true
            lastTypingSent = now
        } else {
            if (!typingOn) return
            typingOn = false
        }
        scope.launch { runCatching { room.typingNotice(on) } }
    }

    private fun markRead() {
        val now = System.currentTimeMillis()
        if (now - lastRead < 1500) return
        lastRead = now
        val tl = timeline ?: return
        scope.launch { runCatching { tl.markAsRead(ReceiptType.READ) } }
    }

    // ------------------------------------------------------------ group management

    suspend fun members(): List<MemberUi> {
        val out = mutableListOf<MemberUi>()
        runCatching {
            val it = room.members()
            while (true) {
                val chunk = it.nextChunk(100u) ?: break
                if (chunk.isEmpty()) break
                for (m in chunk) {
                    if (m.membership is MembershipState.Join || m.membership is MembershipState.Invite) {
                        out.add(MemberUi(m.userId, m.displayName ?: Config.shortName(m.userId), m.avatarUrl))
                    }
                }
            }
        }
        return out
    }

    suspend fun invite(userInput: String) {
        room.inviteUserById(Config.fullUserId(userInput))
        refreshInfo()
    }

    suspend fun rename(name: String) {
        room.setName(name.trim())
        refreshInfo()
    }

    suspend fun leave() {
        room.leave()
    }

    // ------------------------------------------------------------ timeline -> UI

    private fun apply(diffs: List<TimelineDiff>) {
        synchronized(items) {
            for (d in diffs) {
                when (d) {
                    is TimelineDiff.Append -> items.addAll(d.values)
                    is TimelineDiff.Clear -> items.clear()
                    is TimelineDiff.PushFront -> items.add(0, d.value)
                    is TimelineDiff.PushBack -> items.add(d.value)
                    is TimelineDiff.PopFront -> if (items.isNotEmpty()) items.removeAt(0)
                    is TimelineDiff.PopBack -> if (items.isNotEmpty()) items.removeAt(items.lastIndex)
                    is TimelineDiff.Insert -> items.add(minOf(d.index.toInt(), items.size), d.value)
                    is TimelineDiff.Set -> if (d.index.toInt() < items.size) items[d.index.toInt()] = d.value
                    is TimelineDiff.Remove -> if (d.index.toInt() < items.size) items.removeAt(d.index.toInt())
                    is TimelineDiff.Truncate -> while (items.size > d.length.toInt()) items.removeAt(items.lastIndex)
                    is TimelineDiff.Reset -> { items.clear(); items.addAll(d.values) }
                }
            }
            messages.value = items.mapNotNull { runCatching { convert(it) }.getOrNull() }
        }
        markRead()
    }

    private fun nameOf(profile: ProfileDetails, userId: String): String =
        (profile as? ProfileDetails.Ready)?.displayName ?: Config.shortName(userId)

    private fun convert(item: TimelineItem): ChatMsg? {
        val e = item.asEvent() ?: return null
        val c = e.content as? TimelineItemContent.MsgLike ?: return null
        val kind = c.content.kind
        val id = item.uniqueId().id
        val eid = (e.eventOrTransactionId as? EventOrTransactionId.EventId)?.eventId
        val name = nameOf(e.senderProfile, e.sender)
        val myId = me
        val read = e.isOwn && e.readReceipts.keys.any { it != myId }
        val reactions = e.reactions.map { r -> ReactionUi(r.key, r.senders.size, r.senders.any { it.senderId == myId }) }
        val failed = e.localSendState?.toString()?.contains("Failed") == true

        fun base(
            text: String, k: Kind,
            source: MediaSource? = null, filename: String = "", mime: String? = null, size: Long = 0,
            w: Int = 0, h: Int = 0, dur: Long = 0, wave: List<Float> = emptyList(), call: Boolean = false,
        ): ChatMsg = ChatMsg(
            id = id, eot = e.eventOrTransactionId, eventId = eid, sender = name, senderId = e.sender,
            text = text, kind = k, isOwn = e.isOwn, ts = e.timestamp.toLong(), sending = !e.isRemote && !failed,
            failed = failed, source = source, filename = filename, mime = mime, size = size, width = w, height = h,
            durationMs = dur, waveform = wave, reply = replyOf(c), reactions = reactions, read = read, isCallRecord = call,
        )

        return when (kind) {
            is MsgLikeKind.Redacted -> base("消息已撤回", Kind.Notice)
            is MsgLikeKind.UnableToDecrypt -> base("[无法解密的消息]", Kind.Notice)
            is MsgLikeKind.Sticker -> base("[表情]", Kind.Notice)
            is MsgLikeKind.Message -> when (val t = kind.content.msgType) {
                is MessageType.Image -> {
                    val ic = t.content
                    base(
                        ic.caption ?: "", Kind.Image, ic.source, ic.filename, ic.info?.mimetype,
                        (ic.info?.size ?: 0uL).toLong(), (ic.info?.width ?: 0uL).toInt(), (ic.info?.height ?: 0uL).toInt(),
                    )
                }
                is MessageType.Audio -> {
                    val ac = t.content
                    val dur = ac.audio?.duration ?: ac.info?.duration
                    val wave = ac.audio?.waveform?.map { (it.toInt() / 1024f).coerceIn(0f, 1f) } ?: emptyList()
                    base(
                        ac.caption ?: "", if (ac.voice != null) Kind.Voice else Kind.File, ac.source, ac.filename,
                        ac.info?.mimetype, (ac.info?.size ?: 0uL).toLong(), dur = dur?.toMillis() ?: 0, wave = wave,
                    )
                }
                is MessageType.File -> {
                    val fc = t.content
                    base(fc.caption ?: "", Kind.File, fc.source, fc.filename, fc.info?.mimetype, (fc.info?.size ?: 0uL).toLong())
                }
                is MessageType.Video -> base("[视频] ${t.content.filename}", Kind.Text)
                is MessageType.Notice -> {
                    val call = kind.content.body.startsWith("📞")
                    base(kind.content.body, Kind.Notice, call = call)
                }
                is MessageType.Emote -> base("* $name ${kind.content.body}", Kind.Text)
                else -> base(kind.content.body, Kind.Text)
            }
            else -> null
        }
    }

    private fun replyOf(c: TimelineItemContent.MsgLike): ReplyRef? {
        val r = c.content.inReplyTo ?: return null
        return when (val d = r.event()) {
            is EmbeddedEventDetails.Ready -> ReplyRef(nameOf(d.senderProfile, d.sender), describe(d.content).ifEmpty { "消息" })
            else -> ReplyRef("", "原消息不可用")
        }
    }
}
