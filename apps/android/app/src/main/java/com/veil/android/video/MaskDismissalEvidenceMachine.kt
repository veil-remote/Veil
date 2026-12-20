package com.veil.android.video

import com.veil.protocol.DisplaySize
import kotlin.math.abs

enum class MaskDismissReason {
    HOST_SETTLED,
    STABLE,
    FIRST_FRAME,
    WATCHDOG,
}

data class MaskHideEvidenceRecord(
    val frames: Int,
    val elapsedMs: Long,
    val reason: MaskDismissReason,
    val windowId: UInt?,
)

data class MaskPollResult(
    val requestKeyframe: Boolean,
    val dismissRecord: MaskHideEvidenceRecord?,
)

/**
 * 1:1 port of iOS `MaskDismissalEvidenceMachine` (`PinnaceSessionClient.swift:422-807`).
 * Prevents premature dismissal or stale-frame flicker during display reconfiguration and window launches.
 */
class MaskDismissalEvidenceMachine(
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000L },
) {
    sealed interface Mode {
        data object Idle : Mode
        data class Reconfiguring(val target: DisplaySize) : Mode
        data class WindowLaunch(val hostConfirmed: Boolean) : Mode
    }

    var requiredConsecutiveFrames: Int = 1
    var maxInterFrameGapMs: Long = 200L
    var reconfigStabilityWindowMs: Long = 120L
    var launchFirstFrameStabilityWindowMs: Long = 180L
    var launchHostSettledPaintDelayMs: Long = 90L
    var minimumDisplayDurationMs: Long = 180L
    var watchdogTimeoutMs: Long = 1_500L
    var launchPostConfirmWatchdogTimeoutMs: Long = 2_500L
    var launchKeyframeInitialDelayMs: Long = 400L
    var launchKeyframeRetryIntervalMs: Long = 250L
    var maxLaunchKeyframeRetries: Int = 3
    var dimensionTolerancePx: Int = 2

    var mode: Mode = Mode.Idle
        private set
    var pendingSettleWindowId: UInt? = null
        private set
    var maskShownAtMs: Long? = null
        private set
    var totalQualifyingFrames: Int = 0
        private set
    var consecutiveMatchingFrames: Int = 0
        private set
    var keyframeRetriesSent: Int = 0
        private set
    var lastObservedDecodedSize: DisplaySize? = null
        private set

    private var lastMatchingFrameAtMs: Long? = null
    private var postLaunchStartedAtMs: Long? = null
    private var stableDeadlineMs: Long? = null
    private var hostSettledReadyAtMs: Long? = null
    private var latchedHostSettledSize: DisplaySize? = null
    private var watchdogDeadlineMs: Long? = null
    private var nextKeyframeRetryAtMs: Long? = null
    private var minimumQualifyingFrameSeq: Long = 0L

    val isActive: Boolean @Synchronized get() = mode != Mode.Idle
    val isLaunchMode: Boolean @Synchronized get() = mode is Mode.WindowLaunch

    @Synchronized
    fun setMinimumQualifyingFrameSeq(seq: Long) {
        minimumQualifyingFrameSeq = maxOf(0L, seq)
    }

    @Synchronized
    fun reset() {
        mode = Mode.Idle
        pendingSettleWindowId = null
        maskShownAtMs = null
        totalQualifyingFrames = 0
        consecutiveMatchingFrames = 0
        keyframeRetriesSent = 0
        lastObservedDecodedSize = null
        lastMatchingFrameAtMs = null
        postLaunchStartedAtMs = null
        stableDeadlineMs = null
        hostSettledReadyAtMs = null
        latchedHostSettledSize = null
        watchdogDeadlineMs = null
        nextKeyframeRetryAtMs = null
        minimumQualifyingFrameSeq = 0L
    }

    @Synchronized
    fun beginReconfiguration(
        target: DisplaySize,
        settleWindowId: UInt?,
        nowMs: Long = clockMs(),
    ) {
        val evenTarget = evenPixelSize(target)
        if (maskShownAtMs == null || mode == Mode.Idle) {
            maskShownAtMs = nowMs
        }
        mode = Mode.Reconfiguring(evenTarget)
        pendingSettleWindowId = settleWindowId
        totalQualifyingFrames = 0
        consecutiveMatchingFrames = 0
        keyframeRetriesSent = 0
        lastObservedDecodedSize = null
        lastMatchingFrameAtMs = null
        postLaunchStartedAtMs = null
        stableDeadlineMs = null
        hostSettledReadyAtMs = null
        latchedHostSettledSize = null
        nextKeyframeRetryAtMs = null
        minimumQualifyingFrameSeq = 0L
        watchdogDeadlineMs = nowMs + watchdogTimeoutMs
    }

    @Synchronized
    fun beginWindowLaunch(
        settleWindowId: UInt?,
        hostConfirmed: Boolean = false,
        nowMs: Long = clockMs(),
    ) {
        if (maskShownAtMs == null || mode == Mode.Idle) {
            maskShownAtMs = nowMs
        }
        mode = Mode.WindowLaunch(hostConfirmed)
        if (settleWindowId != null) {
            pendingSettleWindowId = settleWindowId
        }
        totalQualifyingFrames = 0
        consecutiveMatchingFrames = 0
        keyframeRetriesSent = 0
        lastObservedDecodedSize = null
        lastMatchingFrameAtMs = null
        stableDeadlineMs = null
        hostSettledReadyAtMs = null
        latchedHostSettledSize = null
        minimumQualifyingFrameSeq = 0L
        if (hostConfirmed) {
            postLaunchStartedAtMs = nowMs
            nextKeyframeRetryAtMs = nowMs + launchKeyframeInitialDelayMs
            watchdogDeadlineMs = nowMs + watchdogTimeoutMs
        } else {
            postLaunchStartedAtMs = null
            nextKeyframeRetryAtMs = null
            watchdogDeadlineMs = null
        }
    }

    @Synchronized
    fun markHostLaunchConfirmed(
        settleWindowId: UInt? = null,
        nowMs: Long = clockMs(),
    ) {
        if (settleWindowId != null) {
            pendingSettleWindowId = settleWindowId
        }
        when (val current = mode) {
            Mode.Idle -> beginWindowLaunch(pendingSettleWindowId, hostConfirmed = true, nowMs = nowMs)
            is Mode.WindowLaunch -> {
                if (!current.hostConfirmed) {
                    mode = Mode.WindowLaunch(hostConfirmed = true)
                    totalQualifyingFrames = 0
                    consecutiveMatchingFrames = 0
                    keyframeRetriesSent = 0
                    lastObservedDecodedSize = null
                    lastMatchingFrameAtMs = null
                    stableDeadlineMs = null
                    hostSettledReadyAtMs = null
                    latchedHostSettledSize = null
                    postLaunchStartedAtMs = nowMs
                    nextKeyframeRetryAtMs = nowMs + launchKeyframeInitialDelayMs
                    watchdogDeadlineMs = nowMs + launchPostConfirmWatchdogTimeoutMs
                }
            }
            is Mode.Reconfiguring -> Unit
        }
    }

    @Synchronized
    fun noteDisplayEvent(display: DisplaySize, nowMs: Long = clockMs()) {
        val evenDisplay = evenPixelSize(display)
        when (val current = mode) {
            Mode.Idle -> Unit
            is Mode.Reconfiguring -> {
                if (!sizesMatch(evenDisplay, current.target)) {
                    mode = Mode.Reconfiguring(evenDisplay)
                    consecutiveMatchingFrames = 0
                    lastMatchingFrameAtMs = null
                    stableDeadlineMs = null
                    hostSettledReadyAtMs = null
                } else if (stableDeadlineMs != null) {
                    val lastDecoded = lastObservedDecodedSize
                    if (lastDecoded != null && !sizesMatch(evenDisplay, lastDecoded)) {
                        consecutiveMatchingFrames = 0
                        lastMatchingFrameAtMs = null
                        stableDeadlineMs = null
                    }
                }
            }
            is Mode.WindowLaunch -> {
                val lastDecoded = lastObservedDecodedSize
                if (current.hostConfirmed && lastDecoded != null && !sizesMatch(evenDisplay, lastDecoded)) {
                    totalQualifyingFrames = 0
                    stableDeadlineMs = null
                    hostSettledReadyAtMs = null
                }
            }
        }
    }

    @Synchronized
    fun noteDecodedFrame(
        width: Int,
        height: Int,
        nowMs: Long = clockMs(),
        frameSeq: Long = Long.MAX_VALUE,
    ) {
        if (width <= 0 || height <= 0) return
        if (frameSeq < minimumQualifyingFrameSeq) return
        val current = mode
        if (current is Mode.WindowLaunch && !current.hostConfirmed) {
            // Ignore pre-confirmation frames from the previous window.
            return
        }
        val frameSize = DisplaySize(width, height)
        val previousDecoded = lastObservedDecodedSize
        lastObservedDecodedSize = frameSize

        val latched = latchedHostSettledSize
        if (latched != null && sizesMatch(frameSize, latched)) {
            val minReady = (maskShownAtMs ?: nowMs) + minimumDisplayDurationMs
            val paintReady = if (isLaunchMode) nowMs + launchHostSettledPaintDelayMs else nowMs
            hostSettledReadyAtMs = maxOf(paintReady, minReady)
            latchedHostSettledSize = null
        }

        when (current) {
            Mode.Idle -> return
            is Mode.Reconfiguring -> {
                if (sizesMatch(frameSize, current.target)) {
                    val prevAt = lastMatchingFrameAtMs
                    consecutiveMatchingFrames = if (prevAt != null && nowMs - prevAt <= maxInterFrameGapMs) {
                        consecutiveMatchingFrames + 1
                    } else {
                        1
                    }
                    lastMatchingFrameAtMs = nowMs
                    totalQualifyingFrames++
                    if (consecutiveMatchingFrames >= requiredConsecutiveFrames) {
                        if (stableDeadlineMs == null) {
                            stableDeadlineMs = nowMs + reconfigStabilityWindowMs
                        }
                    } else {
                        stableDeadlineMs = null
                    }
                } else if (frameSize.width >= 64 && frameSize.height >= 64) {
                    // Static or aspect-different desktop (e.g. FULL_DESKTOP): avoid stalling until watchdog.
                    consecutiveMatchingFrames = 0
                    lastMatchingFrameAtMs = null
                    totalQualifyingFrames++
                    if (stableDeadlineMs == null) {
                        stableDeadlineMs = nowMs + launchFirstFrameStabilityWindowMs
                    }
                } else {
                    consecutiveMatchingFrames = 0
                    lastMatchingFrameAtMs = null
                    stableDeadlineMs = null
                }
            }
            is Mode.WindowLaunch -> {
                if (!current.hostConfirmed) return
                nextKeyframeRetryAtMs = null
                if (previousDecoded != null && totalQualifyingFrames > 0 && !sizesMatch(frameSize, previousDecoded)) {
                    totalQualifyingFrames = 1
                    stableDeadlineMs = nowMs + launchFirstFrameStabilityWindowMs
                } else {
                    totalQualifyingFrames++
                    if (stableDeadlineMs == null) {
                        stableDeadlineMs = nowMs + launchFirstFrameStabilityWindowMs
                    }
                }
                lastMatchingFrameAtMs = nowMs
            }
        }
    }

    @Synchronized
    fun noteHostWindowSettled(
        id: UInt,
        width: UInt,
        height: UInt,
        currentDecodedSize: DisplaySize?,
        nowMs: Long = clockMs(),
    ): Boolean {
        if (!isActive) return false
        val current = mode
        if (current is Mode.WindowLaunch && !current.hostConfirmed) return false
        val expectedId = pendingSettleWindowId ?: return false
        if (expectedId != id) return false

        val settledSize = DisplaySize(width.toInt(), height.toInt())
        if (currentDecodedSize != null) {
            if (!sizesMatch(settledSize, currentDecodedSize)) return false
            val minReady = (maskShownAtMs ?: nowMs) + minimumDisplayDurationMs
            val paintReady = if (isLaunchMode) nowMs + launchHostSettledPaintDelayMs else nowMs
            hostSettledReadyAtMs = maxOf(paintReady, minReady)
            return true
        }
        val observed = lastObservedDecodedSize
        if (observed != null && sizesMatch(settledSize, observed)) {
            val minReady = (maskShownAtMs ?: nowMs) + minimumDisplayDurationMs
            val paintReady = if (isLaunchMode) nowMs + launchHostSettledPaintDelayMs else nowMs
            hostSettledReadyAtMs = maxOf(paintReady, minReady)
            return true
        }
        if (current is Mode.Reconfiguring) {
            if (!sizesMatch(settledSize, current.target)) return false
            latchedHostSettledSize = settledSize
            return true
        }
        if (observed == null) {
            latchedHostSettledSize = settledSize
            return true
        }
        return false
    }

    @Synchronized
    fun nextWakeMs(nowMs: Long = clockMs()): Long? {
        if (!isActive) return null
        val minReady = (maskShownAtMs ?: nowMs) + minimumDisplayDurationMs
        var earliest: Long? = null
        fun consider(candidate: Long?) {
            if (candidate != null && (earliest == null || candidate < earliest!!)) {
                earliest = candidate
            }
        }
        consider(watchdogDeadlineMs)
        consider(hostSettledReadyAtMs?.let { maxOf(it, minReady) })
        consider(stableDeadlineMs?.let { maxOf(it, minReady) })
        if (keyframeRetriesSent < maxLaunchKeyframeRetries) {
            consider(nextKeyframeRetryAtMs)
        }
        return earliest
    }

    @Synchronized
    fun pollDueActions(nowMs: Long = clockMs()): MaskPollResult {
        if (!isActive) return MaskPollResult(requestKeyframe = false, dismissRecord = null)
        val shownAt = maskShownAtMs ?: nowMs
        val minReady = shownAt + minimumDisplayDurationMs

        hostSettledReadyAtMs?.let { hs ->
            if (nowMs >= maxOf(hs, minReady)) {
                val record = buildRecord(MaskDismissReason.HOST_SETTLED, shownAt, nowMs)
                reset()
                return MaskPollResult(requestKeyframe = false, dismissRecord = record)
            }
        }

        stableDeadlineMs?.let { sd ->
            if (nowMs >= maxOf(sd, minReady)) {
                val reason = when (mode) {
                    is Mode.Reconfiguring -> MaskDismissReason.STABLE
                    is Mode.WindowLaunch -> MaskDismissReason.FIRST_FRAME
                    Mode.Idle -> MaskDismissReason.STABLE
                }
                val record = buildRecord(reason, shownAt, nowMs)
                reset()
                return MaskPollResult(requestKeyframe = false, dismissRecord = record)
            }
        }

        watchdogDeadlineMs?.let { wd ->
            if (nowMs >= wd) {
                val record = buildRecord(MaskDismissReason.WATCHDOG, shownAt, nowMs)
                reset()
                return MaskPollResult(requestKeyframe = false, dismissRecord = record)
            }
        }

        val current = mode
        if (current is Mode.WindowLaunch &&
            current.hostConfirmed &&
            totalQualifyingFrames == 0 &&
            keyframeRetriesSent < maxLaunchKeyframeRetries
        ) {
            val retryAt = nextKeyframeRetryAtMs
            if (retryAt != null && nowMs >= retryAt) {
                keyframeRetriesSent++
                nextKeyframeRetryAtMs = if (keyframeRetriesSent < maxLaunchKeyframeRetries) {
                    retryAt + launchKeyframeRetryIntervalMs
                } else {
                    null
                }
                return MaskPollResult(requestKeyframe = true, dismissRecord = null)
            }
        }

        return MaskPollResult(requestKeyframe = false, dismissRecord = null)
    }

    private fun sizesMatch(a: DisplaySize, b: DisplaySize): Boolean =
        abs(a.width - b.width) <= dimensionTolerancePx && abs(a.height - b.height) <= dimensionTolerancePx

    private fun buildRecord(reason: MaskDismissReason, shownAtMs: Long, nowMs: Long): MaskHideEvidenceRecord =
        MaskHideEvidenceRecord(
            frames = totalQualifyingFrames,
            elapsedMs = maxOf(0L, nowMs - shownAtMs),
            reason = reason,
            windowId = pendingSettleWindowId,
        )

    companion object {
        fun evenPixelSize(size: DisplaySize): DisplaySize = DisplaySize(
            width = maxOf(2, size.width and 1.inv()),
            height = maxOf(2, size.height and 1.inv()),
        )
    }
}
