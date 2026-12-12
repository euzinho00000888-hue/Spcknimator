package com.spcknimator.spcknimator

import android.app.Activity
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val pickCode = 41
    private val saveCode = 42
    private var pending: MethodChannel.Result? = null
    private var saveSource: String? = null

    private val main = Handler(Looper.getMainLooper())
    private lateinit var worker: Handler
    private var video: Mp4Writer? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val thread = HandlerThread("spck-worker").apply { start() }
        worker = Handler(thread.looper)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "spcknimator")
            .setMethodCallHandler { call, result -> handle(call, result) }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "filesDir" -> result.success(filesDir.absolutePath)
            "pickFiles" -> {
                if (pending != null) return result.error("busy", "Seletor já aberto", null)
                pending = result
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(call.argument<String>("mime") ?: "*/*")
                    .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, call.argument<Boolean>("multiple") == true)
                startActivityForResult(intent, pickCode)
            }
            "saveFile" -> {
                if (pending != null) return result.error("busy", "Seletor já aberto", null)
                pending = result
                saveSource = call.argument<String>("path")
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(call.argument<String>("mime"))
                    .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                startActivityForResult(intent, saveCode)
            }
            "videoStart" -> background(result) {
                video?.release()
                video = Mp4Writer(
                    call.argument<String>("path")!!,
                    call.argument<Int>("w")!!,
                    call.argument<Int>("h")!!,
                    call.argument<Int>("fps")!!
                )
            }
            "videoFrame" -> background(result) { video!!.addFrame(call.argument<ByteArray>("rgba")!!) }
            "videoFinish" -> background(result) {
                video!!.finish()
                video = null
            }
            "videoCancel" -> background(result) {
                video?.release()
                video = null
            }
            else -> result.notImplemented()
        }
    }

    private fun background(result: MethodChannel.Result, block: () -> Unit) {
        worker.post {
            try {
                block()
                main.post { result.success(null) }
            } catch (e: Exception) {
                main.post { result.error("native", e.toString(), null) }
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != pickCode && requestCode != saveCode) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = pending ?: return
        pending = null
        val ok = resultCode == Activity.RESULT_OK && data != null
        if (requestCode == pickCode) {
            if (!ok) return result.success(emptyList<Any>())
            val uris = mutableListOf<Uri>()
            val clip = data!!.clipData
            if (clip != null) {
                for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
            } else {
                data.data?.let { uris.add(it) }
            }
            worker.post {
                try {
                    val dir = File(cacheDir, "picked")
                    dir.deleteRecursively()
                    dir.mkdirs()
                    val out = uris.mapIndexed { i, uri ->
                        val file = File(dir, "f$i")
                        contentResolver.openInputStream(uri)!!.use { input ->
                            file.outputStream().use { input.copyTo(it) }
                        }
                        mapOf("path" to file.absolutePath, "name" to displayName(uri))
                    }
                    main.post { result.success(out) }
                } catch (e: Exception) {
                    main.post { result.error("pick", e.toString(), null) }
                }
            }
        } else {
            val source = saveSource
            if (!ok || source == null) return result.success(false)
            val uri = data!!.data!!
            worker.post {
                try {
                    contentResolver.openOutputStream(uri)!!.use { output ->
                        File(source).inputStream().use { it.copyTo(output) }
                    }
                    main.post { result.success(true) }
                } catch (e: Exception) {
                    main.post { result.error("save", e.toString(), null) }
                }
            }
        }
    }

    private fun displayName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) return it.getString(0) ?: "arquivo"
        }
        return uri.lastPathSegment ?: "arquivo"
    }
}

/** Codifica frames RGBA em H.264 dentro de um MP4. */
class Mp4Writer(path: String, private val width: Int, private val height: Int, private val fps: Int) {
    private val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
    private val muxer = MediaMuxer(path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    private val info = MediaCodec.BufferInfo()
    private var track = -1
    private var started = false
    private var released = false
    private var index = 0L

    init {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
        format.setInteger(
            MediaFormat.KEY_COLOR_FORMAT,
            MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible
        )
        val bitrate = (width.toLong() * height * fps / 5).coerceIn(1_000_000L, 20_000_000L)
        format.setInteger(MediaFormat.KEY_BIT_RATE, bitrate.toInt())
        format.setInteger(MediaFormat.KEY_FRAME_RATE, fps)
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
    }

    private fun time() = index * 1_000_000L / fps

    private fun inputBuffer(): Int {
        repeat(500) {
            val i = codec.dequeueInputBuffer(10_000)
            if (i >= 0) return i
            drain(false)
        }
        throw IllegalStateException("O codificador de vídeo parou de responder")
    }

    fun addFrame(rgba: ByteArray) {
        val i = inputBuffer()
        val image = codec.getInputImage(i) ?: throw IllegalStateException("Codificador sem suporte")
        val y = image.planes[0]
        val u = image.planes[1]
        val v = image.planes[2]
        val yb = y.buffer
        val ub = u.buffer
        val vb = v.buffer
        for (row in 0 until height) {
            for (col in 0 until width) {
                val p = (row * width + col) * 4
                val r = rgba[p].toInt() and 255
                val g = rgba[p + 1].toInt() and 255
                val b = rgba[p + 2].toInt() and 255
                val luma = ((66 * r + 129 * g + 25 * b + 128) shr 8) + 16
                yb.put(row * y.rowStride + col * y.pixelStride, luma.coerceIn(0, 255).toByte())
                if (row % 2 == 0 && col % 2 == 0) {
                    val cu = ((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128
                    val cv = ((112 * r - 94 * g - 18 * b + 128) shr 8) + 128
                    ub.put(row / 2 * u.rowStride + col / 2 * u.pixelStride, cu.coerceIn(0, 255).toByte())
                    vb.put(row / 2 * v.rowStride + col / 2 * v.pixelStride, cv.coerceIn(0, 255).toByte())
                }
            }
        }
        codec.queueInputBuffer(i, 0, width * height * 3 / 2, time(), 0)
        index++
        drain(false)
    }

    private fun drain(end: Boolean) {
        var idle = 0
        while (true) {
            val i = codec.dequeueOutputBuffer(info, 10_000)
            if (i == MediaCodec.INFO_TRY_AGAIN_LATER) {
                if (!end) return
                if (++idle > 500) throw IllegalStateException("O vídeo não terminou de codificar")
            } else if (i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                track = muxer.addTrack(codec.outputFormat)
                muxer.start()
                started = true
            } else if (i >= 0) {
                idle = 0
                val config = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                if (!config && info.size > 0 && started) {
                    muxer.writeSampleData(track, codec.getOutputBuffer(i)!!, info)
                }
                codec.releaseOutputBuffer(i, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
            }
        }
    }

    fun finish() {
        val i = inputBuffer()
        codec.queueInputBuffer(i, 0, 0, time(), MediaCodec.BUFFER_FLAG_END_OF_STREAM)
        drain(true)
        muxer.stop()
        started = false
        release()
    }

    fun release() {
        if (released) return
        released = true
        try { codec.stop() } catch (_: Exception) {}
        codec.release()
        try { muxer.release() } catch (_: Exception) {}
    }
}
