package com.hkkaifu.parley

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.util.LruCache
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.matrix.rustcomponents.sdk.MediaSource
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest

class PickedFile(val file: File, val name: String, val mime: String, val size: Long)

class PreparedImage(val file: File, val name: String, val mime: String, val width: Int, val height: Int, val size: Long)

object Media {
    private val ctx: Context get() = Matrix.ctx

    private val cache = object : LruCache<String, Bitmap>(
        (Runtime.getRuntime().maxMemory() / 8).toInt().coerceAtMost(48 * 1024 * 1024)
    ) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount
    }
    private val failed = java.util.concurrent.ConcurrentHashMap<String, Long>()

    private fun decode(bytes: ByteArray, maxDim: Int): Bitmap? {
        val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, o)
        var sample = 1
        while (o.outWidth / sample > maxDim * 2 || o.outHeight / sample > maxDim * 2) sample *= 2
        val o2 = BitmapFactory.Options().apply { inSampleSize = sample }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, o2)
    }

    /** Thumbnail (size > 0) or the full picture (size = 0) of a Matrix media source. */
    suspend fun bitmap(source: MediaSource?, size: Int): Bitmap? {
        source ?: return null
        val url = runCatching { source.url() }.getOrNull() ?: return null
        val key = "$url@$size"
        cache.get(key)?.let { return it }
        failed[key]?.let { if (System.currentTimeMillis() - it < 30_000) return null }
        val c = Matrix.client ?: return null
        return withContext(Dispatchers.IO) {
            val bytes: ByteArray? =
                if (size > 0) {
                    runCatching { c.getMediaThumbnail(source, size.toULong(), size.toULong()) }.getOrNull()
                        ?: runCatching { c.getMediaContent(source, null) }.getOrNull()
                } else {
                    runCatching { c.getMediaContent(source, null) }.getOrNull()
                }
            val bmp = bytes?.let { runCatching { decode(it, if (size > 0) size * 2 else 2400) }.getOrNull() }
            if (bmp != null) cache.put(key, bmp) else failed[key] = System.currentTimeMillis()
            bmp
        }
    }

    suspend fun avatar(mxc: String?, size: Int = 96): Bitmap? {
        if (mxc.isNullOrEmpty()) return null
        val src = runCatching { MediaSource.fromUrl(mxc) }.getOrNull() ?: return null
        return bitmap(src, size)
    }

    private fun safeName(n: String): String = n.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifBlank { "file" }

    /** Download a file/voice message into the cache and return it. */
    suspend fun download(source: MediaSource, filename: String): File? {
        val url = runCatching { source.url() }.getOrNull() ?: return null
        val dir = File(ctx.cacheDir, "dl/" + sha1(url).take(16)).apply { mkdirs() }
        val out = File(dir, safeName(filename))
        if (out.exists() && out.length() > 0) return out
        val c = Matrix.client ?: return null
        return withContext(Dispatchers.IO) {
            try {
                val bytes = c.getMediaContent(source, null)
                FileOutputStream(out).use { it.write(bytes) }
                out
            } catch (e: Exception) {
                out.delete()
                null
            }
        }
    }

    private fun sha1(s: String): String =
        MessageDigest.getInstance("SHA-1").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }

    fun mimeOf(name: String, fallback: String = "application/octet-stream"): String {
        val ext = name.substringAfterLast('.', "").lowercase()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: fallback
    }

    fun openFile(context: Context, file: File, mime: String?) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
        val i = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime?.takeIf { it.isNotBlank() } ?: mimeOf(file.name))
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            context.startActivity(i)
        } catch (e: Exception) {
            val send = Intent(Intent.ACTION_SEND).apply {
                type = mime ?: mimeOf(file.name)
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            runCatching { context.startActivity(Intent.createChooser(send, "打开方式").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
        }
    }

    // ------------------------------------------------------------ picking / preparing outgoing files

    fun copyToCache(uri: Uri): PickedFile? {
        val r = ctx.contentResolver
        var name = "file"
        var size = -1L
        runCatching {
            r.query(uri, null, null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val si = c.getColumnIndex(OpenableColumns.SIZE)
                    if (ni >= 0) name = c.getString(ni) ?: name
                    if (si >= 0) size = c.getLong(si)
                }
            }
        }
        val mime = r.getType(uri) ?: mimeOf(name)
        if (!name.contains('.')) {
            MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)?.let { name = "$name.$it" }
        }
        val dir = File(ctx.cacheDir, "out/" + System.nanoTime()).apply { mkdirs() }
        val out = File(dir, safeName(name))
        return try {
            r.openInputStream(uri)?.use { input -> FileOutputStream(out).use { input.copyTo(it) } } ?: return null
            PickedFile(out, out.name, mime, out.length())
        } catch (e: Exception) {
            null
        }
    }

    /** Down-scale a photo (max 1600 px) and store it as JPEG; GIF/WebP/PNG small ones are sent untouched. */
    fun prepareImage(uri: Uri): PreparedImage? {
        val picked = copyToCache(uri) ?: return null
        val mime = picked.mime
        val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(picked.file.path, o)
        if (o.outWidth <= 0) return null
        if (mime == "image/gif" || (mime == "image/png" && picked.size < 600_000)) {
            return PreparedImage(picked.file, picked.name, mime, o.outWidth, o.outHeight, picked.size)
        }
        return try {
            val bmp: Bitmap = if (Build.VERSION.SDK_INT >= 28) {
                val src = android.graphics.ImageDecoder.createSource(picked.file)
                android.graphics.ImageDecoder.decodeBitmap(src) { dec, info, _ ->
                    val m = maxOf(info.size.width, info.size.height)
                    if (m > 1600) {
                        val f = 1600f / m
                        dec.setTargetSize((info.size.width * f).toInt().coerceAtLeast(1), (info.size.height * f).toInt().coerceAtLeast(1))
                    }
                    dec.allocator = android.graphics.ImageDecoder.ALLOCATOR_SOFTWARE
                }
            } else {
                var sample = 1
                while (maxOf(o.outWidth, o.outHeight) / sample > 3200) sample *= 2
                val b = BitmapFactory.decodeFile(picked.file.path, BitmapFactory.Options().apply { inSampleSize = sample })
                    ?: return null
                val m = maxOf(b.width, b.height)
                if (m > 1600) {
                    val f = 1600f / m
                    Bitmap.createScaledBitmap(b, (b.width * f).toInt(), (b.height * f).toInt(), true)
                } else b
            }
            val base = picked.name.substringBeforeLast('.', picked.name)
            val out = File(picked.file.parentFile, "$base.jpg")
            FileOutputStream(out).use { bmp.compress(Bitmap.CompressFormat.JPEG, 85, it) }
            PreparedImage(out, out.name, "image/jpeg", bmp.width, bmp.height, out.length())
        } catch (e: Exception) {
            PreparedImage(picked.file, picked.name, mime, o.outWidth, o.outHeight, picked.size)
        }
    }

    fun cameraTarget(): Pair<File, Uri> {
        val dir = File(ctx.cacheDir, "camera").apply { mkdirs() }
        val f = File(dir, "IMG_${System.currentTimeMillis()}.jpg")
        return Pair(f, FileProvider.getUriForFile(ctx, "${ctx.packageName}.files", f))
    }
}

/** Records an AAC/m4a voice message and samples the loudness for the waveform. */
class VoiceRecorder {
    val recording = MutableStateFlow(false)
    val elapsedMs = MutableStateFlow(0L)
    private var rec: MediaRecorder? = null
    private var file: File? = null
    private var startedAt = 0L
    private val samples = mutableListOf<Float>()
    private var job: Job? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    class Result(val file: File, val durationMs: Long, val waveform: List<Float>)

    @Suppress("DEPRECATION")
    private fun newRecorder(ctx: Context): MediaRecorder =
        if (Build.VERSION.SDK_INT >= 31) MediaRecorder(ctx) else MediaRecorder()

    fun start(ctx: Context): Boolean {
        if (recording.value) return true
        val dir = File(ctx.cacheDir, "voice").apply { mkdirs() }
        val f = File(dir, "voice_${System.currentTimeMillis()}.m4a")
        return try {
            val r = newRecorder(ctx)
            r.setAudioSource(MediaRecorder.AudioSource.MIC)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            r.setAudioChannels(1)
            r.setAudioSamplingRate(32000)
            r.setAudioEncodingBitRate(48000)
            r.setOutputFile(f.path)
            r.prepare()
            r.start()
            rec = r
            file = f
            startedAt = System.currentTimeMillis()
            samples.clear()
            elapsedMs.value = 0
            recording.value = true
            job = scope.launch {
                while (recording.value) {
                    val a = runCatching { rec?.maxAmplitude ?: 0 }.getOrDefault(0)
                    samples.add((a / 32767f).coerceIn(0f, 1f))
                    elapsedMs.value = System.currentTimeMillis() - startedAt
                    if (elapsedMs.value >= 5 * 60_000) { break }
                    delay(100)
                }
            }
            true
        } catch (e: Exception) {
            runCatching { rec?.release() }
            rec = null
            false
        }
    }

    fun stop(): Result? {
        if (!recording.value) return null
        recording.value = false
        job?.cancel()
        val dur = System.currentTimeMillis() - startedAt
        val ok = runCatching { rec?.stop() }.isSuccess
        runCatching { rec?.release() }
        rec = null
        val f = file ?: return null
        if (!ok || dur < 800 || !f.exists() || f.length() == 0L) { f.delete(); return null }
        return Result(f, dur, shrink(samples, 100))
    }

    fun cancel() {
        if (!recording.value) return
        recording.value = false
        job?.cancel()
        runCatching { rec?.stop() }
        runCatching { rec?.release() }
        rec = null
        file?.delete()
    }

    private fun shrink(src: List<Float>, n: Int): List<Float> {
        if (src.isEmpty()) return List(n) { 0.1f }
        if (src.size <= n) return src.toList()
        val out = ArrayList<Float>(n)
        for (i in 0 until n) {
            val a = i * src.size / n
            val b = ((i + 1) * src.size / n).coerceAtLeast(a + 1)
            var m = 0f
            for (j in a until minOf(b, src.size)) if (src[j] > m) m = src[j]
            out.add(m)
        }
        return out
    }
}

/** One voice message plays at a time. */
object VoicePlayer {
    val playingId = MutableStateFlow<String?>(null)
    val loadingId = MutableStateFlow<String?>(null)
    val progress = MutableStateFlow(0f)
    private var mp: MediaPlayer? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var tick: Job? = null

    fun toggle(id: String, source: MediaSource, filename: String) {
        if (playingId.value == id) { stop(); return }
        stop()
        loadingId.value = id
        scope.launch {
            val f = Media.download(source, filename)
            if (loadingId.value != id) return@launch
            loadingId.value = null
            if (f == null) return@launch
            try {
                val p = MediaPlayer()
                p.setDataSource(f.path)
                p.setOnCompletionListener { stop() }
                p.setOnErrorListener { _, _, _ -> stop(); true }
                p.prepare()
                p.start()
                mp = p
                playingId.value = id
                progress.value = 0f
                tick = scope.launch {
                    while (playingId.value == id) {
                        val pl = mp ?: break
                        val d = pl.duration.coerceAtLeast(1)
                        progress.value = (pl.currentPosition.toFloat() / d).coerceIn(0f, 1f)
                        delay(100)
                    }
                }
            } catch (e: Exception) {
                stop()
            }
        }
    }

    fun stop() {
        tick?.cancel()
        runCatching { mp?.stop() }
        runCatching { mp?.release() }
        mp = null
        playingId.value = null
        loadingId.value = null
        progress.value = 0f
    }
}
