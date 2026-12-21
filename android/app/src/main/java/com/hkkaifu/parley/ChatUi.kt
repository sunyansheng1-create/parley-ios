@file:OptIn(ExperimentalFoundationApi::class, ExperimentalMaterial3Api::class)

package com.hkkaifu.parley

import android.Manifest
import android.content.pm.PackageManager
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.InsertDriveFile
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.EmojiEmotions
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

private val OtherBubble = Color(0xFFEDEDED)

@Composable
fun ChatScreen(roomId: String, onBack: () -> Unit) {
    val room = remember(roomId) { Matrix.room(roomId) }
    if (room == null) {
        LaunchedEffect(Unit) { onBack() }
        return
    }
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val model = remember(roomId) { ChatModel(room) }
    LaunchedEffect(roomId) { model.start() }
    DisposableEffect(roomId) {
        Matrix.openRoomId = roomId
        Notifier.cancelRoom(ctx, roomId)
        onDispose {
            Matrix.openRoomId = null
            model.stop()
            VoicePlayer.stop()
        }
    }

    val msgs by model.messages.collectAsState()
    val title by model.title.collectAsState()
    val typing by model.typing.collectAsState()
    val error by model.error.collectAsState()
    val isDirect by model.isDirect.collectAsState()
    val peerId by model.peerId.collectAsState()
    val avatarUrl by model.avatarUrl.collectAsState()
    val memberCount by model.memberCount.collectAsState()

    var text by remember { mutableStateOf("") }
    var replyTo by remember { mutableStateOf<ChatMsg?>(null) }
    var emojiOpen by remember { mutableStateOf(false) }
    var attachMenu by remember { mutableStateOf(false) }
    var viewer by remember { mutableStateOf<ChatMsg?>(null) }
    var info by remember { mutableStateOf(false) }
    val recorder = remember { VoiceRecorder() }
    val recording by recorder.recording.collectAsState()
    val elapsed by recorder.elapsedMs.collectAsState()
    val startCall = rememberCallStarter()
    val listState = rememberLazyListState()

    LaunchedEffect(error) {
        error?.let { Toast.makeText(ctx, it, Toast.LENGTH_LONG).show(); model.error.value = null }
    }
    LaunchedEffect(msgs.lastOrNull()?.id) {
        if (msgs.isNotEmpty()) listState.scrollToItem(msgs.size)
    }
    DisposableEffect(Unit) { onDispose { recorder.cancel() } }

    val pickImage = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri != null) scope.launch {
            val img = withContext(Dispatchers.IO) { Media.prepareImage(uri) }
            if (img == null) Toast.makeText(ctx, "无法读取这张图片", Toast.LENGTH_SHORT).show()
            else { model.sendImage(img, replyTo); replyTo = null }
        }
    }
    val pickFile = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri != null) scope.launch {
            val f = withContext(Dispatchers.IO) { Media.copyToCache(uri) }
            if (f == null) Toast.makeText(ctx, "无法读取这个文件", Toast.LENGTH_SHORT).show()
            else if (f.size > 100L * 1024 * 1024) Toast.makeText(ctx, "文件太大（超过 100 MB）", Toast.LENGTH_SHORT).show()
            else { model.sendFile(f, replyTo); replyTo = null }
        }
    }
    var cameraFile by remember { mutableStateOf<Pair<File, Uri>?>(null) }
    val camera = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        val cf = cameraFile
        cameraFile = null
        if (ok && cf != null) scope.launch {
            val img = withContext(Dispatchers.IO) { Media.prepareImage(cf.second) }
            if (img != null) { model.sendImage(img, replyTo); replyTo = null }
        }
    }
    val micPerm = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) {
            if (!recorder.start(ctx)) Toast.makeText(ctx, "无法开始录音", Toast.LENGTH_SHORT).show()
        } else Toast.makeText(ctx, "需要麦克风权限才能录音", Toast.LENGTH_SHORT).show()
    }
    fun startRecording() {
        VoicePlayer.stop()
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            if (!recorder.start(ctx)) Toast.makeText(ctx, "无法开始录音", Toast.LENGTH_SHORT).show()
        } else micPerm.launch(Manifest.permission.RECORD_AUDIO)
    }

    Scaffold(
        modifier = Modifier.imePadding(),
        topBar = {
            TopAppBar(
                title = {
                    Row(Modifier.clickable { info = true }, verticalAlignment = Alignment.CenterVertically) {
                        Avatar(title, avatarUrl, 36.dp)
                        Column(Modifier.padding(start = 10.dp)) {
                            Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
                            val sub = when {
                                typing -> "对方正在输入…"
                                !isDirect && memberCount > 0 -> "${memberCount} 人"
                                else -> ""
                            }
                            if (sub.isNotEmpty()) Text(sub, style = MaterialTheme.typography.labelSmall, color = Color.Gray)
                        }
                    }
                },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "返回") } },
                actions = {
                    val pid = peerId
                    if (isDirect && pid != null) {
                        IconButton(onClick = { startCall(pid, title, roomId) }) { Icon(Icons.Filled.Call, "语音通话", tint = Brand) }
                    }
                },
            )
        },
        bottomBar = {
            Column(Modifier.fillMaxWidth().background(Color.White)) {
                HorizontalDivider()
                replyTo?.let { r ->
                    Row(Modifier.fillMaxWidth().background(Color(0xFFF3F5F8)).padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("回复 ${r.sender}", color = Brand, style = MaterialTheme.typography.labelSmall)
                            Text(previewOf(r), maxLines = 1, overflow = TextOverflow.Ellipsis, color = Color.Gray, style = MaterialTheme.typography.bodySmall)
                        }
                        IconButton(onClick = { replyTo = null }) { Icon(Icons.Filled.Close, "取消回复") }
                    }
                }
                if (recording) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(10.dp).background(Color.Red, CircleShape))
                        Text("  录音中 ${fmtDur(elapsed)}", Modifier.weight(1f), color = Color.Red)
                        TextButton(onClick = { recorder.cancel() }) { Text("取消") }
                        Button(onClick = {
                            val r = recorder.stop()
                            if (r == null) Toast.makeText(ctx, "录音时间太短", Toast.LENGTH_SHORT).show()
                            else { model.sendVoice(r, replyTo); replyTo = null }
                        }) { Text("发送") }
                    }
                } else {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Box {
                            IconButton(onClick = { attachMenu = true }) { Icon(Icons.Filled.Add, "更多", tint = Brand) }
                            DropdownMenu(attachMenu, { attachMenu = false }) {
                                DropdownMenuItem(text = { Text("相册图片") }, onClick = { attachMenu = false; pickImage.launch("image/*") })
                                DropdownMenuItem(text = { Text("拍照") }, onClick = {
                                    attachMenu = false
                                    val t = Media.cameraTarget()
                                    cameraFile = t
                                    camera.launch(t.second)
                                })
                                DropdownMenuItem(text = { Text("文件") }, onClick = { attachMenu = false; pickFile.launch("*/*") })
                            }
                        }
                        OutlinedTextField(
                            text, { text = it; model.setTyping(it.isNotEmpty()) },
                            Modifier.weight(1f), placeholder = { Text("消息") }, maxLines = 4,
                        )
                        IconButton(onClick = {
                            emojiOpen = !emojiOpen
                            if (emojiOpen) focus.clearFocus()
                        }) { Icon(if (emojiOpen) Icons.Filled.Keyboard else Icons.Filled.EmojiEmotions, "表情", tint = Brand) }
                        if (text.isBlank()) {
                            IconButton(onClick = { startRecording() }) { Icon(Icons.Filled.Mic, "语音", tint = Brand) }
                        } else {
                            IconButton(onClick = {
                                model.send(text, replyTo)
                                text = ""
                                replyTo = null
                            }) { Icon(Icons.AutoMirrored.Filled.Send, "发送", tint = Brand) }
                        }
                    }
                }
                if (emojiOpen && !recording) EmojiPanel { text += it; model.setTyping(true) }
            }
        },
    ) { pad ->
        LazyColumn(Modifier.padding(pad).fillMaxSize(), state = listState) {
            item {
                TextButton(onClick = { model.loadOlder() }, modifier = Modifier.fillMaxWidth()) { Text("加载更早的消息") }
            }
            items(msgs, key = { it.id }) { m ->
                MessageRow(
                    m, isDirect,
                    onReply = { replyTo = m },
                    onDelete = { model.delete(m) },
                    onReact = { model.react(m, it) },
                    onImage = { viewer = m },
                )
            }
        }
    }

    viewer?.let { ImageViewer(it) { viewer = null } }
    if (info) RoomInfoDialog(model, roomId, title, isDirect, peerId, avatarUrl, onDismiss = { info = false }, onLeft = { info = false; onBack() })
}

private fun previewOf(m: ChatMsg): String = when (m.kind) {
    Kind.Image -> "[图片]"
    Kind.File -> "[文件] ${m.filename}"
    Kind.Voice -> "[语音]"
    else -> m.text
}

// ---------------------------------------------------------------------------- one message

private val QuickReactions = listOf("👍", "❤️", "😂", "😮", "😢", "🙏")

@Composable
fun MessageRow(
    m: ChatMsg,
    isDirect: Boolean,
    onReply: () -> Unit,
    onDelete: () -> Unit,
    onReact: (String) -> Unit,
    onImage: () -> Unit,
) {
    if (m.kind == Kind.Notice) {
        Box(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 6.dp), contentAlignment = Alignment.Center) {
            Text(
                m.text, color = Color(0xFF6B7280), fontSize = 12.sp,
                modifier = Modifier.background(Color(0xFFF1F3F6), RoundedCornerShape(10.dp)).padding(horizontal = 10.dp, vertical = 4.dp),
            )
        }
        return
    }
    val ctx = LocalContext.current
    val clip = LocalClipboardManager.current
    var menu by remember { mutableStateOf(false) }
    val fg = if (m.isOwn) Color.White else Color.Black
    val sub = if (m.isOwn) Color(0xCCFFFFFF) else Color.Gray

    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 3.dp),
        horizontalArrangement = if (m.isOwn) Arrangement.End else Arrangement.Start,
    ) {
        Box {
            Column(
                Modifier.widthIn(max = 290.dp)
                    .background(if (m.isOwn) Brand else OtherBubble, RoundedCornerShape(14.dp))
                    .padding(horizontal = 12.dp, vertical = 8.dp)
            ) {
                if (!m.isOwn && !isDirect) Text(m.sender, color = Color(0xFF2F6BFF), style = MaterialTheme.typography.labelSmall)
                m.reply?.let { r ->
                    Row(Modifier.padding(vertical = 4.dp).height(IntrinsicSize.Min)) {
                        Box(Modifier.width(3.dp).fillMaxHeight().background(if (m.isOwn) Color.White else Brand))
                        Column(Modifier.padding(start = 6.dp)) {
                            if (r.sender.isNotEmpty()) Text(r.sender, color = sub, fontWeight = FontWeight.Bold, fontSize = 12.sp)
                            Text(r.text, color = sub, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
                when (m.kind) {
                    Kind.Image -> ImageContent(m, onImage) { menu = true }
                    Kind.File -> FileContent(m, fg, sub) { menu = true }
                    Kind.Voice -> VoiceContent(m, fg) { menu = true }
                    else -> {}
                }
                if (m.text.isNotEmpty() && m.kind != Kind.Notice) {
                    Text(
                        m.text, color = fg,
                        modifier = Modifier.combinedClickable(onClick = {}, onLongClick = { menu = true }),
                    )
                }
                if (m.reactions.isNotEmpty()) {
                    Row(Modifier.padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        for (r in m.reactions) {
                            Text(
                                "${r.key} ${r.count}", fontSize = 12.sp, color = if (r.mine) Color.White else Color.Black,
                                modifier = Modifier
                                    .background(if (r.mine) Color(0xFF1B4FD1) else Color.White, RoundedCornerShape(10.dp))
                                    .clickable { onReact(r.key) }
                                    .padding(horizontal = 6.dp, vertical = 2.dp),
                            )
                        }
                    }
                }
                Text(
                    (if (m.failed) "发送失败 " else if (m.sending) "发送中 " else "") + fmtTime(m.ts) + (if (m.isOwn && m.read) " 已读" else ""),
                    color = if (m.failed) Color(0xFFFFB4B4) else sub,
                    style = MaterialTheme.typography.labelSmall,
                )
            }
            DropdownMenu(menu, { menu = false }) {
                Row(Modifier.padding(horizontal = 8.dp)) {
                    for (e in QuickReactions) {
                        Text(e, fontSize = 24.sp, modifier = Modifier.clickable { menu = false; onReact(e) }.padding(6.dp))
                    }
                }
                DropdownMenuItem(text = { Text("回复") }, onClick = { menu = false; onReply() })
                if (m.text.isNotEmpty()) {
                    DropdownMenuItem(text = { Text("复制") }, onClick = { menu = false; clip.setText(AnnotatedString(m.text)) })
                }
                if (m.isOwn && m.eot != null) {
                    DropdownMenuItem(text = { Text("撤回", color = Color.Red) }, onClick = { menu = false; onDelete() })
                }
            }
        }
    }
}

@Composable
private fun ImageContent(m: ChatMsg, onOpen: () -> Unit, onLong: () -> Unit) {
    val bmp = rememberBitmap(m.source, 640)
    val ratio = if (m.width > 0 && m.height > 0) (m.width.toFloat() / m.height).coerceIn(0.5f, 2.2f) else 1.33f
    Box(
        Modifier.widthIn(max = 230.dp).fillMaxWidth().padding(vertical = 2.dp)
            .aspectRatio(ratio)
            .clip(RoundedCornerShape(10.dp)).background(Color(0x22000000))
            .combinedClickable(onClick = onOpen, onLongClick = onLong),
        contentAlignment = Alignment.Center,
    ) {
        if (bmp != null) {
            Image(bmp.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        } else CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
    }
}

@Composable
private fun FileContent(m: ChatMsg, fg: Color, sub: Color, onLong: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    Row(
        Modifier.combinedClickable(onClick = {
            val src = m.source ?: return@combinedClickable
            if (busy) return@combinedClickable
            busy = true
            scope.launch {
                val f = Media.download(src, m.filename.ifEmpty { "file" })
                busy = false
                if (f != null) Media.openFile(ctx, f, m.mime) else Toast.makeText(ctx, "下载失败", Toast.LENGTH_SHORT).show()
            }
        }, onLongClick = onLong).padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (busy) CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.dp, color = fg)
        else Icon(Icons.AutoMirrored.Filled.InsertDriveFile, null, tint = fg, modifier = Modifier.size(32.dp))
        Column(Modifier.padding(start = 8.dp)) {
            Text(m.filename.ifEmpty { "文件" }, color = fg, maxLines = 2, overflow = TextOverflow.Ellipsis)
            val s = fmtSize(m.size)
            if (s.isNotEmpty()) Text(s, color = sub, fontSize = 12.sp)
        }
    }
}

@Composable
private fun VoiceContent(m: ChatMsg, fg: Color, onLong: () -> Unit) {
    val playing by VoicePlayer.playingId.collectAsState()
    val loading by VoicePlayer.loadingId.collectAsState()
    val progress by VoicePlayer.progress.collectAsState()
    val isPlaying = playing == m.id
    Row(
        Modifier.combinedClickable(onClick = {
            val src = m.source ?: return@combinedClickable
            VoicePlayer.toggle(m.id, src, m.filename.ifEmpty { "voice.m4a" })
        }, onLongClick = onLong),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (loading == m.id) CircularProgressIndicator(Modifier.size(28.dp).padding(2.dp), strokeWidth = 2.dp, color = fg)
        else Icon(if (isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow, "播放", tint = fg, modifier = Modifier.size(32.dp))
        Spacer(Modifier.width(6.dp))
        Waveform(m.waveform, if (isPlaying) progress else 0f, fg)
        Spacer(Modifier.width(8.dp))
        Text(fmtDur(m.durationMs), color = fg, fontSize = 13.sp)
    }
}

@Composable
private fun Waveform(samples: List<Float>, progress: Float, color: Color) {
    val bars = if (samples.isEmpty()) List(28) { 0.3f } else samples
    Canvas(Modifier.width(110.dp).height(28.dp)) {
        val n = bars.size
        val step = size.width / n
        for (i in 0 until n) {
            val h = (bars[i].coerceIn(0.08f, 1f)) * size.height
            val x = i * step + step / 2
            val played = i.toFloat() / n < progress
            drawLine(
                color = if (played) color else color.copy(alpha = 0.45f),
                start = Offset(x, (size.height - h) / 2),
                end = Offset(x, (size.height + h) / 2),
                strokeWidth = (step * 0.6f).coerceAtLeast(2f),
                cap = StrokeCap.Round,
            )
        }
    }
}

@Composable
fun ImageViewer(m: ChatMsg, onClose: () -> Unit) {
    val bmp = rememberBitmap(m.source, 0)
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black).clickable { onClose() }, contentAlignment = Alignment.Center) {
            if (bmp != null) Image(bmp.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
            else CircularProgressIndicator(color = Color.White)
        }
    }
}

// ---------------------------------------------------------------------------- emoji

private val EmojiCats: List<Pair<String, List<String>>> = listOf(
    "😀" to ("😀 😃 😄 😁 😆 😅 🤣 😂 🙂 🙃 😉 😊 😇 🥰 😍 🤩 😘 😗 😚 😙 😋 😛 😜 🤪 😝 🤑 🤗 🤭 🤫 🤔 🤐 🤨 😐 😑 😶 😏 😒 🙄 😬 🤥 😌 😔 😪 🤤 😴 😷 🤒 🤕 🤢 🤮 🤧 🥵 🥶 🥴 😵 🤯 🤠 🥳 😎 🤓 🧐 😕 😟 🙁 ☹️ 😮 😯 😲 😳 🥺 😦 😧 😨 😰 😥 😢 😭 😱 😖 😣 😞 😓 😩 😫 🥱 😤 😡 😠 🤬 😈 👿 💀 💩 🤡 👻 👽 🤖").split(" "),
    "👍" to ("👍 👎 👌 ✌️ 🤞 🤟 🤘 🤙 👈 👉 👆 👇 ☝️ ✋ 🤚 🖐 🖖 👋 🤝 🙏 💪 👏 🙌 👐 🤲 ✍️ 💅 👀 👂 👃 👄 🧠 👶 👦 👧 👨 👩 👴 👵 🙋 🙆 🙅 🤷 🤦 🙇").split(" "),
    "❤️" to ("❤️ 🧡 💛 💚 💙 💜 🖤 🤍 🤎 💔 💕 💞 💓 💗 💖 💘 💝 💟 ❣️ 💋 💯 💢 💥 💫 💦 💨 🔥 ⭐ 🌟 ✨ ⚡ 🎉 🎊 🎈 🎁 🏆 🥇 🎵 🎶").split(" "),
    "🐶" to ("🐶 🐱 🐭 🐹 🐰 🦊 🐻 🐼 🐨 🐯 🦁 🐮 🐷 🐸 🐵 🙈 🙉 🙊 🐔 🐧 🐦 🐤 🦆 🦉 🐺 🐴 🦄 🐝 🐛 🦋 🐌 🐞 🐢 🐍 🐙 🦑 🦀 🐠 🐬 🐳 🦈 🌸 🌹 🌻 🌲 🌴 🍀 🍁").split(" "),
    "🍔" to ("🍎 🍊 🍋 🍌 🍉 🍇 🍓 🍒 🍑 🥭 🍍 🥥 🥝 🍅 🥑 🌽 🥕 🍞 🧀 🍳 🥓 🍔 🍟 🍕 🌭 🌮 🍜 🍝 🍣 🍤 🍙 🍚 🍦 🍰 🎂 🍩 🍪 🍫 🍬 ☕ 🍵 🍺 🍻 🥂 🍷 🥃 🍹").split(" "),
    "⚽" to ("⚽ 🏀 🏈 ⚾ 🎾 🏐 🏓 🏸 🥊 🎯 🎮 🎲 🎸 🎹 🎤 🎧 🎬 📷 📱 💻 ⌚ 💡 🔑 🔒 📌 📎 ✏️ 📚 💰 💳 🚗 🚕 🚌 🚲 ✈️ 🚀 🏠 🏢 🌍 🌙 ☀️ ⛅ 🌧 ❄️ 🌈").split(" "),
)

@Composable
fun EmojiPanel(onPick: (String) -> Unit) {
    var cat by remember { mutableStateOf(0) }
    Column(Modifier.fillMaxWidth().height(260.dp).background(Color(0xFFF7F8FA))) {
        Row(Modifier.fillMaxWidth()) {
            EmojiCats.forEachIndexed { i, c ->
                Text(
                    c.first, fontSize = 22.sp,
                    modifier = Modifier.weight(1f).clickable { cat = i }
                        .background(if (i == cat) Color(0xFFE3E8F2) else Color.Transparent).padding(vertical = 8.dp),
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
            }
        }
        LazyVerticalGrid(GridCells.Fixed(8), Modifier.fillMaxSize()) {
            gridItems(EmojiCats[cat].second) { e ->
                Text(
                    e, fontSize = 26.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    modifier = Modifier.clickable { onPick(e) }.padding(vertical = 8.dp),
                )
            }
        }
    }
}

// ---------------------------------------------------------------------------- room info

@Composable
fun RoomInfoDialog(
    model: ChatModel, roomId: String, title: String, isDirect: Boolean, peerId: String?, avatarUrl: String?,
    onDismiss: () -> Unit, onLeft: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current
    var members by remember { mutableStateOf<List<MemberUi>>(emptyList()) }
    var invite by remember { mutableStateOf("") }
    var name by remember(title) { mutableStateOf(title) }
    var busy by remember { mutableStateOf(false) }
    var confirmLeave by remember { mutableStateOf(false) }
    LaunchedEffect(roomId) { members = model.members() }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Avatar(title, avatarUrl, 44.dp)
                Text(title, Modifier.padding(start = 12.dp), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        },
        text = {
            Column {
                if (isDirect) {
                    Text(peerId ?: "", color = Color.Gray)
                } else {
                    OutlinedTextField(name, { name = it }, label = { Text("群名称") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    TextButton(enabled = !busy && name.isNotBlank() && name != title, onClick = {
                        busy = true
                        scope.launch {
                            runCatching { model.rename(name) }.onFailure { Toast.makeText(ctx, "改名失败：${it.message}", Toast.LENGTH_SHORT).show() }
                            busy = false
                        }
                    }) { Text("修改群名称") }
                    OutlinedTextField(invite, { invite = it }, label = { Text("邀请成员（用户名）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    TextButton(enabled = !busy && invite.isNotBlank(), onClick = {
                        busy = true
                        scope.launch {
                            runCatching { model.invite(invite) }
                                .onSuccess { invite = ""; members = model.members(); Toast.makeText(ctx, "已发出邀请", Toast.LENGTH_SHORT).show() }
                                .onFailure { Toast.makeText(ctx, "邀请失败：${it.message}", Toast.LENGTH_SHORT).show() }
                            busy = false
                        }
                    }) { Text("发出邀请") }
                    Text("成员（${members.size}）", fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 8.dp))
                    LazyColumn(Modifier.heightIn(max = 220.dp)) {
                        items(members, key = { it.userId }) { m ->
                            Row(Modifier.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                                Avatar(m.name, m.avatar, 30.dp)
                                Text(m.name, Modifier.padding(start = 10.dp))
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
        dismissButton = {
            TextButton(onClick = { confirmLeave = true }) { Text(if (isDirect) "删除聊天" else "退出群聊", color = Color.Red) }
        },
    )
    if (confirmLeave) {
        AlertDialog(
            onDismissRequest = { confirmLeave = false },
            title = { Text(if (isDirect) "删除这个聊天？" else "退出这个群聊？") },
            text = { Text("聊天记录会从你的列表中移除。") },
            confirmButton = {
                TextButton(onClick = {
                    confirmLeave = false
                    scope.launch {
                        runCatching { model.leave() }
                        onLeft()
                    }
                }) { Text("确定", color = Color.Red) }
            },
            dismissButton = { TextButton(onClick = { confirmLeave = false }) { Text("取消") } },
        )
    }
}
