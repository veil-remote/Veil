package com.veil.android.ui.session

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.dp
import com.veil.android.ui.theme.VeilColors

/** Kind of pointer click visual feedback emitted by touchscreen or trackpad gestures. */
@Immutable
enum class ClickFeedbackKind {
    LEFT_TAP,
    RIGHT_CLICK,
    LONG_PRESS,
}

/** Immutable snapshot of a single transient click-dot ripple positioned in normalized `[0, 1]` video coords. */
@Immutable
data class ClickFeedbackDot(
    val id: Long,
    val normalizedX: Float,
    val normalizedY: Float,
    val kind: ClickFeedbackKind,
    val createdAtNs: Long,
)

/** Computed draw-phase visual parameters for a single click-dot ripple at a given timestamp. */
@Immutable
data class ClickFeedbackSample(
    val coreRadiusDp: Float,
    val coreFillAlpha: Float,
    val coreStrokeAlpha: Float,
    val ringRadiusDp: Float,
    val ringAlpha: Float,
    val isAccent: Boolean,
)

/**
 * Lightweight zero-recomposition click-feedback ring/dot state mirroring iOS
 * `TrackpadTouchFeedbackOverlayView`. Only runs a frame loop while active dots exist and exposes
 * pure `sampleDot(...)` math for unit testing.
 */
class ClickFeedbackState(
    private val maxDots: Int = DEFAULT_MAX_DOTS,
    private val clockNs: () -> Long = { System.nanoTime() },
) {
    private val dots = ArrayList<ClickFeedbackDot>(maxDots.coerceAtLeast(1))
    private var nextId: Long = 1L

    var hasActive by mutableStateOf(false)
        private set

    var activeVersion by mutableIntStateOf(0)
        private set

    var frameTimeNs by mutableLongStateOf(0L)
        private set

    val hasActiveDots: Boolean
        get() = synchronized(dots) { dots.isNotEmpty() }

    fun emit(
        normalizedX: Float,
        normalizedY: Float,
        kind: ClickFeedbackKind,
        nowNs: Long = clockNs(),
    ) {
        val safeX = if (normalizedX.isFinite()) normalizedX.coerceIn(0f, 1f) else 0.5f
        val safeY = if (normalizedY.isFinite()) normalizedY.coerceIn(0f, 1f) else 0.5f
        synchronized(dots) {
            pruneExpiredLocked(nowNs)
            while (dots.size >= maxDots.coerceAtLeast(1)) {
                dots.removeAt(0)
            }
            dots.add(
                ClickFeedbackDot(
                    id = nextId++,
                    normalizedX = safeX,
                    normalizedY = safeY,
                    kind = kind,
                    createdAtNs = nowNs,
                ),
            )
        }
        frameTimeNs = nowNs
        hasActive = true
        activeVersion++
    }

    fun pruneExpired(nowNs: Long = clockNs()) {
        val (changed, nonEmpty) = synchronized(dots) {
            pruneExpiredLocked(nowNs) to dots.isNotEmpty()
        }
        if (hasActive != nonEmpty) hasActive = nonEmpty
        if (changed) {
            activeVersion++
        }
    }

    fun snapshotDots(): List<ClickFeedbackDot> = synchronized(dots) {
        if (dots.isEmpty()) emptyList() else ArrayList(dots)
    }

    fun onFrame(frameNs: Long) {
        frameTimeNs = frameNs
        val (changed, nonEmpty) = synchronized(dots) {
            pruneExpiredLocked(frameNs) to dots.isNotEmpty()
        }
        if (hasActive != nonEmpty) hasActive = nonEmpty
        if (changed) {
            activeVersion++
        }
    }

    fun clear() {
        val hadDots = synchronized(dots) {
            val nonEmpty = dots.isNotEmpty()
            dots.clear()
            nonEmpty
        }
        if (hasActive) hasActive = false
        if (hadDots) {
            activeVersion++
        }
    }

    private fun pruneExpiredLocked(nowNs: Long): Boolean {
        if (dots.isEmpty()) return false
        var removed = false
        var i = dots.lastIndex
        while (i >= 0) {
            val dot = dots[i]
            val elapsedNs = (nowNs - dot.createdAtNs).coerceAtLeast(0L)
            if (elapsedNs >= durationNsFor(dot.kind)) {
                dots.removeAt(i)
                removed = true
            }
            i--
        }
        return removed
    }

    companion object {
        const val DEFAULT_MAX_DOTS: Int = 12
        const val LEFT_TAP_DURATION_NS: Long = 320_000_000L
        const val RIGHT_CLICK_DURATION_NS: Long = 380_000_000L
        const val LONG_PRESS_DURATION_NS: Long = 340_000_000L

        fun durationNsFor(kind: ClickFeedbackKind): Long = when (kind) {
            ClickFeedbackKind.LEFT_TAP -> LEFT_TAP_DURATION_NS
            ClickFeedbackKind.RIGHT_CLICK -> RIGHT_CLICK_DURATION_NS
            ClickFeedbackKind.LONG_PRESS -> LONG_PRESS_DURATION_NS
        }

        /**
         * Samples radius/alpha curves for [dot] at [nowNs], or returns `null` if expired.
         * Uses smooth ease-out expansion so dots pop crisply and evaporate without visual clutter.
         */
        fun sampleDot(dot: ClickFeedbackDot, nowNs: Long): ClickFeedbackSample? {
            val durationNs = durationNsFor(dot.kind)
            val elapsedNs = nowNs - dot.createdAtNs
            if (elapsedNs < 0L || elapsedNs >= durationNs) return null
            val t = (elapsedNs.toFloat() / durationNs.toFloat()).coerceIn(0f, 1f)
            val inv = 1f - t
            val easeOut = 1f - inv * inv * inv
            val fade = inv * inv

            return when (dot.kind) {
                ClickFeedbackKind.LEFT_TAP -> ClickFeedbackSample(
                    coreRadiusDp = 6f + 7f * easeOut,
                    coreFillAlpha = 0.24f * fade,
                    coreStrokeAlpha = 0.68f * fade,
                    ringRadiusDp = 9f + 19f * easeOut,
                    ringAlpha = 0.34f * fade,
                    isAccent = false,
                )
                ClickFeedbackKind.RIGHT_CLICK -> ClickFeedbackSample(
                    coreRadiusDp = 7f + 8f * easeOut,
                    coreFillAlpha = 0.26f * fade,
                    coreStrokeAlpha = 0.88f * fade,
                    ringRadiusDp = 11f + 24f * easeOut,
                    ringAlpha = 0.56f * fade,
                    isAccent = true,
                )
                ClickFeedbackKind.LONG_PRESS -> ClickFeedbackSample(
                    coreRadiusDp = 8f + 10f * easeOut,
                    coreFillAlpha = 0.20f * fade,
                    coreStrokeAlpha = 0.72f * fade,
                    ringRadiusDp = 12f + 21f * easeOut,
                    ringAlpha = 0.42f * fade,
                    isAccent = true,
                )
            }
        }
    }
}

/**
 * Non-intercepting draw-only click ripple overlay mounted above [SessionInputCanvas].
 * Drives `withFrameNanos` strictly while at least one dot is active and reads dot state strictly
 * inside `drawBehind` so zero Compose recompositions occur during animation.
 */
@Composable
fun ClickFeedbackOverlay(
    state: ClickFeedbackState,
    videoRect: Size,
    videoOrigin: Offset,
    imeOffsetYProvider: () -> Float = { 0f },
    activeVideoRectProvider: () -> VideoRectPx = {
        VideoRectPx(videoOrigin.x, videoOrigin.y + imeOffsetYProvider(), videoRect.width, videoRect.height)
    },
    modifier: Modifier = Modifier,
) {
    val hasActive = state.hasActive
    LaunchedEffect(hasActive) {
        if (!hasActive) return@LaunchedEffect
        while (state.hasActiveDots) {
            withFrameNanos { frameNs ->
                state.onFrame(frameNs)
            }
        }
    }

    Box(
        modifier = modifier.drawBehind {
            val nowNs = state.frameTimeNs
            // Read activeVersion inside draw scope so newly emitted dots trigger redraw only.
            val _v = state.activeVersion
            val dots = state.snapshotDots()
            if (dots.isEmpty()) return@drawBehind
            val activeRect = activeVideoRectProvider()
            val rectW = activeRect.width.coerceAtLeast(1f)
            val rectH = activeRect.height.coerceAtLeast(1f)
            val coreStrokePx = 1.25.dp.toPx()
            val ringStrokePx = 1.5.dp.toPx()

            for (dot in dots) {
                val sample = ClickFeedbackState.sampleDot(dot, nowNs) ?: continue
                val cx = activeRect.left + dot.normalizedX * rectW
                val cy = activeRect.top + dot.normalizedY * rectH
                val center = Offset(cx, cy)
                val baseColor = if (sample.isAccent) VeilColors.ActiveBlue else Color.White

                val coreRadiusPx = sample.coreRadiusDp.dp.toPx()
                val ringRadiusPx = sample.ringRadiusDp.dp.toPx()

                if (sample.ringAlpha > 0.005f) {
                    drawCircle(
                        color = baseColor.copy(alpha = sample.ringAlpha),
                        radius = ringRadiusPx,
                        center = center,
                        style = Stroke(width = ringStrokePx),
                    )
                }
                if (sample.coreFillAlpha > 0.005f) {
                    drawCircle(
                        color = baseColor.copy(alpha = sample.coreFillAlpha),
                        radius = coreRadiusPx,
                        center = center,
                    )
                }
                if (sample.coreStrokeAlpha > 0.005f) {
                    drawCircle(
                        color = baseColor.copy(alpha = sample.coreStrokeAlpha),
                        radius = coreRadiusPx,
                        center = center,
                        style = Stroke(width = coreStrokePx),
                    )
                }
            }
        },
    )
}
