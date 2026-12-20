package com.hkkaifu.parley

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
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
import org.matrix.rustcomponents.sdk.messageEventContentFromMarkdown

data class ChatMsg(
    val id: String,
    val sender: String,
    val text: String,
    val isOwn: Boolean,
    val ts: Long,
    val sending: Boolean,
)

/** Timeline of one room. */
class ChatModel(private val room: Room) {
    val messages = MutableStateFlow<List<ChatMsg>>(emptyList())
    val title = MutableStateFlow("")
    val loadingOlder = MutableStateFlow(false)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val items = mutableListOf<TimelineItem>()
    private var timeline: Timeline? = null
    private var handle: TaskHandle? = null
    private var listener: TimelineListener? = null
    private var lastRead = 0L

    fun start() {
        scope.launch {
            title.value = runCatching { room.roomInfo().let { it.displayName ?: it.rawName ?: it.id } }.getOrDefault("")
            val tl = room.timeline()
            timeline = tl
            val l = object : TimelineListener {
                override fun onUpdate(diff: List<TimelineDiff>) { apply(diff) }
            }
            listener = l
            handle = tl.addListener(l)
            runCatching { tl.paginateBackwards(40u) }
            markRead()
        }
    }

    fun stop() {
        handle = null
        listener = null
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

    fun send(text: String) {
        val t = text.trim()
        val tl = timeline ?: return
        if (t.isEmpty()) return
        scope.launch { runCatching { tl.send(messageEventContentFromMarkdown(t)) } }
    }

    private fun markRead() {
        val now = System.currentTimeMillis()
        if (now - lastRead < 1500) return
        lastRead = now
        val tl = timeline ?: return
        scope.launch { runCatching { tl.markAsRead(ReceiptType.READ) } }
    }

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
            messages.value = items.mapNotNull { convert(it) }
        }
        markRead()
    }

    private fun convert(item: TimelineItem): ChatMsg? {
        val e = item.asEvent() ?: return null
        val c = e.content
        val text = when (c) {
            is TimelineItemContent.MsgLike -> when (c.content.kind) {
                is MsgLikeKind.Message, is MsgLikeKind.Sticker, is MsgLikeKind.Redacted, is MsgLikeKind.UnableToDecrypt -> describe(c)
                else -> ""
            }
            else -> ""
        }
        if (text.isEmpty()) return null
        val name = (e.senderProfile as? ProfileDetails.Ready)?.displayName ?: Config.shortName(e.sender)
        return ChatMsg(
            id = item.uniqueId().id,
            sender = name,
            text = text,
            isOwn = e.isOwn,
            ts = e.timestamp.toLong(),
            sending = !e.isRemote,
        )
    }
}
