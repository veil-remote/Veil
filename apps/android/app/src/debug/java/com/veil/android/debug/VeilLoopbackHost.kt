package com.veil.android.debug

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.util.Log
import com.veil.protocol.AudioCodec
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioPacket
import com.veil.protocol.AudioProfile
import com.veil.protocol.AudioStreamConfig
import com.veil.protocol.AudioWireCodec
import com.veil.protocol.Blob
import com.veil.protocol.ControlRequest
import com.veil.protocol.ControlResponse
import com.veil.protocol.Controller
import com.veil.protocol.CursorShape
import com.veil.protocol.DesktopMode
import com.veil.protocol.DisplaySize
import com.veil.protocol.DockApp
import com.veil.protocol.HostFeature
import com.veil.protocol.HostInfo
import com.veil.protocol.HostPlatform
import com.veil.protocol.LauncherApp
import com.veil.protocol.LauncherContents
import com.veil.protocol.LauncherWindow
import com.veil.protocol.MacUser
import com.veil.protocol.MenuBar
import com.veil.protocol.MenuItem
import com.veil.protocol.VeilExtensions
import com.veil.protocol.VideoCodec
import com.veil.protocol.VideoPacket
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import uniffi.pinnace_ffi.Channel as FfiChannel
import uniffi.pinnace_ffi.Connection
import uniffi.pinnace_ffi.Frame
import uniffi.pinnace_ffi.Identity
import uniffi.pinnace_ffi.Listener
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sin

/**
 * Debug-only in-emulator Pinnace/Veil loopback host bound to a REAL `uniffi.pinnace_ffi.Listener`.
 * Exercises real QUIC + X25519MLKEM768 TLS 1.3 + mTLS, real canonical CBOR, real `"veil-ext/1"`,
 * real `MediaCodec("video/hevc")` bitstream encoding -> HVCC -> `HevcVideoDecoder`, real 24B `"PA"`
 * 48kHz stereo PCM16 frames -> `VeilAudioPlayer` -> `AudioTrack`, and real PNG/JPEG `Blob` frames.
 * Excluded completely from `release` APKs.
 */
class VeilLoopbackHost(
    private val startLocked: Boolean = false,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val identity = Identity.generate()
    val hostKey: String = identity.key().trim().lowercase()

    private var listener: Listener? = null
    private var acceptJob: Job? = null
    private var videoJob: Job? = null
    private var audioJob: Job? = null
    private var currentConn: Connection? = null

    @Volatile private var activeDesktopMode = DesktopMode.FULL_DESKTOP
    @Volatile private var audioStreaming = false
    @Volatile private var audioConfig = AudioStreamConfig(
        profile = AudioProfile.PCM_LOSSLESS,
        codec = AudioWireCodec.PCM_INT16_LE,
        sampleRate = 48_000,
        channels = 2,
        frameDurationMs = 5,
        bitrate = 1_536_000,
        primingFrames = 0,
        generation = 1u,
        deliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
        muteHostAudio = true,
    )
    @Volatile private var activeWindows = defaultWindows().toMutableList()
    @Volatile private var activeDock = defaultDock().toMutableList()

    suspend fun start(): Int {
        val bound = Listener.bind(identity, 0u)
        listener = bound
        val port = bound.port().toInt()
        acceptJob = scope.launch {
            while (isActive) {
                val conn = runCatching { bound.accept() }.getOrNull() ?: break
                Log.i(TAG, "accepted loopback carrier=${conn.carrier()} pq=${conn.isPostQuantum()}")
                handleClient(conn)
            }
        }
        return port
    }

    fun stop() {
        videoJob?.cancel()
        audioJob?.cancel()
        acceptJob?.cancel()
        runCatching { currentConn?.close() }
        runCatching { listener?.close() }
        scope.cancel()
    }

    private fun handleClient(conn: Connection) {
        currentConn = conn
        scope.launch {
            try {
                // Greet immediately with baseline v0.1.4 Hello (extended flags arrive via veil-ext/1!)
                val lockedUser = if (startLocked) MacUser("Studio User", null, "Studio Mac") else null
                sendControl(
                    conn,
                    ControlResponse.Hello(
                        HostInfo(
                            computerName = "Studio Mac",
                            platform = HostPlatform.MACOS,
                            features = HostFeature.baselineV1,
                            controller = null,
                            locked = lockedUser,
                        ),
                    ),
                )
                while (isActive) {
                    val frame = conn.recv()
                    when (frame.channel) {
                        FfiChannel.BOTTLE -> {
                            val text = frame.payload.toString(Charsets.UTF_8)
                            if (text == "veil-ext/1") {
                                val ext = listOf(
                                    HostFeature.DYNAMIC_STREAM_CONTROL,
                                    HostFeature.CLIPBOARD,
                                    HostFeature.WINDOW_SETTLED,
                                    HostFeature.CURSOR_SHAPE,
                                    HostFeature.FULL_DESKTOP,
                                    HostFeature.HIGH_FIDELITY_AUDIO,
                                )
                                val bottle = VeilExtensions.encodeExtensionBottle(ext)
                                conn.send(Frame(FfiChannel.BOTTLE, bottle.toByteArray(Charsets.UTF_8), 0u))
                            }
                        }
                        FfiChannel.CONTROL -> {
                            val req = runCatching { ControlRequest.decode(frame.payload) }.getOrNull() ?: continue
                            handleControl(conn, req)
                        }
                        else -> Unit
                    }
                }
            } catch (t: Throwable) {
                Log.i(TAG, "loopback client closed: ${t.message}")
            } finally {
                videoJob?.cancel()
                audioJob?.cancel()
                runCatching { conn.close() }
            }
        }
    }

    private suspend fun handleControl(conn: Connection, req: ControlRequest) {
        when (req) {
            is ControlRequest.BeginSession -> {
                val display = req.options.display
                sendControl(conn, ControlResponse.SessionReady(display, VideoCodec.HEVC, AudioCodec.OPUS))
                conn.enterSession()
                sendControl(conn, ControlResponse.ControllerChanged(Controller.You, showsWindow = true))
                sendControl(
                    conn,
                    ControlResponse.HostFeatures(
                        listOf(
                            HostFeature.DYNAMIC_STREAM_CONTROL,
                            HostFeature.WINDOW_SETTLED,
                            HostFeature.CLIPBOARD,
                            HostFeature.CURSOR_SHAPE,
                            HostFeature.FULL_DESKTOP,
                            HostFeature.HIGH_FIDELITY_AUDIO,
                        ),
                    ),
                )
                sendControl(conn, ControlResponse.DesktopModeChanged(activeDesktopMode, DisplaySize(1280, 720)))
                sendControl(
                    conn,
                    ControlResponse.MenuBarState(
                        MenuBar(pid = 101, appName = "Finder", titles = listOf("Apple", "Finder", "File", "Edit", "View", "Go", "Window")),
                    ),
                )
                sendControl(conn, ControlResponse.CursorShapeChanged(CursorShape.ARROW))
                pushLauncherAndAssets(conn)
                startVideoStream(conn)
            }
            is ControlRequest.SetAudioConfig -> {
                val nextMode = req.deliveryMode ?: audioConfig.deliveryMode ?: AudioDeliveryMode.QUALITY_PRIORITY
                val nextMute = req.muteHostAudio ?: audioConfig.muteHostAudio ?: true
                val modeChanged = nextMode != audioConfig.deliveryMode
                val nextGen = if (modeChanged) ((audioConfig.generation.toInt() + 1) and 0xFF).toUByte() else audioConfig.generation
                audioConfig = audioConfig.copy(
                    profile = AudioProfile.PCM_LOSSLESS,
                    codec = AudioWireCodec.PCM_INT16_LE,
                    frameDurationMs = 5, // 240 frames = 960B + 24B header <= 1150B QUIC datagram
                    generation = nextGen,
                    deliveryMode = nextMode,
                    muteHostAudio = nextMute,
                )
                sendControl(conn, ControlResponse.AudioConfigApplied(audioConfig))
            }
            is ControlRequest.SetAudio -> {
                Log.i(TAG, "received SetAudio on=${req.on}")
                audioStreaming = req.on
                if (req.on) startAudioStream(conn) else audioJob?.cancel()
            }
            is ControlRequest.FetchLauncher -> {
                pushLauncherAndAssets(conn)
            }
            is ControlRequest.SetDesktopMode -> {
                activeDesktopMode = req.mode
                sendControl(conn, ControlResponse.DesktopModeChanged(req.mode, DisplaySize(1280, 720)))
            }
            is ControlRequest.ShowWindow -> {
                sendControl(conn, ControlResponse.Launched)
                sendControl(conn, ControlResponse.WindowSettled(req.id, 1280u, 720u))
            }
            is ControlRequest.OpenApp -> {
                sendControl(conn, ControlResponse.Launched)
                sendControl(conn, ControlResponse.WindowSettled(1001u, 1280u, 720u))
            }
            is ControlRequest.CloseWindow -> {
                activeWindows = activeWindows.filterNot { it.id == req.id }.toMutableList()
                sendControl(conn, ControlResponse.WindowClosed)
                pushLauncherOnly(conn)
            }
            is ControlRequest.FetchDockMenu -> {
                val name = activeDock.firstOrNull { it.path == req.path }?.name ?: "App"
                sendControl(
                    conn,
                    ControlResponse.DockMenu(
                        req.path,
                        listOf(
                            MenuItem("新建窗口", isEnabled = true),
                            MenuItem("选项", isEnabled = true),
                            MenuItem("", isEnabled = false),
                            MenuItem("退出 $name", isEnabled = true),
                        ),
                    ),
                )
            }
            is ControlRequest.PressDockMenuItem -> {
                if (req.item.firstOrNull() == 3) {
                    activeWindows = activeWindows.filterNot { it.appPath == req.path }.toMutableList()
                    activeDock = activeDock.map { if (it.path == req.path) it.copy(isRunning = false) else it }.toMutableList()
                }
                pushLauncherOnly(conn)
            }
            is ControlRequest.FetchMenu -> {
                sendControl(
                    conn,
                    ControlResponse.Menu(
                        req.pid,
                        req.index,
                        listOf(
                            MenuItem("新建 Finder 窗口", true, shortcut = "⌘N"),
                            MenuItem("打开…", true, shortcut = "⌘O"),
                            MenuItem("", false),
                            MenuItem("关闭窗口", true, shortcut = "⌘W"),
                        ),
                    ),
                )
            }
            is ControlRequest.Unlock -> {
                sendControl(conn, ControlResponse.ScreenUnlocked)
            }
            else -> Unit
        }
    }

    private suspend fun sendControl(conn: Connection, response: ControlResponse) {
        conn.send(Frame(FfiChannel.CONTROL, response.encode(), 0u))
    }

    private suspend fun pushLauncherOnly(conn: Connection) {
        sendControl(
            conn,
            ControlResponse.Launcher(
                LauncherContents(
                    windows = activeWindows.toList(),
                    dock = activeDock.toList(),
                    apps = defaultApps(),
                ),
            ),
        )
    }

    private suspend fun pushLauncherAndAssets(conn: Connection) {
        pushLauncherOnly(conn)
        // Generate real colorful PNG icons and rich JPEG window thumbnails passing blank-frame filter
        val iconColors = listOf(
            Color.rgb(52, 138, 246),
            Color.rgb(42, 178, 246),
            Color.rgb(36, 122, 232),
            Color.rgb(42, 46, 54),
            Color.rgb(250, 200, 48),
            Color.rgb(244, 72, 92),
            Color.rgb(236, 84, 72),
            Color.rgb(122, 128, 140),
        )
        defaultApps().forEachIndexed { idx, app ->
            val png = renderIconPng(app.name.take(1), iconColors[idx % iconColors.size])
            conn.send(Frame(FfiChannel.BLOB, Blob.AppIcon(app.path, png).encode(), 0u))
        }
        activeWindows.forEachIndexed { idx, win ->
            val jpeg = renderWindowThumbnailJpeg(win.appName, win.title, iconColors[idx % iconColors.size])
            conn.send(Frame(FfiChannel.BLOB, Blob.WindowThumbnail(win.id, jpeg).encode(), 0u))
        }
    }

    private fun startAudioStream(conn: Connection) {
        Log.i(TAG, "starting audio stream frameMs=${audioConfig.frameDurationMs} gen=${audioConfig.generation}")
        audioJob?.cancel()
        audioJob = scope.launch {
            var seq = 0u
            val sampleRate = 48_000
            val frames20ms = 960
            val pcm = ByteArray(frames20ms * 2 * 2) // 3840B stereo PCM16 LE
            // Very soft warm ambient sine (~-42dB) so AudioTrack plays real PCM cleanly without harsh noise
            var phase = 0.0
            var nextSendNs = System.nanoTime()
            while (isActive && audioStreaming) {
                val cfg = audioConfig
                val frames = if (cfg.frameDurationMs == 5) 240 else 960
                val byteLen = frames * 4
                val buf = ByteBuffer.wrap(pcm, 0, byteLen).order(ByteOrder.LITTLE_ENDIAN)
                for (i in 0 until frames) {
                    val sample = (sin(phase) * 180.0).toInt().toShort()
                    phase += 2.0 * Math.PI * 440.0 / sampleRate
                    buf.putShort(sample)
                    buf.putShort(sample)
                }
                val pkt = AudioPacket(
                    flags = 0,
                    codec = AudioWireCodec.PCM_INT16_LE,
                    generation = cfg.generation,
                    channels = 2u,
                    sampleFrames = frames.toUShort(),
                    sequence = seq++,
                    sentAtUs = (System.nanoTime() / 1_000L).toULong(),
                    captureDelayUs = 1_200u,
                    payload = pcm.copyOfRange(0, byteLen),
                )
                runCatching {
                    conn.send(Frame(FfiChannel.AUDIO, pkt.encode(), 0u))
                }.onFailure {
                    Log.w(TAG, "audio send failed: ${it.message}")
                    return@launch
                }
                nextSendNs += cfg.frameDurationMs.toLong() * 1_000_000L
                val nowNs = System.nanoTime()
                if (nowNs - nextSendNs > 100_000_000L) {
                    nextSendNs = nowNs
                }
                val sleepNs = nextSendNs - nowNs
                if (sleepNs > 1_000_000L) {
                    delay(sleepNs / 1_000_000L)
                }
            }
        }
    }

    private fun startVideoStream(conn: Connection) {
        videoJob?.cancel()
        videoJob = scope.launch {
            val width = 1280
            val height = 720
            val encoder = runCatching {
                MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_HEVC)
            }.getOrNull() ?: run {
                Log.w(TAG, "no HEVC encoder on emulator")
                return@launch
            }
            val fmt = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_HEVC, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
                setInteger(MediaFormat.KEY_BIT_RATE, 3_500_000)
                setInteger(MediaFormat.KEY_FRAME_RATE, 30)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            }
            val configured = runCatching {
                encoder.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                encoder.start()
            }.isSuccess
            if (!configured) {
                Log.w(TAG, "failed to configure HEVC encoder ${encoder.name}")
                runCatching { encoder.release() }
                return@launch
            }
            Log.i(TAG, "started loopback HEVC encoder=${encoder.name} ${width}x${height}")

            val desktopBitmap = renderDesktopBitmap(width, height)
            val argb = IntArray(width * height)
            desktopBitmap.getPixels(argb, 0, width, 0, 0, width, height)
            val (yPlane, uPlane, vPlane) = argbToI420(argb, width, height)

            var csdHvcc = ByteArray(0)
            var frameIndex = 0L
            var seq = 0u
            val info = MediaCodec.BufferInfo()
            try {
                while (isActive) {
                    val inIdx = encoder.dequeueInputBuffer(10_000L)
                    if (inIdx >= 0) {
                        val image = runCatching { encoder.getInputImage(inIdx) }.getOrNull()
                        if (image != null) {
                            fillYuvImage(image, yPlane, uPlane, vPlane, width, height)
                            val size = width * height * 3 / 2
                            encoder.queueInputBuffer(inIdx, 0, size, frameIndex * 33_333L, 0)
                            image.close()
                        } else {
                            val buf = encoder.getInputBuffer(inIdx)
                            if (buf != null) {
                                buf.clear()
                                buf.put(yPlane)
                                buf.put(uPlane)
                                buf.put(vPlane)
                                encoder.queueInputBuffer(inIdx, 0, yPlane.size + uPlane.size + vPlane.size, frameIndex * 33_333L, 0)
                            }
                        }
                        frameIndex++
                    }

                    var outIdx = encoder.dequeueOutputBuffer(info, 5_000L)
                    while (outIdx >= 0) {
                        val outBuf = encoder.getOutputBuffer(outIdx)
                        if (outBuf != null && info.size > 0) {
                            val raw = ByteArray(info.size)
                            outBuf.position(info.offset)
                            outBuf.limit(info.offset + info.size)
                            outBuf.get(raw)
                            if ((info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) {
                                csdHvcc = annexBToHvcc(raw)
                            } else {
                                val isKey = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                                val nalHvcc = annexBToHvcc(raw)
                                val combined = if (isKey && csdHvcc.isNotEmpty()) csdHvcc + nalHvcc else nalHvcc
                                val pkt = VideoPacket(
                                    keyframe = isKey,
                                    sequence = seq++,
                                    sentAt = (System.nanoTime() / 1_000L).toULong(),
                                    nalUnits = combined,
                                )
                                runCatching {
                                    conn.send(Frame(FfiChannel.VIDEO, pkt.encode(), 0u))
                                }.onFailure { return@launch }
                            }
                        }
                        encoder.releaseOutputBuffer(outIdx, false)
                        outIdx = encoder.dequeueOutputBuffer(info, 0L)
                    }
                    delay(33L)
                }
            } finally {
                runCatching { encoder.stop() }
                runCatching { encoder.release() }
                desktopBitmap.recycle()
            }
        }
    }

    private fun annexBToHvcc(annexB: ByteArray): ByteArray {
        val out = ByteArrayOutputStream(annexB.size + 16)
        var i = 0
        val n = annexB.size
        while (i < n) {
            val scLen = when {
                i + 3 < n && annexB[i] == 0.toByte() && annexB[i + 1] == 0.toByte() && annexB[i + 2] == 1.toByte() -> 3
                i + 4 < n && annexB[i] == 0.toByte() && annexB[i + 1] == 0.toByte() && annexB[i + 2] == 0.toByte() && annexB[i + 3] == 1.toByte() -> 4
                else -> 0
            }
            if (scLen == 0) {
                i++
                continue
            }
            val start = i + scLen
            var end = start
            while (end < n) {
                val next3 = end + 2 < n && annexB[end] == 0.toByte() && annexB[end + 1] == 0.toByte() && annexB[end + 2] == 1.toByte()
                val next4 = end + 3 < n && annexB[end] == 0.toByte() && annexB[end + 1] == 0.toByte() && annexB[end + 2] == 0.toByte() && annexB[end + 3] == 1.toByte()
                if (next3 || next4) break
                end++
            }
            val nalLen = end - start
            if (nalLen > 0) {
                out.write((nalLen ushr 24) and 0xFF)
                out.write((nalLen ushr 16) and 0xFF)
                out.write((nalLen ushr 8) and 0xFF)
                out.write(nalLen and 0xFF)
                out.write(annexB, start, nalLen)
            }
            i = end
        }
        return out.toByteArray()
    }

    private fun argbToI420(argb: IntArray, w: Int, h: Int): Triple<ByteArray, ByteArray, ByteArray> {
        val y = ByteArray(w * h)
        val u = ByteArray(w * h / 4)
        val v = ByteArray(w * h / 4)
        var uvIdx = 0
        for (row in 0 until h) {
            for (col in 0 until w) {
                val p = argb[row * w + col]
                val r = (p ushr 16) and 0xFF
                val g = (p ushr 8) and 0xFF
                val b = p and 0xFF
                val yv = ((66 * r + 129 * g + 25 * b + 128) shr 8) + 16
                y[row * w + col] = yv.coerceIn(0, 255).toByte()
                if ((row and 1) == 0 && (col and 1) == 0) {
                    val uv = ((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128
                    val vv = ((112 * r - 94 * g - 18 * b + 128) shr 8) + 128
                    u[uvIdx] = uv.coerceIn(0, 255).toByte()
                    v[uvIdx] = vv.coerceIn(0, 255).toByte()
                    uvIdx++
                }
            }
        }
        return Triple(y, u, v)
    }

    private fun fillYuvImage(image: android.media.Image, y: ByteArray, u: ByteArray, v: ByteArray, w: Int, h: Int) {
        val planes = image.planes
        copyPlane(planes[0].buffer, planes[0].rowStride, planes[0].pixelStride, y, w, h)
        copyPlane(planes[1].buffer, planes[1].rowStride, planes[1].pixelStride, u, w / 2, h / 2)
        copyPlane(planes[2].buffer, planes[2].rowStride, planes[2].pixelStride, v, w / 2, h / 2)
    }

    private fun copyPlane(dst: ByteBuffer, rowStride: Int, pixelStride: Int, src: ByteArray, w: Int, h: Int) {
        dst.clear()
        if (pixelStride == 1 && rowStride == w) {
            dst.put(src, 0, w * h)
            return
        }
        var srcOffset = 0
        for (row in 0 until h) {
            val rowStart = row * rowStride
            for (col in 0 until w) {
                val idx = rowStart + col * pixelStride
                if (idx < dst.limit()) {
                    dst.put(idx, src[srcOffset])
                }
                srcOffset++
            }
        }
    }

    private fun renderDesktopBitmap(w: Int, h: Int): Bitmap {
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        // Rich Sonoma-inspired twilight wallpaper gradient for crisp Haze glass blur contrast
        val bg = Paint().apply {
            shader = LinearGradient(
                0f, 0f, w.toFloat(), h.toFloat(),
                intArrayOf(
                    Color.rgb(24, 52, 108),
                    Color.rgb(74, 48, 128),
                    Color.rgb(186, 86, 108),
                    Color.rgb(232, 152, 86),
                ),
                null,
                Shader.TileMode.CLAMP,
            )
        }
        c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), bg)

        // Subtle wallpaper wave blobs for real optical blur texture
        val blobPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        blobPaint.color = Color.argb(95, 72, 188, 255)
        c.drawCircle(w * 0.28f, h * 0.34f, 220f, blobPaint)
        blobPaint.color = Color.argb(85, 255, 198, 92)
        c.drawCircle(w * 0.74f, h * 0.62f, 240f, blobPaint)

        // macOS menu bar
        c.drawRect(0f, 0f, w.toFloat(), 28f, Paint().apply { color = Color.argb(140, 18, 20, 28) })
        val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = 14f
        }
        c.drawText("Finder   File   Edit   View   Go   Window   Help", 28f, 19f, textPaint)

        // Clean macOS-style floating window (Xcode / code editor layout — zero personal data)
        val winRect = RectF(180f, 92f, 1060f, 590f)
        c.drawRoundRect(winRect, 14f, 14f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(30, 32, 40) })
        c.drawRoundRect(
            RectF(180f, 92f, 1060f, 134f), 14f, 14f,
            Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(44, 48, 58) },
        )
        // Traffic lights
        c.drawCircle(206f, 113f, 6f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(255, 95, 86) })
        c.drawCircle(226f, 113f, 6f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(255, 189, 46) })
        c.drawCircle(246f, 113f, 6f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(39, 201, 63) })
        textPaint.textSize = 15f
        textPaint.color = Color.rgb(218, 222, 232)
        c.drawText("VeilDemo.swift — Studio Mac", 276f, 118f, textPaint)

        // Sidebar
        c.drawRect(180f, 134f, 360f, 590f, Paint().apply { color = Color.rgb(36, 39, 48) })
        val sidePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 14f; color = Color.rgb(176, 184, 200) }
        listOf("Sources", "  VeilApp.swift", "  SessionView.swift", "  AudioEngine.swift", "  VideoDecoder.swift", "Tests", "  ProtocolTests.swift").forEachIndexed { i, line ->
            c.drawText(line, 198f, 172f + i * 32f, sidePaint)
        }

        // Syntax-highlighted code lines
        val codePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 15f }
        val lines = listOf(
            Color.rgb(255, 121, 198) to "import SwiftUI",
            Color.rgb(139, 233, 253) to "struct VeilSessionCanvas: View {",
            Color.rgb(241, 250, 140) to "    let codec = VideoCodec.hevc",
            Color.rgb(80, 250, 123) to "    let audio = AudioProfile.pcmLossless",
            Color.rgb(248, 248, 242) to "    var body: some View {",
            Color.rgb(189, 147, 249) to "        RemoteMetalSurface(lowLatency: true)",
            Color.rgb(248, 248, 242) to "            .ignoresSafeArea()",
            Color.rgb(248, 248, 242) to "    }",
            Color.rgb(139, 233, 253) to "}",
        )
        lines.forEachIndexed { i, (col, text) ->
            codePaint.color = col
            c.drawText(text, 392f, 182f + i * 34f, codePaint)
        }

        // Bottom macOS Dock strip
        val dockRect = RectF(420f, 646f, 860f, 704f)
        c.drawRoundRect(dockRect, 18f, 18f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(120, 24, 26, 36) })
        val dockCols = listOf(
            Color.rgb(52, 138, 246),
            Color.rgb(42, 178, 246),
            Color.rgb(36, 122, 232),
            Color.rgb(42, 46, 54),
            Color.rgb(250, 200, 48),
            Color.rgb(244, 72, 92),
        )
        dockCols.forEachIndexed { i, col ->
            c.drawRoundRect(
                RectF(442f + i * 68f, 654f, 486f + i * 68f, 696f), 11f, 11f,
                Paint(Paint.ANTI_ALIAS_FLAG).apply { color = col },
            )
        }
        return bmp
    }

    private fun renderIconPng(letter: String, color: Int): ByteArray {
        val bmp = Bitmap.createBitmap(128, 128, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawRoundRect(RectF(8f, 8f, 120f, 120f), 28f, 28f, Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color })
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            this.color = Color.WHITE
            textSize = 62f
            textAlign = Paint.Align.CENTER
            isFakeBoldText = true
        }
        c.drawText(letter, 64f, 86f, p)
        return ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.PNG, 95, it); bmp.recycle() }.toByteArray()
    }

    private fun renderWindowThumbnailJpeg(appName: String, title: String, accent: Int): ByteArray {
        val bmp = Bitmap.createBitmap(320, 200, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawColor(Color.rgb(26, 28, 36))
        c.drawRect(0f, 0f, 320f, 34f, Paint().apply { color = accent })
        c.drawCircle(18f, 17f, 5f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(255, 95, 86) })
        c.drawCircle(34f, 17f, 5f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(255, 189, 46) })
        c.drawCircle(50f, 17f, 5f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(39, 201, 63) })
        val tp = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; textSize = 18f; isFakeBoldText = true }
        c.drawText(appName, 20f, 76f, tp)
        tp.textSize = 14f; tp.color = Color.rgb(188, 196, 212); tp.isFakeBoldText = false
        c.drawText(title, 20f, 102f, tp)
        val bar = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(66, 74, 92) }
        for (i in 0..2) {
            c.drawRoundRect(RectF(20f, 124f + i * 20f, 280f - i * 48f, 134f + i * 20f), 5f, 5f, bar)
        }
        return ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.JPEG, 85, it); bmp.recycle() }.toByteArray()
    }

    private fun defaultWindows(): List<LauncherWindow> = listOf(
        LauncherWindow(1001u, 101, "VeilDemo.swift", "Xcode", "/Applications/Xcode.app", 1280.0, 720.0),
        LauncherWindow(1002u, 102, "SwiftUI Docs", "Safari", "/Applications/Safari.app", 1200.0, 800.0),
        LauncherWindow(1003u, 102, "Protocol Spec", "Safari", "/Applications/Safari.app", 1200.0, 800.0),
        LauncherWindow(1004u, 102, "Android Compose", "Safari", "/Applications/Safari.app", 1200.0, 800.0),
        LauncherWindow(1005u, 102, "QUIC Benchmarks", "Safari", "/Applications/Safari.app", 1200.0, 800.0),
        LauncherWindow(1006u, 103, "Desktop", "Finder", "/System/Library/CoreServices/Finder.app", 1040.0, 680.0),
        LauncherWindow(1007u, 104, "zsh — 120×36", "Terminal", "/System/Applications/Utilities/Terminal.app", 960.0, 620.0),
    )

    private fun defaultDock(): List<DockApp> = listOf(
        DockApp("/System/Library/CoreServices/Finder.app", "Finder", isRunning = true),
        DockApp("/Applications/Safari.app", "Safari", isRunning = true),
        DockApp("/Applications/Xcode.app", "Xcode", isRunning = true),
        DockApp("/System/Applications/Utilities/Terminal.app", "Terminal", isRunning = true),
        DockApp("/System/Applications/Notes.app", "Notes", isRunning = false),
        DockApp("/System/Applications/Music.app", "Music", isRunning = false),
    )

    private fun defaultApps(): List<LauncherApp> = listOf(
        LauncherApp("/System/Library/CoreServices/Finder.app", "Finder", "Finder.app"),
        LauncherApp("/Applications/Safari.app", "Safari", "Safari.app"),
        LauncherApp("/Applications/Xcode.app", "Xcode", "Xcode.app"),
        LauncherApp("/System/Applications/Utilities/Terminal.app", "Terminal", "Terminal.app"),
        LauncherApp("/System/Applications/Notes.app", "Notes", "Notes.app"),
        LauncherApp("/System/Applications/Music.app", "Music", "Music.app"),
        LauncherApp("/System/Applications/Calendar.app", "Calendar", "Calendar.app"),
        LauncherApp("/System/Applications/System Settings.app", "Settings", "System Settings.app"),
    )

    companion object {
        private const val TAG = "VeilLoopbackHost"
    }
}
