package com.hkkaifu.parley

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.matrix.rustcomponents.sdk.MediaSource
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

val Brand = Color(0xFF2F6BFF)

fun fmtTime(ts: Long): String {
    if (ts <= 0) return ""
    val now = System.currentTimeMillis()
    val pattern = if (now - ts < 20 * 3600 * 1000L) "HH:mm" else "MM-dd HH:mm"
    return SimpleDateFormat(pattern, Locale.getDefault()).format(Date(ts))
}

fun fmtDur(ms: Long): String {
    val s = (ms / 1000).coerceAtLeast(0)
    return "%d:%02d".format(s / 60, s % 60)
}

fun fmtSize(b: Long): String = when {
    b <= 0 -> ""
    b < 1024 -> "$b B"
    b < 1024 * 1024 -> "%.1f KB".format(b / 1024.0)
    else -> "%.1f MB".format(b / 1024.0 / 1024.0)
}

private val avatarColors = listOf(
    Color(0xFF2F6BFF), Color(0xFF16A085), Color(0xFFE67E22), Color(0xFF8E44AD),
    Color(0xFFD35400), Color(0xFF2C3E50), Color(0xFFC0392B), Color(0xFF27AE60),
)

@Composable
fun rememberBitmap(source: MediaSource?, size: Int): Bitmap? {
    val key = remember(source) { source?.let { runCatching { it.url() }.getOrNull() } }
    var bmp by remember(key, size) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(key, size) {
        if (source != null) bmp = Media.bitmap(source, size)
    }
    return bmp
}

@Composable
fun Avatar(name: String, mxc: String?, size: Dp = 46.dp) {
    var bmp by remember(mxc) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(mxc) {
        bmp = if (mxc.isNullOrEmpty()) null else Media.avatar(mxc, 160)
    }
    val b = bmp
    if (b != null) {
        Image(
            b.asImageBitmap(), null,
            Modifier.size(size).clip(CircleShape), contentScale = ContentScale.Crop,
        )
    } else {
        val c = avatarColors[(name.hashCode() and 0x7fffffff) % avatarColors.size]
        Box(Modifier.size(size).background(c, CircleShape), contentAlignment = Alignment.Center) {
            Text(name.trim().take(1).uppercase().ifEmpty { "?" }, color = Color.White, fontSize = (size.value * 0.42f).sp)
        }
    }
}
