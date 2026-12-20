package com.veil.android.ui.session

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import com.veil.android.storage.InputMode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.max

/**
 * Immutable transform representing local viewport zoom/pan on `FULL_DESKTOP` (`TextureView` only).
 * Mirrors `Modifier.graphicsLayer { scaleX = scale; scaleY = scale; translationX = panX; translationY = panY }`
 * around the center of the unscaled fitted video rectangle inside the clipped `usableViewport`.
 */
@Immutable
data class ViewportZoomTransform(
    val scale: Float = ViewportZoomMath.MIN_SCALE,
    val panX: Float = 0f,
    val panY: Float = 0f,
) {
    val isZoomed: Boolean
        get() = scale > ViewportZoomMath.ZOOMED_THRESHOLD

    val isIdentity: Boolean
        get() = abs(scale - ViewportZoomMath.MIN_SCALE) < 0.001f &&
            abs(panX) < 0.5f &&
            abs(panY) < 0.5f

    fun badgeText(): String = String.format("%.1f×", scale)

    companion object {
        val IDENTITY = ViewportZoomTransform()
    }
}

enum class TwoFingerRoute {
    UNDECIDED,
    REMOTE_PINCH,
    REMOTE_SCROLL,
    LOCAL_ZOOM,
    LOCAL_PAN,
}

object TwoFingerGestureClassifier {
    /**
     * Classifies a two-finger gesture once either midpoint drift exceeds [tapSlopPx] OR finger
     * separation delta exceeds [pinchSlopPx] (fixing the symmetric in-place pinch bug).
     */
    fun classify(
        panDistPx: Double,
        distDeltaPx: Double,
        scaleRatio: Double,
        tapSlopPx: Double,
        pinchSlopPx: Double,
        localViewportZoomEnabled: Boolean,
        isViewportZoomed: Boolean,
        inputMode: InputMode,
    ): TwoFingerRoute {
        val unlocked = panDistPx > tapSlopPx || abs(distDeltaPx) > pinchSlopPx
        if (!unlocked) return TwoFingerRoute.UNDECIDED

        val isPinchIntent = abs(distDeltaPx) > pinchSlopPx ||
            abs(scaleRatio - 1.0) > ViewportZoomMath.PINCH_RATIO_THRESHOLD
        return when {
            !localViewportZoomEnabled -> {
                if (isPinchIntent) TwoFingerRoute.REMOTE_PINCH else TwoFingerRoute.REMOTE_SCROLL
            }
            isPinchIntent -> TwoFingerRoute.LOCAL_ZOOM
            inputMode == InputMode.TOUCHSCREEN && isViewportZoomed -> TwoFingerRoute.LOCAL_PAN
            else -> TwoFingerRoute.REMOTE_SCROLL
        }
    }

    /** Allows a slightly drifting pinch gesture to promote from `LOCAL_PAN`/`REMOTE_SCROLL` into `LOCAL_ZOOM`. */
    fun shouldPromoteToLocalZoom(
        currentRoute: TwoFingerRoute,
        localViewportZoomEnabled: Boolean,
        distDeltaPx: Double,
        pinchSlopPx: Double,
    ): Boolean {
        if (!localViewportZoomEnabled) return false
        if (currentRoute != TwoFingerRoute.LOCAL_PAN && currentRoute != TwoFingerRoute.REMOTE_SCROLL) return false
        return abs(distDeltaPx) > pinchSlopPx * 1.35
    }
}

object ViewportZoomMath {
    const val MIN_SCALE = 1.0f
    const val MAX_SCALE = 4.0f
    const val ZOOMED_THRESHOLD = 1.02f
    const val SNAP_BACK_THRESHOLD = 1.04f
    const val PINCH_SLOP_DP = 11f
    const val PINCH_RATIO_THRESHOLD = 0.06
    const val POST_MULTI_FINGER_SUPPRESS_MS = 150L
    const val TRACKPAD_EDGE_BAND_FRACTION = 0.14f

    /**
     * Clamps `(panX, panY)` so the scaled frame covers the clipped [viewport] along any axis where
     * scaled video exceeds viewport size, and centers at `0f` when smaller than the viewport.
     */
    fun clampPan(
        scale: Float,
        panX: Float,
        panY: Float,
        baseRect: VideoRectPx,
        viewport: UsableViewport,
    ): Pair<Float, Float> {
        val safeScale = scale.coerceIn(MIN_SCALE, MAX_SCALE)
        val scaledW = baseRect.width * safeScale
        val scaledH = baseRect.height * safeScale
        val maxPanX = max(0f, (scaledW - viewport.widthPx) * 0.5f)
        val maxPanY = max(0f, (scaledH - viewport.heightPx) * 0.5f)
        val cx = if (panX.isFinite()) panX.coerceIn(-maxPanX, maxPanX) else 0f
        val cy = if (panY.isFinite()) panY.coerceIn(-maxPanY, maxPanY) else 0f
        return cx to cy
    }

    /** Returns the transformed screen-space video rect matching `graphicsLayer` (`TransformOrigin.Center`). */
    fun computeActiveVideoRect(
        baseRect: VideoRectPx,
        transform: ViewportZoomTransform,
        imeOffsetY: Float = 0f,
    ): VideoRectPx {
        val centerX = baseRect.left + baseRect.width * 0.5f + transform.panX
        val centerY = baseRect.top + baseRect.height * 0.5f + transform.panY + imeOffsetY
        val w = baseRect.width * transform.scale
        val h = baseRect.height * transform.scale
        return VideoRectPx(
            left = centerX - w * 0.5f,
            top = centerY - h * 0.5f,
            width = w,
            height = h,
        )
    }

    /**
     * Anchors scaling around [prevCentroid] while translating by `(newCentroid - prevCentroid)` so
     * users can zoom and pan simultaneously with two fingers while keeping the touched pixel locked.
     */
    fun applyPinchAndPan(
        prev: ViewportZoomTransform,
        baseRect: VideoRectPx,
        viewport: UsableViewport,
        prevCentroid: Offset,
        newCentroid: Offset,
        scaleFactor: Float,
        imeOffsetY: Float = 0f,
    ): ViewportZoomTransform {
        if (!scaleFactor.isFinite() || scaleFactor <= 0f) return prev
        val nextScale = (prev.scale * scaleFactor).coerceIn(MIN_SCALE, MAX_SCALE)
        val baseCenterX = baseRect.left + baseRect.width * 0.5f
        val baseCenterY = baseRect.top + baseRect.height * 0.5f + imeOffsetY
        val uX = prevCentroid.x - (baseCenterX + prev.panX)
        val uY = prevCentroid.y - (baseCenterY + prev.panY)
        val ratio = nextScale / prev.scale.coerceAtLeast(0.001f)
        val rawPanX = newCentroid.x - baseCenterX - uX * ratio
        val rawPanY = newCentroid.y - baseCenterY - uY * ratio
        val (clampedX, clampedY) = clampPan(nextScale, rawPanX, rawPanY, baseRect, viewport)
        return ViewportZoomTransform(scale = nextScale, panX = clampedX, panY = clampedY)
    }

    /** Pans a zoomed viewport by `(deltaX, deltaY)` in screen pixels and clamps strictly to bounds. */
    fun applyPan(
        prev: ViewportZoomTransform,
        baseRect: VideoRectPx,
        viewport: UsableViewport,
        deltaX: Float,
        deltaY: Float,
    ): ViewportZoomTransform {
        if (prev.scale <= MIN_SCALE + 0.001f) return ViewportZoomTransform.IDENTITY
        val (cx, cy) = clampPan(prev.scale, prev.panX + deltaX, prev.panY + deltaY, baseRect, viewport)
        return prev.copy(panX = cx, panY = cy)
    }

    /**
     * Trackpad mode convenience: while zoomed in, when the virtual Mac cursor moves into the inner
     * 14% edge band of [viewport], smoothly pan the viewport just enough to keep the cursor visible.
     */
    fun applyTrackpadEdgeAutoPan(
        prev: ViewportZoomTransform,
        baseRect: VideoRectPx,
        viewport: UsableViewport,
        cursorNorm: Offset,
        imeOffsetY: Float = 0f,
    ): ViewportZoomTransform {
        if (!prev.isZoomed) return prev
        val active = computeActiveVideoRect(baseRect, prev, imeOffsetY)
        val sx = active.left + cursorNorm.x.coerceIn(0f, 1f) * active.width
        val sy = active.top + cursorNorm.y.coerceIn(0f, 1f) * active.height
        val bandX = viewport.widthPx * TRACKPAD_EDGE_BAND_FRACTION
        val bandY = viewport.heightPx * TRACKPAD_EDGE_BAND_FRACTION
        val safeLeft = viewport.leftPx + bandX
        val safeRight = viewport.rightPx - bandX
        val safeTop = viewport.topPx + bandY + imeOffsetY
        val safeBottom = viewport.bottomPx - bandY + imeOffsetY

        var dx = 0f
        var dy = 0f
        if (sx < safeLeft) dx = safeLeft - sx
        else if (sx > safeRight) dx = safeRight - sx
        if (sy < safeTop) dy = safeTop - sy
        else if (sy > safeBottom) dy = safeBottom - sy

        if (abs(dx) < 0.1f && abs(dy) < 0.1f) return prev
        val (cx, cy) = clampPan(prev.scale, prev.panX + dx, prev.panY + dy, baseRect, viewport)
        return if (abs(cx - prev.panX) < 0.1f && abs(cy - prev.panY) < 0.1f) {
            prev
        } else {
            prev.copy(panX = cx, panY = cy)
        }
    }
}

/**
 * Mutable 120Hz zero-recomposition state holder for local viewport zoom.
 * Read `scale`, `panX`, `panY` strictly inside `Modifier.graphicsLayer`, `drawBehind`, or input lambdas.
 */
@Stable
class ViewportZoomController {
    var scale by mutableFloatStateOf(ViewportZoomMath.MIN_SCALE)
        private set
    var panX by mutableFloatStateOf(0f)
        private set
    var panY by mutableFloatStateOf(0f)
        private set

    private var snapJob: Job? = null

    val transform: ViewportZoomTransform
        get() = ViewportZoomTransform(scale = scale, panX = panX, panY = panY)

    val isZoomed: Boolean
        get() = scale > ViewportZoomMath.ZOOMED_THRESHOLD

    fun currentActiveRect(baseRect: VideoRectPx, imeOffsetY: Float = 0f): VideoRectPx =
        ViewportZoomMath.computeActiveVideoRect(baseRect, transform, imeOffsetY)

    fun applyPinchAndPan(
        baseRect: VideoRectPx,
        viewport: UsableViewport,
        prevCentroid: Offset,
        newCentroid: Offset,
        scaleFactor: Float,
        imeOffsetY: Float = 0f,
    ) {
        snapJob?.cancel()
        snapJob = null
        val next = ViewportZoomMath.applyPinchAndPan(
            prev = transform,
            baseRect = baseRect,
            viewport = viewport,
            prevCentroid = prevCentroid,
            newCentroid = newCentroid,
            scaleFactor = scaleFactor,
            imeOffsetY = imeOffsetY,
        )
        scale = next.scale
        panX = next.panX
        panY = next.panY
    }

    fun applyPan(
        baseRect: VideoRectPx,
        viewport: UsableViewport,
        deltaX: Float,
        deltaY: Float,
    ) {
        snapJob?.cancel()
        snapJob = null
        val next = ViewportZoomMath.applyPan(transform, baseRect, viewport, deltaX, deltaY)
        panX = next.panX
        panY = next.panY
    }

    fun applyTrackpadEdgeFollow(
        baseRect: VideoRectPx,
        viewport: UsableViewport,
        cursorNorm: Offset,
        imeOffsetY: Float = 0f,
    ) {
        if (snapJob?.isActive == true || !isZoomed) return
        val next = ViewportZoomMath.applyTrackpadEdgeAutoPan(transform, baseRect, viewport, cursorNorm, imeOffsetY)
        panX = next.panX
        panY = next.panY
    }

    fun onGestureEnd(scope: CoroutineScope) {
        if (scale <= ViewportZoomMath.SNAP_BACK_THRESHOLD) {
            animateReset(scope)
        }
    }

    fun animateReset(scope: CoroutineScope) {
        snapJob?.cancel()
        val startScale = scale
        val startPanX = panX
        val startPanY = panY
        if (abs(startScale - 1f) < 0.001f && abs(startPanX) < 0.5f && abs(startPanY) < 0.5f) {
            resetImmediate()
            return
        }
        val anim = Animatable(0f)
        snapJob = scope.launch {
            anim.animateTo(
                targetValue = 1f,
                animationSpec = spring(
                    dampingRatio = Spring.DampingRatioNoBouncy,
                    stiffness = Spring.StiffnessMedium,
                ),
            ) {
                val t = value
                scale = startScale + (1f - startScale) * t
                panX = startPanX * (1f - t)
                panY = startPanY * (1f - t)
            }
            resetImmediate()
        }
    }

    fun resetImmediate() {
        snapJob?.cancel()
        snapJob = null
        scale = ViewportZoomMath.MIN_SCALE
        panX = 0f
        panY = 0f
    }
}
