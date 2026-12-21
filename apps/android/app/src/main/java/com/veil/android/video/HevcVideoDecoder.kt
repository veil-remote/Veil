package com.veil.android.video

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.util.Log
import android.view.Surface
import com.veil.protocol.VideoCodec
import com.veil.protocol.VideoPacket
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.ArrayDeque
import java.util.concurrent.atomic.AtomicLong

/**
 * Asynchronous zero-copy `MediaCodec("video/hevc")` hardware decoder outputting directly to a [Surface].
 *
 * - Runs on dedicated `HandlerThread("veil-video-decode", THREAD_PRIORITY_URGENT_DISPLAY)`
 * - In-place HVCC 4B-BE-length -> Annex-B `00 00 00 01` conversion
 * - Supports `KEY_LOW_LATENCY`, `FEATURE_AdaptivePlayback` (3840x2160), `setOutputSurface`,
 *   [VideoSinkBox] GOP caching, `flushForWindowSwitch`, and 500ms-throttled keyframe requests.
 */
class HevcVideoDecoder(
    private val onRequestKeyframe: () -> Unit,
    private val onOutputDimensionsChanged: (width: Int, height: Int) -> Unit = { _, _ -> },
    private val onFrameRendered: (width: Int, height: Int, frameSeq: Long) -> Unit = { _, _, _ -> },
    private val telemetry: VideoPipelineTelemetry? = null,
) {
    private val sinkBox = VideoSinkBox()
    private val pendingInputIndices = ArrayDeque<Int>()
    private val pendingAccessUnits = ArrayDeque<QueuedUnit>()
    private val epochGen = AtomicLong(1L)
    private val qualifyingEpoch = AtomicLong(1L)
    @Volatile private var activeCodecEpoch: Long = 1L
    private val lastKeyframeRequestMs = AtomicLong(0L)
    private val renderedFrameCounter = AtomicLong(0L)

    private val _videoFps = MutableStateFlow(0.0)
    val videoFps: StateFlow<Double> = _videoFps.asStateFlow()

    private val _hasRenderedFirstFrame = MutableStateFlow(false)
    val hasRenderedFirstFrame: StateFlow<Boolean> = _hasRenderedFirstFrame.asStateFlow()

    private val _hasRenderedFrameInConnection = MutableStateFlow(false)
    val hasRenderedFrameInConnection: StateFlow<Boolean> = _hasRenderedFrameInConnection.asStateFlow()

    val decodedFrameCount: Long get() = renderedFrameCounter.get()

    private data class QueuedUnit(
        val epoch: Long,
        val annexB: ByteArray,
        val isKeyframe: Boolean,
        val ptsUs: Long,
        val hasParameterSets: Boolean,
    )

    private var handlerThread: HandlerThread? = null
    private var handler: Handler? = null
    private var codec: MediaCodec? = null
    private var currentSurface: Surface? = null
    private var waitingForKeyframe = true
    private var firstSentAtUs: ULong? = null
    private var lastPtsUs: Long = -1L
    private var outputWidth = 0
    private var outputHeight = 0
    private var fpsWindowStartNs = 0L
    private var fpsWindowFrames = 0

    @Synchronized
    fun start(surface: Surface?, initialWidth: Int = 1280, initialHeight: Int = 720) {
        if (handlerThread == null) {
            val thread = HandlerThread("veil-video-decode", Process.THREAD_PRIORITY_URGENT_DISPLAY)
            thread.start()
            handlerThread = thread
            handler = Handler(thread.looper)
        }
        currentSurface = surface
        if (surface != null && surface.isValid) {
            handler?.post { configureCodecOnThread(surface, initialWidth, initialHeight) }
        }
    }

    fun setOutputSurface(surface: Surface?) {
        val h = handler ?: run {
            start(surface)
            return
        }
        h.post {
            val activeCodec = codec
            if (surface == null || !surface.isValid) {
                currentSurface = surface
                return@post
            }
            if (surface === currentSurface && activeCodec != null) {
                return@post
            }
            currentSurface = surface
            applySurfaceFrameRateHint(surface)
            if (activeCodec != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                runCatching {
                    activeCodec.setOutputSurface(surface)
                    requestKeyframeIfAllowed()
                }.onFailure {
                    Log.w(TAG, "setOutputSurface failed, recreating codec: ${it.message}")
                    releaseCodecOnThread()
                    configureCodecOnThread(surface, maxOf(1280, outputWidth), maxOf(720, outputHeight))
                }
            } else {
                configureCodecOnThread(surface, maxOf(1280, outputWidth), maxOf(720, outputHeight))
            }
        }
    }

    /** Submits a decoded [VideoPacket]; converts its HVCC length prefixes to Annex-B in place. */
    fun enqueuePacket(packet: VideoPacket) {
        val info = runCatching {
            VideoPacket.convertHvccToAnnexBInPlace(packet.nalUnits, codec = VideoCodec.HEVC)
        }.getOrNull() ?: return

        val unit = VideoSinkBox.CachedAccessUnit(
            annexB = packet.nalUnits,
            isKeyframe = packet.keyframe && packet.nalUnits.isNotEmpty(),
            sentAtUs = packet.sentAt,
            hasParameterSets = info.hasParameterSets,
        )
        sinkBox.record(unit)

        val h = handler ?: return
        val epoch = epochGen.get()
        h.post {
            if (epoch != epochGen.get()) return@post
            if (waitingForKeyframe && !unit.isKeyframe) {
                requestKeyframeIfAllowed()
                return@post
            }
            if (unit.isKeyframe && unit.annexB.isNotEmpty()) {
                waitingForKeyframe = false
            }
            val ptsUs = nextPtsUs(unit.sentAtUs)
            pendingAccessUnits.addLast(
                QueuedUnit(
                    epoch = epoch,
                    annexB = unit.annexB,
                    isKeyframe = unit.isKeyframe,
                    ptsUs = ptsUs,
                    hasParameterSets = unit.hasParameterSets,
                ),
            )
            while (pendingAccessUnits.size > MAX_PENDING_UNITS) {
                pendingAccessUnits.removeFirst()
                telemetry?.recordDropped()
                waitingForKeyframe = true
            }
            drainQueueOnThread()
        }
    }

    /** Resets first-frame state, GOP cache, and queued units when starting or leaving a session. */
    fun resetForNewSession() {
        val nextEpoch = epochGen.incrementAndGet()
        qualifyingEpoch.set(nextEpoch)
        renderedFrameCounter.set(0L)
        _videoFps.value = 0.0
        _hasRenderedFirstFrame.value = false
        _hasRenderedFrameInConnection.value = false
        sinkBox.clear()
        val h = handler ?: run {
            activeCodecEpoch = nextEpoch
            return
        }
        h.post {
            pendingAccessUnits.clear()
            pendingInputIndices.clear()
            waitingForKeyframe = true
            firstSentAtUs = null
            lastPtsUs = -1L
            outputWidth = 0
            outputHeight = 0
            fpsWindowStartNs = 0L
            fpsWindowFrames = 0
            codec?.let { active ->
                runCatching {
                    active.flush()
                    active.start()
                }
            }
            if (nextEpoch > activeCodecEpoch) activeCodecEpoch = nextEpoch
        }
    }

    /**
     * Isolates transport reconnect by advancing epoch, resetting GOP/keyframe gating, flushing queued
     * buffers, and resetting per-connection first-frame state while letting the UI keep a frozen bridge frame.
     */
    fun resetForReconnect() {
        val nextEpoch = epochGen.incrementAndGet()
        qualifyingEpoch.set(nextEpoch)
        _hasRenderedFrameInConnection.value = false
        sinkBox.clear()
        Log.i(TAG, "resetForReconnect epoch=$nextEpoch totalRendered=${renderedFrameCounter.get()}")
        val h = handler ?: run {
            activeCodecEpoch = nextEpoch
            return
        }
        h.post {
            pendingAccessUnits.clear()
            pendingInputIndices.clear()
            waitingForKeyframe = true
            firstSentAtUs = null
            lastPtsUs = -1L
            val active = codec
            if (active != null) {
                runCatching {
                    active.flush()
                    active.start()
                }.onFailure {
                    Log.w(TAG, "resetForReconnect flush failed, recreating codec: ${it.message}")
                    val surface = currentSurface
                    releaseCodecOnThread()
                    if (surface != null && surface.isValid) {
                        configureCodecOnThread(surface, maxOf(1280, outputWidth), maxOf(720, outputHeight))
                    }
                }
            } else {
                val surface = currentSurface
                if (surface != null && surface.isValid) {
                    configureCodecOnThread(surface, maxOf(1280, outputWidth), maxOf(720, outputHeight))
                }
            }
            if (nextEpoch > activeCodecEpoch) activeCodecEpoch = nextEpoch
        }
    }

    /** Repairs a stalled or unconfigured decoder pipeline after reconnect and requests a fresh keyframe. */
    fun recoverPipelineAfterReconnect() {
        val nextEpoch = epochGen.incrementAndGet()
        qualifyingEpoch.set(nextEpoch)
        _hasRenderedFrameInConnection.value = false
        sinkBox.clear()
        Log.w(TAG, "recoverPipelineAfterReconnect epoch=$nextEpoch hasCodec=${codec != null}")
        val h = handler ?: run {
            activeCodecEpoch = nextEpoch
            requestKeyframeIfAllowed(force = true)
            return
        }
        h.post {
            pendingAccessUnits.clear()
            pendingInputIndices.clear()
            waitingForKeyframe = true
            firstSentAtUs = null
            lastPtsUs = -1L
            val active = codec
            val surface = currentSurface
            if (active != null) {
                runCatching {
                    active.flush()
                    active.start()
                }.onFailure {
                    releaseCodecOnThread()
                    if (surface != null && surface.isValid) {
                        configureCodecOnThread(surface, maxOf(1280, outputWidth), maxOf(720, outputHeight))
                    }
                }
            } else if (surface != null && surface.isValid) {
                configureCodecOnThread(surface, maxOf(1280, outputWidth), maxOf(720, outputHeight))
            }
            if (nextEpoch > activeCodecEpoch) activeCodecEpoch = nextEpoch
            requestKeyframeIfAllowed(force = true)
        }
    }

    /** Advances `videoEpoch`, flushes pending buffers/GOP cache, and requests a fresh IDR frame. */
    fun flushForWindowSwitch() {
        val nextEpoch = epochGen.incrementAndGet()
        Log.i(FLICKER_TAG, "flushForWindowSwitch epoch=$nextEpoch totalRendered=${renderedFrameCounter.get()}")
        sinkBox.clear()
        val h = handler ?: run {
            activeCodecEpoch = nextEpoch
            return
        }
        h.post {
            pendingAccessUnits.clear()
            pendingInputIndices.clear()
            waitingForKeyframe = true
            firstSentAtUs = null
            lastPtsUs = -1L
            codec?.let { active ->
                runCatching {
                    active.flush()
                    active.start()
                }.onFailure {
                    Log.w(TAG, "flushForWindowSwitch error: ${it.message}")
                    val surface = currentSurface
                    releaseCodecOnThread()
                    if (surface != null && surface.isValid) {
                        configureCodecOnThread(surface, maxOf(1280, outputWidth), maxOf(720, outputHeight))
                    }
                }
            }
            if (nextEpoch > activeCodecEpoch) activeCodecEpoch = nextEpoch
            requestKeyframeIfAllowed(force = true)
        }
    }

    /**
     * Requests a fresh IDR keyframe without calling `MediaCodec.flush()` or clearing the current
     * rendered frame on screen, preventing black/dark flashes during in-session window switches.
     */
    fun requestRefreshWithoutFlush(reason: String = "window_switch") {
        Log.i(FLICKER_TAG, "requestRefreshWithoutFlush reason=$reason totalRendered=${renderedFrameCounter.get()}")
        requestKeyframeIfAllowed(force = true)
    }

    fun requestKeyframeIfAllowed(force: Boolean = false) {
        val nowMs = System.nanoTime() / 1_000_000L
        val last = lastKeyframeRequestMs.get()
        if (!force && nowMs - last < KEYFRAME_THROTTLE_MS) return
        if (lastKeyframeRequestMs.compareAndSet(last, nowMs)) {
            onRequestKeyframe()
        }
    }

    fun release() {
        val h = handler
        val t = handlerThread
        handler = null
        handlerThread = null
        if (h != null) {
            h.post {
                releaseCodecOnThread()
                t?.quitSafely()
            }
        } else {
            t?.quitSafely()
        }
        sinkBox.clear()
    }

    private fun configureCodecOnThread(surface: Surface, width: Int, height: Int) {
        releaseCodecOnThread()
        val safeW = maxOf(64, width)
        val safeH = maxOf(64, height)
        val configuredEpoch = epochGen.get()
        activeCodecEpoch = configuredEpoch
        applySurfaceFrameRateHint(surface)
        val created = runCatching {
            val preferredName = selectHevcDecoderName()
            val decoder = if (preferredName != null) {
                runCatching { MediaCodec.createByCodecName(preferredName) }.getOrNull()
                    ?: MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_HEVC)
            } else {
                MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_HEVC)
            }
            val callback = object : MediaCodec.Callback() {
                override fun onInputBufferAvailable(mc: MediaCodec, index: Int) {
                    if (mc !== codec) return
                    pendingInputIndices.addLast(index)
                    drainQueueOnThread()
                }

                override fun onOutputBufferAvailable(
                    mc: MediaCodec,
                    index: Int,
                    info: MediaCodec.BufferInfo,
                ) {
                    if (mc !== codec) return
                    if (info.size > 0) {
                        telemetry?.recordDecodeOutput()
                    }
                    val currentEpoch = epochGen.get()
                    val codecEpoch = activeCodecEpoch
                    val render = shouldRenderOutputBuffer(info.size, currentEpoch, codecEpoch)
                    val releasedOk = runCatching {
                        mc.releaseOutputBuffer(index, render)
                        true
                    }.getOrDefault(false)
                    if (render && releasedOk) {
                        telemetry?.recordDisplayRender()
                        telemetry?.maybeEmitPerSecondLog()
                        val frameSeq = renderedFrameCounter.incrementAndGet()
                        val isFirst = frameSeq == 1L
                        if (!_hasRenderedFirstFrame.value) {
                            _hasRenderedFirstFrame.value = true
                            Log.i(TAG, "first frame rendered size=${if (outputWidth > 0) outputWidth else safeW}x${if (outputHeight > 0) outputHeight else safeH}")
                        }
                        if (!_hasRenderedFrameInConnection.value &&
                            shouldMarkConnectionFrameRendered(currentEpoch, codecEpoch, qualifyingEpoch.get())
                        ) {
                            _hasRenderedFrameInConnection.value = true
                        }
                        recordFpsTick()
                        val reportedW = if (outputWidth > 0) outputWidth else safeW
                        val reportedH = if (outputHeight > 0) outputHeight else safeH
                        if (isFirst || (outputWidth > 0 && outputHeight > 0)) {
                            onFrameRendered(reportedW, reportedH, frameSeq)
                        }
                    } else if (info.size > 0) {
                        telemetry?.recordDropped()
                    }
                }

                override fun onError(mc: MediaCodec, e: MediaCodec.CodecException) {
                    Log.e(TAG, "MediaCodec error: ${e.diagnosticInfo}")
                    waitingForKeyframe = true
                    requestKeyframeIfAllowed(force = true)
                }

                override fun onOutputFormatChanged(mc: MediaCodec, format: MediaFormat) {
                    val hasCrop = format.containsKey(MediaFormat.KEY_CROP_LEFT) &&
                        format.containsKey(MediaFormat.KEY_CROP_RIGHT) &&
                        format.containsKey(MediaFormat.KEY_CROP_TOP) &&
                        format.containsKey(MediaFormat.KEY_CROP_BOTTOM)
                    val w = if (hasCrop) {
                        format.getInteger(MediaFormat.KEY_CROP_RIGHT) -
                            format.getInteger(MediaFormat.KEY_CROP_LEFT) + 1
                    } else {
                        format.getInteger(MediaFormat.KEY_WIDTH)
                    }
                    val h = if (hasCrop) {
                        format.getInteger(MediaFormat.KEY_CROP_BOTTOM) -
                            format.getInteger(MediaFormat.KEY_CROP_TOP) + 1
                    } else {
                        format.getInteger(MediaFormat.KEY_HEIGHT)
                    }
                    outputWidth = w
                    outputHeight = h
                    telemetry?.updateDecodedSize(w, h)
                    Log.i(TAG, "onOutputFormatChanged size=${w}x${h}")
                    Log.i(FLICKER_TAG, "onOutputFormatChanged size=${w}x${h} totalRendered=${renderedFrameCounter.get()}")
                    onOutputDimensionsChanged(w, h)
                }
            }
            val caps = runCatching {
                decoder.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_HEVC)
            }.getOrNull()
            val adaptive = caps?.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_AdaptivePlayback) == true
            val maxAdaptiveW = minOf(
                MAX_ADAPTIVE_WIDTH,
                caps?.videoCapabilities?.supportedWidths?.upper ?: MAX_ADAPTIVE_WIDTH,
            ).coerceAtLeast(safeW)
            val maxAdaptiveH = minOf(
                MAX_ADAPTIVE_HEIGHT,
                caps?.videoCapabilities?.supportedHeights?.upper ?: MAX_ADAPTIVE_HEIGHT,
            ).coerceAtLeast(safeH)

            fun buildFormat(tier: Int): MediaFormat =
                MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_HEVC, safeW, safeH).apply {
                    if (tier <= 2) {
                        runCatching { setInteger(MediaFormat.KEY_PRIORITY, 0) }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            runCatching { setInteger(MediaFormat.KEY_LOW_LATENCY, 1) }
                        }
                    }
                    if (tier == 1) {
                        runCatching { setInteger(MediaFormat.KEY_OPERATING_RATE, 120) }
                    }
                    if (adaptive) {
                        setInteger(MediaFormat.KEY_MAX_WIDTH, maxAdaptiveW)
                        setInteger(MediaFormat.KEY_MAX_HEIGHT, maxAdaptiveH)
                    }
                }

            var chosenTier = 1
            var configured = false
            for (tier in 1..3) {
                val ok = runCatching {
                    if (tier > 1) decoder.reset()
                    decoder.setCallback(callback, handler)
                    decoder.configure(buildFormat(tier), surface, null, 0)
                    true
                }.getOrDefault(false)
                if (ok) {
                    chosenTier = tier
                    configured = true
                    break
                }
                Log.w(TAG, "HEVC configure tier=$tier rejected by ${decoder.name}")
            }
            if (!configured) {
                error("All 3 HEVC configure tiers failed for ${decoder.name}")
            }
            Log.i(
                TAG,
                "configuring HEVC decoder=${decoder.name} tier=$chosenTier size=${safeW}x${safeH} maxAdaptive=${maxAdaptiveW}x${maxAdaptiveH} lowLatency=${chosenTier <= 2}",
            )
            decoder.start()
            decoder
        }.onFailure {
            Log.e(TAG, "Failed to configure HEVC decoder: ${it.message}")
        }.getOrNull()

        codec = created
        if (created != null) {
            waitingForKeyframe = true
            val staleOrEmpty = sinkBox.isStale(maxAgeMs = 500L)
            val cached = sinkBox.drainForAttach()
            if (cached.isNotEmpty()) {
                for (unit in cached) {
                    if (unit.isKeyframe) waitingForKeyframe = false
                    pendingAccessUnits.addLast(
                        QueuedUnit(
                            epoch = configuredEpoch,
                            annexB = unit.annexB,
                            isKeyframe = unit.isKeyframe,
                            ptsUs = nextPtsUs(unit.sentAtUs),
                            hasParameterSets = unit.hasParameterSets,
                        ),
                    )
                }
                drainQueueOnThread()
                if (staleOrEmpty) {
                    requestKeyframeIfAllowed(force = true)
                }
            } else {
                requestKeyframeIfAllowed(force = true)
            }
        }
    }

    private fun drainQueueOnThread() {
        val activeCodec = codec ?: return
        val currentEpoch = epochGen.get()
        while (pendingInputIndices.isNotEmpty() && pendingAccessUnits.isNotEmpty()) {
            val unit = pendingAccessUnits.peekFirst() ?: break
            if (unit.epoch != currentEpoch) {
                pendingAccessUnits.removeFirst()
                continue
            }
            val inputIndex = pendingInputIndices.removeFirst()
            pendingAccessUnits.removeFirst()
            runCatching {
                val inputBuffer = activeCodec.getInputBuffer(inputIndex) ?: return@runCatching
                inputBuffer.clear()
                if (unit.annexB.size > inputBuffer.remaining()) {
                    Log.w(TAG, "HEVC access unit (${unit.annexB.size}B) exceeds input buffer (${inputBuffer.remaining()}B)")
                    activeCodec.queueInputBuffer(inputIndex, 0, 0, unit.ptsUs, 0)
                    waitingForKeyframe = true
                    requestKeyframeIfAllowed()
                    return@runCatching
                }
                inputBuffer.put(unit.annexB)
                val flags = if (unit.isKeyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                activeCodec.queueInputBuffer(inputIndex, 0, unit.annexB.size, unit.ptsUs, flags)
            }.onFailure {
                Log.w(TAG, "queueInputBuffer failed: ${it.message}")
                waitingForKeyframe = true
                requestKeyframeIfAllowed()
            }
        }
    }

    private fun releaseCodecOnThread() {
        pendingInputIndices.clear()
        pendingAccessUnits.clear()
        codec?.let { active ->
            runCatching { active.stop() }
            runCatching { active.release() }
        }
        codec = null
    }

    private fun nextPtsUs(sentAtUs: ULong): Long {
        val base = firstSentAtUs ?: sentAtUs.also { firstSentAtUs = it }
        val delta = if (sentAtUs >= base) {
            minOf(sentAtUs - base, Long.MAX_VALUE.toULong() - 1UL).toLong()
        } else {
            lastPtsUs + 16_667L
        }
        val monotonic = maxOf(delta, lastPtsUs + 1L)
        lastPtsUs = monotonic
        return monotonic
    }

    private fun recordFpsTick() {
        val nowNs = System.nanoTime()
        if (fpsWindowStartNs == 0L) {
            fpsWindowStartNs = nowNs
            fpsWindowFrames = 1
            return
        }
        fpsWindowFrames++
        val elapsedNs = nowNs - fpsWindowStartNs
        if (elapsedNs >= 1_000_000_000L) {
            val fps = fpsWindowFrames * 1_000_000_000.0 / elapsedNs
            _videoFps.value = fps
            Log.i(TAG, "videoFps=${"%.1f".format(fps)} totalRendered=${renderedFrameCounter.get()} size=${outputWidth}x${outputHeight}")
            fpsWindowFrames = 0
            fpsWindowStartNs = nowNs
        }
    }

    companion object {
        private const val TAG = "HevcVideoDecoder"
        private const val FLICKER_TAG = "VeilFlicker"
        private const val KEYFRAME_THROTTLE_MS = 500L
        private const val MAX_ADAPTIVE_WIDTH = 3840
        private const val MAX_ADAPTIVE_HEIGHT = 2560
        private const val MAX_PENDING_UNITS = 120

        private fun applySurfaceFrameRateHint(surface: Surface) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                runCatching {
                    surface.setFrameRate(
                        60f,
                        Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                        Surface.CHANGE_FRAME_RATE_ALWAYS,
                    )
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                runCatching {
                    surface.setFrameRate(60f, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
                }
            }
        }

        private fun selectHevcDecoderName(): String? = runCatching {
            val infos = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            var lowLatencyHw: String? = null
            var fallbackHw: String? = null
            for (info in infos) {
                if (info.isEncoder) continue
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && info.isAlias) continue
                val supported = info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_HEVC, ignoreCase = true) }
                if (!supported) continue
                val isSoftware = (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && info.isSoftwareOnly) ||
                    info.name.startsWith("OMX.google.", ignoreCase = true) ||
                    info.name.startsWith("c2.android.", ignoreCase = true)
                if (isSoftware) continue
                val caps = runCatching { info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_HEVC) }.getOrNull()
                val supportsLowLatency = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                    caps?.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency) == true
                if (supportsLowLatency && lowLatencyHw == null) {
                    lowLatencyHw = info.name
                }
                if (fallbackHw == null) {
                    fallbackHw = info.name
                }
            }
            val chosen = lowLatencyHw ?: fallbackHw
            Log.i(TAG, "selectHevcDecoderName chosen=$chosen lowLatencyHw=$lowLatencyHw fallbackHw=$fallbackHw")
            chosen
        }.getOrNull()

        internal fun shouldRenderOutputBuffer(
            infoSize: Int,
            currentEpoch: Long,
            codecEpoch: Long,
        ): Boolean = infoSize > 0 && currentEpoch == codecEpoch

        internal fun shouldMarkConnectionFrameRendered(
            currentEpoch: Long,
            codecEpoch: Long,
            qualifyingEpoch: Long,
        ): Boolean = currentEpoch == codecEpoch && codecEpoch >= qualifyingEpoch
    }
}
