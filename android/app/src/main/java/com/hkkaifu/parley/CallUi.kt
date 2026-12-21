package com.hkkaifu.parley

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.CallEnd
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MicOff
import androidx.compose.material.icons.filled.VolumeOff
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat

/** Starts a call after making sure the microphone permission is there. */
@Composable
fun rememberCallStarter(): (userId: String, name: String, roomId: String?) -> Unit {
    val ctx = LocalContext.current
    var pending by remember { mutableStateOf<Triple<String, String, String?>?>(null) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        val p = pending
        pending = null
        if (ok && p != null) Calls.start(p.first, p.second, p.third)
        else if (!ok) Calls.toast.value = "需要麦克风权限才能语音通话"
    }
    return { uid, name, room ->
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            Calls.start(uid, name, room)
        } else {
            pending = Triple(uid, name, room)
            launcher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }
}

@Composable
fun CallScreen() {
    val ctx = LocalContext.current
    val phase by Calls.phase.collectAsState()
    val name by Calls.peerName.collectAsState()
    val muted by Calls.muted.collectAsState()
    val speaker by Calls.speaker.collectAsState()
    val duration by Calls.duration.collectAsState()
    val media by Calls.mediaConnected.collectAsState()
    val peer by Calls.peerStatus.collectAsState()
    val endMsg by Calls.endMessage.collectAsState()

    val micLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) Calls.answer() else { Calls.toast.value = "没有麦克风权限，无法接听"; Calls.decline() }
    }

    val status = when (phase) {
        CallPhase.Outgoing -> if (peer == "away") "对方暂时离开了 APP，请稍等…" else "正在呼叫…"
        CallPhase.Incoming -> "邀请你语音通话"
        CallPhase.Active -> when {
            !media -> "正在连接…"
            peer == "gone" -> "对方已挂断"
            peer == "away" -> "${fmtDur(duration * 1000L)} · 对方暂时离开了 APP，通话仍在继续"
            peer == "weak" -> "${fmtDur(duration * 1000L)} · 对方网络不稳定"
            else -> fmtDur(duration * 1000L)
        }
        CallPhase.Ended -> endMsg ?: "通话已结束"
        else -> ""
    }

    Box(Modifier.fillMaxSize().background(Color(0xFF111827))) {
        Column(
            Modifier.fillMaxSize().padding(32.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(Modifier.height(72.dp))
            Avatar(name, null, 112.dp)
            Spacer(Modifier.height(20.dp))
            Text(name, color = Color.White, fontSize = 28.sp)
            Spacer(Modifier.height(8.dp))
            Text(status, color = Color(0xFFB6C0D0), fontSize = 16.sp, textAlign = TextAlign.Center)
            Spacer(Modifier.weight(1f))
            when (phase) {
                CallPhase.Incoming -> Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                    RoundBtn(Icons.Filled.CallEnd, "拒绝", Color(0xFFE53935)) { Calls.decline() }
                    RoundBtn(Icons.Filled.Call, "接听", Color(0xFF2EB872)) {
                        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                            Calls.answer()
                        } else micLauncher.launch(Manifest.permission.RECORD_AUDIO)
                    }
                }
                CallPhase.Outgoing, CallPhase.Active -> Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                    RoundBtn(if (muted) Icons.Filled.MicOff else Icons.Filled.Mic, if (muted) "已静音" else "静音",
                        if (muted) Color.White else Color(0x33FFFFFF), tint = if (muted) Color.Black else Color.White) { Calls.toggleMute() }
                    RoundBtn(Icons.Filled.CallEnd, "挂断", Color(0xFFE53935)) { Calls.hangUp() }
                    RoundBtn(if (speaker) Icons.Filled.VolumeUp else Icons.Filled.VolumeOff, "扬声器",
                        if (speaker) Color.White else Color(0x33FFFFFF), tint = if (speaker) Color.Black else Color.White) { Calls.toggleSpeaker() }
                }
                else -> {}
            }
            Spacer(Modifier.height(36.dp))
        }
    }
}

@Composable
private fun RoundBtn(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    bg: Color,
    tint: Color = Color.White,
    onClick: () -> Unit,
) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        IconButton(onClick = onClick, modifier = Modifier.size(68.dp).background(bg, CircleShape)) {
            Icon(icon, label, tint = tint, modifier = Modifier.size(32.dp))
        }
        Text(label, color = Color(0xFFB6C0D0), fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
    }
}
