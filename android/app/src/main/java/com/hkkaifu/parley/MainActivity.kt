@file:OptIn(ExperimentalMaterial3Api::class)

package com.hkkaifu.parley

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.WindowManager
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIntent(intent)
        Notifier.ensureChannels(this)
        if (Build.VERSION.SDK_INT >= 33) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }
        setContent {
            MaterialTheme(colorScheme = androidx.compose.material3.lightColorScheme(primary = Brand)) {
                Root()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(i: Intent?) {
        i?.getStringExtra("roomId")?.let { Matrix.pendingRoom.value = it }
    }

    override fun onStart() {
        super.onStart()
        Matrix.appVisible = true
        Calls.appVisible = true
        Matrix.scope.launch { Matrix.resumeSync() }
        if (Matrix.phase.value == Phase.LoggedIn) KeepAliveService.start(this)
    }

    override fun onStop() {
        super.onStop()
        Matrix.appVisible = false
        Calls.appVisible = false
    }
}

@Composable
fun Root() {
    val phase by Matrix.phase.collectAsState()
    val call by Calls.phase.collectAsState()
    val ctx = LocalContext.current

    LaunchedEffect(Unit) {
        Calls.toast.collect { t ->
            if (t != null) {
                Toast.makeText(ctx, t, Toast.LENGTH_LONG).show()
                Calls.toast.value = null
            }
        }
    }
    // While a call is ringing / running the call screen may show over the lock screen and keeps the display on.
    LaunchedEffect(call) {
        val a = ctx as? Activity ?: return@LaunchedEffect
        val on = call != CallPhase.Idle
        if (Build.VERSION.SDK_INT >= 27) {
            a.setShowWhenLocked(on)
            a.setTurnScreenOn(on)
        } else {
            @Suppress("DEPRECATION")
            val f = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            @Suppress("DEPRECATION")
            if (on) a.window.addFlags(f) else a.window.clearFlags(f)
        }
        if (on) a.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else a.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    Box(Modifier.fillMaxSize()) {
        when (phase) {
            Phase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            Phase.LoggedOut -> LoginScreen()
            Phase.LoggedIn -> MainScreen()
        }
        if (call != CallPhase.Idle) CallScreen()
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
    val pending by Matrix.pendingRoom.collectAsState()
    val ctx = LocalContext.current
    LaunchedEffect(pending) {
        pending?.let { open = it; Matrix.pendingRoom.value = null }
    }
    LaunchedEffect(Unit) {
        // One-time hint so background delivery of messages and calls works on aggressive Android skins (Huawei etc.).
        val p = ctx.getSharedPreferences("ui", Context.MODE_PRIVATE)
        if (!p.getBoolean("guide_shown", false)) {
            p.edit().putBoolean("guide_shown", true).apply()
            Matrix.showGuide.value = true
        }
    }
    val id = open
    if (id == null) {
        RoomListScreen(onOpen = { open = it })
    } else {
        BackHandler { open = null }
        ChatScreen(id, onBack = { open = null })
    }
    val guide by Matrix.showGuide.collectAsState()
    if (guide) BackgroundGuideDialog { Matrix.showGuide.value = false }
}

@Composable
fun RoomListScreen(onOpen: (String) -> Unit) {
    val rooms by Matrix.rooms.collectAsState()
    val sync by Matrix.syncState.collectAsState()
    var menu by remember { mutableStateOf(false) }
    var addMenu by remember { mutableStateOf(false) }
    var newChat by remember { mutableStateOf(false) }
    var newGroup by remember { mutableStateOf(false) }
    var profile by remember { mutableStateOf(false) }
    var about by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(if (sync.startsWith("同步失败")) "连接失败" else "Parley") },
                actions = {
                    Box {
                        IconButton(onClick = { addMenu = true }) { Icon(Icons.Filled.Add, "新聊天") }
                        DropdownMenu(addMenu, { addMenu = false }) {
                            DropdownMenuItem(text = { Text("发起单聊") }, onClick = { addMenu = false; newChat = true })
                            DropdownMenuItem(text = { Text("创建群聊") }, onClick = { addMenu = false; newGroup = true })
                        }
                    }
                    Box {
                        TextButton(onClick = { menu = true }) { Text("更多") }
                        DropdownMenu(menu, { menu = false }) {
                            DropdownMenuItem(text = { Text("我的资料") }, onClick = { menu = false; profile = true })
                            DropdownMenuItem(text = { Text("后台运行设置") }, onClick = { menu = false; Matrix.showGuide.value = true })
                            DropdownMenuItem(text = { Text("关于") }, onClick = { menu = false; about = true })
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
                        Box(Modifier.padding(end = 12.dp)) { Avatar(r.name, r.avatarUrl, 48.dp) }
                        Column(Modifier.weight(1f)) {
                            Text(r.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
                            val preview = when {
                                r.isInvite -> "邀请你加入（点击接受）"
                                !r.isDirect && r.lastSender.isNotEmpty() && !r.lastIsOwn -> "${r.lastSender}: ${r.last}"
                                else -> r.last
                            }
                            Text(preview, maxLines = 1, overflow = TextOverflow.Ellipsis, color = Color.Gray)
                        }
                        Column(horizontalAlignment = Alignment.End) {
                            Text(fmtTime(r.ts), color = Color.Gray, style = MaterialTheme.typography.labelSmall)
                            if (r.isInvite) {
                                TextButton(onClick = { scope.launch { Matrix.declineInvite(r.id) } }) { Text("拒绝", color = Color.Red) }
                            } else if (r.unread > 0) {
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
    if (newGroup) NewGroupDialog(onDismiss = { newGroup = false }, onOpen = { newGroup = false; onOpen(it) })
    if (profile) ProfileDialog { profile = false }
    if (about) {
        AlertDialog(
            onDismissRequest = { about = false },
            title = { Text("Parley for Android") },
            text = { Text("账号：${Matrix.userId.value}\n服务器：${Config.serverName}\n\n端到端的体验与 iOS 版一致：文字、图片、文件、语音消息、表情、语音通话。") },
            confirmButton = { TextButton(onClick = { about = false }) { Text("好的") } },
        )
    }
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

@Composable
fun NewGroupDialog(onDismiss: () -> Unit, onOpen: (String) -> Unit) {
    var name by remember { mutableStateOf("") }
    var members by remember { mutableStateOf("") }
    var err by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("创建群聊") },
        text = {
            Column {
                OutlinedTextField(name, { name = it }, label = { Text("群名称") }, singleLine = true)
                OutlinedTextField(
                    members, { members = it }, label = { Text("成员用户名（用逗号或空格分隔）") },
                    modifier = Modifier.padding(top = 8.dp),
                )
                err?.let { Text(it, color = Color.Red, modifier = Modifier.padding(top = 8.dp)) }
            }
        },
        confirmButton = {
            TextButton(enabled = !busy && name.isNotBlank(), onClick = {
                busy = true
                scope.launch {
                    try {
                        val list = members.split(',', ' ', '，', '、', '\n').map { it.trim() }.filter { it.isNotEmpty() }
                        onOpen(Matrix.createGroup(name, list))
                    } catch (e: Exception) { err = "创建失败：${e.message}"; busy = false }
                }
            }) { Text(if (busy) "请稍候…" else "创建") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

@Composable
fun ProfileDialog(onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val current by Matrix.myName.collectAsState()
    val avatar by Matrix.myAvatar.collectAsState()
    var name by remember(current) { mutableStateOf(current) }
    var busy by remember { mutableStateOf(false) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri != null) scope.launch {
            busy = true
            val img = withContext(Dispatchers.IO) { Media.prepareImage(uri) }
            if (img != null) {
                val bytes = withContext(Dispatchers.IO) { img.file.readBytes() }
                Matrix.setMyAvatar(img.mime, bytes)
            } else Toast.makeText(ctx, "无法读取这张图片", Toast.LENGTH_SHORT).show()
            busy = false
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("我的资料") },
        text = {
            Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
                Avatar(current.ifEmpty { Matrix.userId.value }, avatar, 80.dp)
                TextButton(enabled = !busy, onClick = { pick.launch("image/*") }) { Text(if (busy) "处理中…" else "更换头像") }
                OutlinedTextField(name, { name = it }, label = { Text("昵称") }, singleLine = true)
                Text(Matrix.userId.value, color = Color.Gray, modifier = Modifier.padding(top = 8.dp))
            }
        },
        confirmButton = {
            TextButton(enabled = !busy && name.isNotBlank(), onClick = {
                scope.launch {
                    busy = true
                    if (name.trim() != current) Matrix.setMyName(name)
                    busy = false
                    onDismiss()
                }
            }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

/**
 * Starts system settings screens one after another. Huawei/HarmonyOS often accepts an intent and then closes the page
 * at once ("flash back"), or does not know it at all: in both cases the next, more general screen is opened.
 */
private class IntentChain(val ctx: Context) {
    private var queue: List<Intent> = emptyList()
    private var at = 0L

    fun run(list: List<Intent>) { queue = list; next() }

    private fun next() {
        while (queue.isNotEmpty()) {
            val i = queue.first()
            queue = queue.drop(1)
            try {
                ctx.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                at = System.currentTimeMillis()
                return
            } catch (_: Throwable) { /* not available on this phone: try the next one */ }
        }
    }

    /** Back in the app: if the page we opened closed within a moment, it did not really work. */
    fun onResume() {
        if (queue.isNotEmpty() && System.currentTimeMillis() - at < 1800) next() else queue = emptyList()
    }
}

/** Android phones (Huawei, Xiaomi, OPPO…) kill background apps; these switches keep messages and calls coming. */
@Composable
fun BackgroundGuideDialog(onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val chain = remember { IntentChain(ctx) }
    var tick by remember { mutableStateOf(0) }
    val pkg = ctx.packageName
    val pkgUri = Uri.parse("package:$pkg")

    androidx.compose.runtime.DisposableEffect(Unit) {
        val owner = ctx as? ComponentActivity
        val obs = androidx.lifecycle.LifecycleEventObserver { _, e ->
            if (e == androidx.lifecycle.Lifecycle.Event.ON_RESUME) { chain.onResume(); tick++ }
        }
        owner?.lifecycle?.addObserver(obs)
        onDispose { owner?.lifecycle?.removeObserver(obs) }
    }

    fun appDetails() = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkgUri)
    fun hw(cls: String) = Intent().setComponent(ComponentName("com.huawei.systemmanager", cls))

    // Current state, re-read every time we come back from a settings page (tick).
    val refreshed = tick   // reading it makes this block re-run after every return from a settings page
    val pm = ctx.getSystemService(android.os.PowerManager::class.java)
    val nm = ctx.getSystemService(android.app.NotificationManager::class.java)
    val battery = runCatching { pm.isIgnoringBatteryOptimizations(pkg) }.getOrDefault(false)
    val notif = androidx.core.app.NotificationManagerCompat.from(ctx).areNotificationsEnabled()
    val chImp = if (Build.VERSION.SDK_INT >= 26)
        runCatching { nm.getNotificationChannel(Notifier.CH_CALL)?.importance }.getOrNull() else null
    val chOk = notif && (chImp == null || chImp >= android.app.NotificationManager.IMPORTANCE_HIGH)
    val fsi = if (Build.VERSION.SDK_INT >= 34) runCatching { nm.canUseFullScreenIntent() }.getOrDefault(true) else true
    fun mark(ok: Boolean) = if (ok) "  ✓已开启" else "  ✗未开启"

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("让消息和来电不漏接") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(
                    "安卓手机没有苹果那样的系统推送，Parley 靠后台常驻和系统推送来收消息和来电。请依次打开下面几项，否则锁屏或切走应用后可能收不到：",
                    modifier = Modifier.padding(bottom = 8.dp),
                )
                Text(Diag.summary(ctx), color = Color(0xFF6B7280), modifier = Modifier.padding(bottom = 8.dp))
                TextButton(onClick = {
                    chain.run(
                        listOf(
                            Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkgUri),
                            Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
                            hw("com.huawei.systemmanager.power.ui.HwPowerManagerActivity"),
                            hw("com.huawei.systemmanager.optimize.process.ProtectActivity"),
                            appDetails(),
                        )
                    )
                }) { Text("1. 允许后台运行（忽略电池优化）" + mark(battery)) }
                TextButton(onClick = {
                    chain.run(
                        listOf(
                            hw("com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
                            hw("com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity"),
                            appDetails(),
                        )
                    )
                }) { Text("2. 华为/荣耀：应用启动管理 → Parley 设为“手动管理”并全开") }
                TextButton(onClick = {
                    val l = mutableListOf<Intent>()
                    if (Build.VERSION.SDK_INT >= 26)
                        l += Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, pkg).putExtra(Settings.EXTRA_CHANNEL_ID, Notifier.CH_CALL)
                    l += Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
                    l += appDetails()
                    chain.run(l)
                }) { Text("3. 通知设置：允许通知，“来电”选最高重要性、有铃声" + mark(chOk)) }
                if (Build.VERSION.SDK_INT >= 34) {
                    TextButton(onClick = {
                        chain.run(
                            listOf(
                                Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, pkgUri),
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, pkg),
                                appDetails(),
                            )
                        )
                    }) { Text("4. 允许全屏通知（锁屏时显示来电界面）" + mark(fsi)) }
                }
                Text(
                    "6. 锁定任务卡片（很重要）：打开“最近任务”，在 Parley 的卡片上向下拉，出现小锁图标即已锁定。" +
                        "没有锁定时，在最近任务里把 Parley 上划关掉，系统会彻底结束它，之后就收不到来电；锁定后一键清理和上划都不会关掉它。",
                    color = Color(0xFFB45309), modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                )
                TextButton(onClick = { chain.run(listOf(appDetails())) }) { Text("其他：应用详情（电池、自启动、锁屏显示等）") }
                Text(
                    "如果点按后系统页面一闪而过，会自动换成更通用的页面；仍不行请手动：设置 → 应用 → Parley → 电池 → 不受限制，通知 → 全屏通知。",
                    color = Color(0xFF6B7280), modifier = Modifier.padding(top = 4.dp, bottom = 4.dp),
                )
                TextButton(onClick = {
                    Notifier.ensureChannels(ctx)
                    Toast.makeText(ctx, "请立即锁屏，约 8 秒后会模拟来电响铃 15 秒", Toast.LENGTH_LONG).show()
                    Matrix.scope.launch {
                        kotlinx.coroutines.delay(8000)
                        Notifier.incomingCall(ctx, "测试来电")
                        Hms.note(ctx, "本机测试来电")
                        kotlinx.coroutines.delay(15000)
                        Notifier.cancelCall(ctx)
                    }
                }) { Text("5. 测试来电提醒（锁屏后看是否响铃）") }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("完成") } },
    )
}
