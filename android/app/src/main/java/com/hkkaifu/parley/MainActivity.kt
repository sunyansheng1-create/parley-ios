package com.hkkaifu.parley

import android.Manifest
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Add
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private val Brand = Color(0xFF2F6BFF)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 33) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }
        setContent {
            MaterialTheme(colorScheme = androidx.compose.material3.lightColorScheme(primary = Brand)) {
                Root()
            }
        }
    }

    override fun onStart() {
        super.onStart()
        Matrix.scope.launch { Matrix.resumeSync() }
    }

    override fun onStop() {
        super.onStop()
        // Phase 1 has no background push yet: keep syncing while the app is on screen only.
        Matrix.scope.launch { Matrix.pauseSync() }
    }
}

@Composable
fun Root() {
    val phase by Matrix.phase.collectAsState()
    when (phase) {
        Phase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        Phase.LoggedOut -> LoginScreen()
        Phase.LoggedIn -> MainScreen()
    }
}

@Composable
fun LoginScreen() {
    var user by remember { mutableStateOf("") }
    var pass by remember { mutableStateOf("") }
    var signUp by remember { mutableStateOf(false) }
    val busy by Matrix.busy.collectAsState()
    val error by Matrix.loginError.collectAsState()
    val scope = rememberCoroutineScope()
    Column(
        Modifier.fillMaxSize().padding(28.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        Text("Parley", style = MaterialTheme.typography.displaySmall, color = Brand)
        Text(if (signUp) "创建新账号" else "登录", Modifier.padding(top = 4.dp, bottom = 24.dp))
        OutlinedTextField(
            user, { user = it }, Modifier.fillMaxWidth(),
            label = { Text("用户名") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email),
        )
        OutlinedTextField(
            pass, { pass = it }, Modifier.fillMaxWidth().padding(top = 12.dp),
            label = { Text("密码") }, singleLine = true,
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
        )
        error?.let { Text(it, color = Color.Red, modifier = Modifier.padding(top = 12.dp)) }
        Button(
            onClick = {
                scope.launch { if (signUp) Matrix.register(user, pass) else Matrix.login(user, pass) }
            },
            enabled = !busy && user.isNotBlank() && pass.isNotEmpty(),
            modifier = Modifier.fillMaxWidth().padding(top = 20.dp),
        ) { Text(if (busy) "请稍候…" else if (signUp) "注册并登录" else "登录") }
        TextButton(onClick = { signUp = !signUp; Matrix.loginError.value = null }) {
            Text(if (signUp) "已有账号？去登录" else "没有账号？注册一个")
        }
    }
}

@Composable
fun MainScreen() {
    var open by remember { mutableStateOf<String?>(null) }
    val id = open
    if (id == null) {
        RoomListScreen(onOpen = { open = it })
    } else {
        BackHandler { open = null }
        ChatScreen(id, onBack = { open = null })
    }
}

private fun fmtTime(ts: Long): String {
    if (ts <= 0) return ""
    val now = System.currentTimeMillis()
    val pattern = if (now - ts < 20 * 3600 * 1000L) "HH:mm" else "MM-dd"
    return SimpleDateFormat(pattern, Locale.getDefault()).format(Date(ts))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RoomListScreen(onOpen: (String) -> Unit) {
    val rooms by Matrix.rooms.collectAsState()
    val sync by Matrix.syncState.collectAsState()
    var menu by remember { mutableStateOf(false) }
    var newChat by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(if (sync.startsWith("同步失败")) "连接失败" else "Parley") },
                actions = {
                    IconButton(onClick = { newChat = true }) { Icon(Icons.Filled.Add, "新聊天") }
                    Box {
                        TextButton(onClick = { menu = true }) { Text("更多") }
                        DropdownMenu(menu, { menu = false }) {
                            DropdownMenuItem(text = { Text("退出登录") }, onClick = {
                                menu = false
                                scope.launch { Matrix.logout() }
                            })
                        }
                    }
                },
            )
        },
    ) { pad ->
        Column(Modifier.padding(pad)) {
            if (sync.startsWith("同步失败")) Text(sync, color = Color.Red, modifier = Modifier.padding(12.dp))
            if (rooms.isEmpty()) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text("还没有聊天，点右上角 + 开始", color = Color.Gray)
                }
            }
            LazyColumn(Modifier.fillMaxSize()) {
                items(rooms, key = { it.id }) { r ->
                    Row(
                        Modifier.fillMaxWidth().clickable {
                            if (r.isInvite) scope.launch { Matrix.acceptInvite(r.id) } else onOpen(r.id)
                        }.padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            Modifier.padding(end = 12.dp).background(Brand, CircleShape).padding(14.dp),
                            contentAlignment = Alignment.Center,
                        ) { Text(r.name.take(1).uppercase(), color = Color.White) }
                        Column(Modifier.weight(1f)) {
                            Text(r.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
                            Text(
                                if (r.isInvite) "邀请你加入（点击接受）" else r.last,
                                maxLines = 1, overflow = TextOverflow.Ellipsis, color = Color.Gray,
                            )
                        }
                        Column(horizontalAlignment = Alignment.End) {
                            Text(fmtTime(r.ts), color = Color.Gray, style = MaterialTheme.typography.labelSmall)
                            if (r.unread > 0) {
                                Text(
                                    if (r.unread > 99) "99+" else r.unread.toString(),
                                    color = Color.White, style = MaterialTheme.typography.labelSmall,
                                    modifier = Modifier.padding(top = 4.dp).background(Color.Red, CircleShape)
                                        .padding(horizontal = 6.dp, vertical = 1.dp),
                                )
                            }
                        }
                    }
                    HorizontalDivider()
                }
            }
        }
    }
    if (newChat) NewChatDialog(onDismiss = { newChat = false }, onOpen = { newChat = false; onOpen(it) })
}

@Composable
fun NewChatDialog(onDismiss: () -> Unit, onOpen: (String) -> Unit) {
    var name by remember { mutableStateOf("") }
    var err by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("发起聊天") },
        text = {
            Column {
                OutlinedTextField(name, { name = it }, label = { Text("对方用户名") }, singleLine = true)
                err?.let { Text(it, color = Color.Red, modifier = Modifier.padding(top = 8.dp)) }
            }
        },
        confirmButton = {
            TextButton(enabled = !busy && name.isNotBlank(), onClick = {
                busy = true
                scope.launch {
                    try { onOpen(Matrix.openDirectChat(name)) } catch (e: Exception) { err = "无法发起：${e.message}"; busy = false }
                }
            }) { Text(if (busy) "请稍候…" else "开始") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChatScreen(roomId: String, onBack: () -> Unit) {
    val room = remember(roomId) { Matrix.room(roomId) }
    if (room == null) {
        LaunchedEffect(Unit) { onBack() }
        return
    }
    val model = remember(roomId) { ChatModel(room) }
    LaunchedEffect(roomId) { model.start() }
    androidx.compose.runtime.DisposableEffect(roomId) { onDispose { model.stop() } }

    val msgs by model.messages.collectAsState()
    val title by model.title.collectAsState()
    var text by remember { mutableStateOf("") }
    val listState = rememberLazyListState()
    LaunchedEffect(msgs.lastOrNull()?.id, msgs.size) {
        if (msgs.isNotEmpty()) listState.animateScrollToItem(msgs.size - 1)
    }
    Scaffold(
        modifier = Modifier.imePadding(),
        topBar = {
            TopAppBar(
                title = { Text(title) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "返回") } },
            )
        },
        bottomBar = {
            Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    text, { text = it }, Modifier.weight(1f), placeholder = { Text("消息") }, maxLines = 4,
                )
                IconButton(enabled = text.isNotBlank(), onClick = { model.send(text); text = "" }) {
                    Icon(Icons.AutoMirrored.Filled.Send, "发送", tint = Brand)
                }
            }
        },
    ) { pad ->
        LazyColumn(Modifier.padding(pad).fillMaxSize(), state = listState) {
            item {
                TextButton(onClick = { model.loadOlder() }, modifier = Modifier.fillMaxWidth()) { Text("加载更早的消息") }
            }
            items(msgs, key = { it.id }) { m ->
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 3.dp),
                    horizontalArrangement = if (m.isOwn) Arrangement.End else Arrangement.Start,
                ) {
                    Column(
                        Modifier.widthIn(max = 290.dp)
                            .background(if (m.isOwn) Brand else Color(0xFFEDEDED), RoundedCornerShape(14.dp))
                            .padding(horizontal = 12.dp, vertical = 8.dp)
                    ) {
                        if (!m.isOwn) Text(m.sender, color = Color.Gray, style = MaterialTheme.typography.labelSmall)
                        Text(m.text, color = if (m.isOwn) Color.White else Color.Black)
                        Text(
                            (if (m.sending) "发送中 " else "") + fmtTime(m.ts),
                            color = if (m.isOwn) Color(0xCCFFFFFF) else Color.Gray,
                            style = MaterialTheme.typography.labelSmall,
                        )
                    }
                }
            }
        }
    }
}
