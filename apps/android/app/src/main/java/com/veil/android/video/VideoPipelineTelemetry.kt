package com.veil.android.video

import android.util.Log
import com.veil.protocol.DisplaySize
import com.veil.protocol.StreamQuality
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * Snapshot of one 1-second video pipeline measurement window across all 3 stages:
 * 1. Host push arrival (`hostPushFps`, `rxKbps`)
 * 2. MediaCodec decode output (`decodeFps`)
 * 3. Surface render output (`displayFps`, `dropped`)
 */
data class VideoFpsSnapshot(
    val hostPushFps: Double,
    val decodeFps: Double,
    val displayFps: Double,
    val rxKbps: Double,
    val decodedSize: String,
    val requestedSize: String,
    val hostQuality: String,
    val dropped: Int,
)

/**
 * Thread-safe per-second aggregator emitting `VeilFps` logs for real-device FPS & quality diagnosis.
 */
class VideoPipelineTelemetry {
    private val hostPushCount = AtomicInteger(0)
    private val hostPushBytes = AtomicLong(0L)
    private val decodeOutputCount = AtomicInteger(0)
    private val displayRenderCount = AtomicInteger(0)
    private val droppedCount = AtomicInteger(0)
    private val windowStartNs = AtomicLong(0L)

    @Volatile private var requestedSize: DisplaySize? = null
    @Volatile private var decodedWidth: Int = 0
    @Volatile private var decodedHeight: Int = 0
    @Volatile private var hostQualitySummary: String = "none"
    @Volatile var lastRxKbps: Double = 0.0
        private set

    fun recordHostPush(byteCount: Int) {
        ensureWindowStarted()
        hostPushCount.incrementAndGet()
        if (byteCount > 0) {
            hostPushBytes.addAndGet(byteCount.toLong())
        }
    }

    fun recordDecodeOutput() {
        ensureWindowStarted()
        decodeOutputCount.incrementAndGet()
    }

    fun recordDisplayRender() {
        ensureWindowStarted()
        displayRenderCount.incrementAndGet()
    }

    fun recordDropped() {
        ensureWindowStarted()
        droppedCount.incrementAndGet()
    }

    fun updateRequestedDisplay(display: DisplaySize) {
        requestedSize = display
    }

    fun updateDecodedSize(width: Int, height: Int) {
        if (width > 0 && height > 0) {
            decodedWidth = width
            decodedHeight = height
        }
    }

    fun updateHostQuality(quality: StreamQuality) {
        val chroma = if (quality.fullChroma) "4:4:4" else "4:2:0"
        hostQualitySummary = String.format(
            Locale.US,
            "%dkbps/%dfps/%s/x%.2f",
            quality.bitrate / 1000,
            quality.fps,
            chroma,
            quality.scale,
        )
    }

    fun maybeEmitPerSecondLog(nowNs: Long = System.nanoTime()): VideoFpsSnapshot? {
        val start = windowStartNs.get()
        if (start == 0L) {
            windowStartNs.compareAndSet(0L, nowNs)
            return null
        }
        val elapsedNs = nowNs - start
        if (elapsedNs < ONE_SECOND_NS) return null
        if (!windowStartNs.compareAndSet(start, nowNs)) return null

        val push = hostPushCount.getAndSet(0)
        val bytes = hostPushBytes.getAndSet(0L)
        val decode = decodeOutputCount.getAndSet(0)
        val display = displayRenderCount.getAndSet(0)
        val dropped = droppedCount.getAndSet(0)
        if (push == 0 && decode == 0 && display == 0 && dropped == 0) {
            return null
        }

        val elapsedSec = elapsedNs / 1_000_000_000.0
        val req = requestedSize?.let { "${it.width}x${it.height}" } ?: "none"
        val dec = if (decodedWidth > 0 && decodedHeight > 0) "${decodedWidth}x${decodedHeight}" else "0x0"
        val snapshot = VideoFpsSnapshot(
            hostPushFps = push / elapsedSec,
            decodeFps = decode / elapsedSec,
            displayFps = display / elapsedSec,
            rxKbps = (bytes * 8.0) / elapsedSec / 1000.0,
            decodedSize = dec,
            requestedSize = req,
            hostQuality = hostQualitySummary,
            dropped = dropped,
        )
        lastRxKbps = snapshot.rxKbps
        runCatching {
            Log.i(
                TAG,
                String.format(
                    Locale.US,
                    "VeilFps hostPushFps=%.1f decodeFps=%.1f displayFps=%.1f rxKbps=%.0f decSize=%s reqSize=%s hostQual=%s dropped=%d",
                    snapshot.hostPushFps,
                    snapshot.decodeFps,
                    snapshot.displayFps,
                    snapshot.rxKbps,
                    snapshot.decodedSize,
                    snapshot.requestedSize,
                    snapshot.hostQuality,
                    snapshot.dropped,
                ),
            )
        }
        return snapshot
    }

    fun reset() {
        hostPushCount.set(0)
        hostPushBytes.set(0L)
        decodeOutputCount.set(0)
        displayRenderCount.set(0)
        droppedCount.set(0)
        windowStartNs.set(0L)
        decodedWidth = 0
        decodedHeight = 0
        hostQualitySummary = "none"
        lastRxKbps = 0.0
    }

    private fun ensureWindowStarted() {
        if (windowStartNs.get() == 0L) {
            windowStartNs.compareAndSet(0L, System.nanoTime())
        }
    }

    companion object {
        const val TAG = "VeilFps"
        private const val ONE_SECOND_NS = 1_000_000_000L
    }
}
