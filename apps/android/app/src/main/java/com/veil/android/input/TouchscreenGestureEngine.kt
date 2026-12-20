package com.veil.android.input

import com.veil.protocol.MagnifyPhase
import com.veil.protocol.PointerButtons
import com.veil.protocol.ScrollGesturePhase
import kotlin.math.abs
import kotlin.math.hypot

/**
 * 1:1 port of iOS `TouchscreenGestureStateMachine`:
 * - Direct tap with 350ms double/triple-click coordinate stabilization (`<= 0.06` tolerance)
 * - 0.5s long press: stationary release emits right-click (`30ms`), moving past threshold smoothly transitions to left-button drag (with 18dp edge-resize snap)
 * - Two-finger inertial scroll and two-finger pinch forwarded as native `.magnify`
 */
class TouchscreenGestureEngine {
    sealed interface State {
        data object Idle : State
        data class Dragging(val isEdgeResize: Boolean, val current: Point2D) : State
        data class LongPressArmed(val origin: Point2D, val isEdgeResize: Boolean) : State
        data class Scrolling(val anchor: Point2D, val hasMoved: Boolean) : State
        data class ScrollMomentum(val anchor: Point2D) : State
        data class Pinching(val anchor: Point2D) : State
    }

    enum class RecognizedTapKind {
        SINGLE,
        DOUBLE,
        TRIPLE,
    }

    private data class TapRecord(val point: Point2D, val timeSec: Double, val count: Int)

    var state: State = State.Idle
        private set
    var lastTapKind: RecognizedTapKind? = null
        private set

    var isNaturalScrolling: Boolean = true
    var doubleTapWindowSec: Double = 0.35
    var doubleTapNormalizedTolerance: Double = 0.06
    var edgeResizeInsetDp: Double = 18.0
    var longPressDragThresholdDp: Double = 10.0
    var longPressDragThresholdNormalized: Double = 0.025
    var momentumVelocityThreshold: Double = 80.0
    var pinchDeadzone: Double = 0.01
    var maxMagnifyDelta: Double = 0.5

    private var lastTap: TapRecord? = null
    private var lastScrollTranslation: Point2D = Point2D.ZERO
    private var lastPinchScale: Double = 1.0
    private var pinchActivated: Boolean = false

    fun catchMomentumIfNeeded(): List<GestureAction> {
        val current = state as? State.ScrollMomentum ?: return emptyList()
        state = State.Idle
        return listOf(
            GestureAction.Scroll(current.anchor.x, current.anchor.y, 0.0, 0.0, ScrollGesturePhase.MOMENTUM_ENDED),
        )
    }

    fun handleTap(normalizedPoint: Point2D, timestampSec: Double): List<GestureAction> {
        val actions = catchMomentumIfNeeded().toMutableList()
        val point = clamp(normalizedPoint)
        val prev = lastTap
        val target: Point2D
        val nextCount: Int
        if (prev != null &&
            timestampSec - prev.timeSec <= doubleTapWindowSec &&
            hypot(point.x - prev.point.x, point.y - prev.point.y) <= doubleTapNormalizedTolerance
        ) {
            target = prev.point
            nextCount = if (prev.count >= 3) 1 else prev.count + 1
        } else {
            target = point
            nextCount = 1
        }
        lastTap = TapRecord(target, timestampSec, nextCount)
        lastTapKind = when (nextCount) {
            2 -> RecognizedTapKind.DOUBLE
            3 -> RecognizedTapKind.TRIPLE
            else -> RecognizedTapKind.SINGLE
        }
        actions.add(GestureAction.Pointer(target.x, target.y, PointerButtons.NONE))
        actions.add(GestureAction.Pointer(target.x, target.y, PointerButtons.LEFT))
        actions.add(GestureAction.DelayedPointerRelease(target.x, target.y, 25))
        actions.add(GestureAction.CursorVisual(target, CursorVisualStyle.TOUCH_TAP, true))
        return actions
    }

    fun handleExplicitDoubleTap(normalizedPoint: Point2D): List<GestureAction> {
        val actions = catchMomentumIfNeeded().toMutableList()
        val point = clamp(normalizedPoint)
        lastTap = null
        lastTapKind = RecognizedTapKind.DOUBLE
        actions.add(GestureAction.Pointer(point.x, point.y, PointerButtons.NONE))
        actions.add(GestureAction.Pointer(point.x, point.y, PointerButtons.LEFT))
        actions.add(GestureAction.Pointer(point.x, point.y, PointerButtons.NONE))
        actions.add(GestureAction.Pointer(point.x, point.y, PointerButtons.LEFT))
        actions.add(GestureAction.DelayedPointerRelease(point.x, point.y, 25))
        actions.add(GestureAction.CursorVisual(point, CursorVisualStyle.TOUCH_TAP, true))
        return actions
    }

    fun handleLongPress(phase: GesturePhase, normalizedPoint: Point2D): List<GestureAction> =
        processLongPress(phase, clamp(normalizedPoint), isEdge = false, dpDistance = null)

    fun handleLongPress(
        phase: GesturePhase,
        viewPointDp: Point2D,
        videoRectDp: Rect2D,
    ): List<GestureAction> {
        val (point, isEdge) = normalizedPoint(
            viewPointDp,
            videoRectDp,
            snapEdgeInset = if (phase == GesturePhase.BEGAN) edgeResizeInsetDp else null,
        )
        val armed = state as? State.LongPressArmed
        val dpDistance = armed?.let {
            hypot((point.x - it.origin.x) * videoRectDp.width, (point.y - it.origin.y) * videoRectDp.height)
        }
        return processLongPress(phase, point, isEdge, dpDistance)
    }

    private fun processLongPress(
        phase: GesturePhase,
        point: Point2D,
        isEdge: Boolean,
        dpDistance: Double?,
    ): List<GestureAction> {
        return when (phase) {
        GesturePhase.BEGAN -> {
            val actions = catchMomentumIfNeeded().toMutableList()
            lastTap = null
            state = State.LongPressArmed(origin = point, isEdgeResize = isEdge)
            actions.add(GestureAction.Haptic(HapticStyle.LIGHT))
            actions.add(GestureAction.CursorVisual(point, CursorVisualStyle.TOUCH_LONG_PRESS, true))
            actions
        }
        GesturePhase.CHANGED -> when (val current = state) {
            is State.LongPressArmed -> {
                val normDist = hypot(point.x - current.origin.x, point.y - current.origin.y)
                val moved = if (dpDistance != null) {
                    dpDistance >= longPressDragThresholdDp || normDist >= longPressDragThresholdNormalized
                } else {
                    normDist >= longPressDragThresholdNormalized
                }
                if (!moved) return emptyList()
                state = State.Dragging(current.isEdgeResize, point)
                listOf(
                    GestureAction.Haptic(HapticStyle.MEDIUM),
                    GestureAction.Pointer(current.origin.x, current.origin.y, PointerButtons.NONE),
                    GestureAction.Pointer(current.origin.x, current.origin.y, PointerButtons.LEFT),
                    GestureAction.Pointer(point.x, point.y, PointerButtons.LEFT),
                    GestureAction.CursorVisual(point, CursorVisualStyle.TOUCH_DRAG, true),
                )
            }
            is State.Dragging -> {
                state = State.Dragging(current.isEdgeResize, point)
                listOf(
                    GestureAction.Pointer(point.x, point.y, PointerButtons.LEFT),
                    GestureAction.CursorVisual(point, CursorVisualStyle.TOUCH_DRAG, true),
                )
            }
            else -> emptyList()
        }
        GesturePhase.ENDED -> when (val current = state) {
            is State.LongPressArmed -> {
                state = State.Idle
                listOf(
                    GestureAction.Haptic(HapticStyle.MEDIUM),
                    GestureAction.Pointer(current.origin.x, current.origin.y, PointerButtons.NONE),
                    GestureAction.Pointer(current.origin.x, current.origin.y, PointerButtons.RIGHT),
                    GestureAction.DelayedPointerRelease(current.origin.x, current.origin.y, 30),
                    GestureAction.CursorVisual(current.origin, CursorVisualStyle.HIDDEN, false),
                )
            }
            is State.Dragging -> {
                state = State.Idle
                listOf(
                    GestureAction.Pointer(point.x, point.y, PointerButtons.NONE),
                    GestureAction.CursorVisual(point, CursorVisualStyle.HIDDEN, false),
                )
            }
            else -> listOf(GestureAction.CursorVisual(point, CursorVisualStyle.HIDDEN, false))
        }
        GesturePhase.CANCELLED -> when (val current = state) {
            is State.Dragging -> {
                state = State.Idle
                listOf(
                    GestureAction.Pointer(current.current.x, current.current.y, PointerButtons.NONE),
                    GestureAction.CursorVisual(current.current, CursorVisualStyle.HIDDEN, false),
                )
            }
            is State.LongPressArmed -> {
                state = State.Idle
                listOf(GestureAction.CursorVisual(current.origin, CursorVisualStyle.HIDDEN, false))
            }
            else -> listOf(GestureAction.CursorVisual(point, CursorVisualStyle.HIDDEN, false))
        }
    }
    }

    fun handleDrag(phase: GesturePhase, viewPointDp: Point2D, videoRectDp: Rect2D): List<GestureAction> =
        when (phase) {
            GesturePhase.BEGAN -> {
                val actions = catchMomentumIfNeeded().toMutableList()
                lastTap = null
                val (norm, isEdge) = normalizedPoint(viewPointDp, videoRectDp, edgeResizeInsetDp)
                state = State.Dragging(isEdge, norm)
                actions.add(GestureAction.Pointer(norm.x, norm.y, PointerButtons.NONE))
                actions.add(GestureAction.Pointer(norm.x, norm.y, PointerButtons.LEFT))
                actions.add(GestureAction.CursorVisual(norm, CursorVisualStyle.TOUCH_DRAG, true))
                actions
            }
            GesturePhase.CHANGED -> {
                val (norm, _) = normalizedPoint(viewPointDp, videoRectDp, null)
                val existingEdge = (state as? State.Dragging)?.isEdgeResize ?: false
                state = State.Dragging(existingEdge, norm)
                listOf(
                    GestureAction.Pointer(norm.x, norm.y, PointerButtons.LEFT),
                    GestureAction.CursorVisual(norm, CursorVisualStyle.TOUCH_DRAG, true),
                )
            }
            GesturePhase.ENDED, GesturePhase.CANCELLED -> {
                val (norm, _) = normalizedPoint(viewPointDp, videoRectDp, null)
                state = State.Idle
                listOf(
                    GestureAction.Pointer(norm.x, norm.y, PointerButtons.NONE),
                    GestureAction.CursorVisual(norm, CursorVisualStyle.HIDDEN, false),
                )
            }
        }

    fun handleScroll(
        phase: GesturePhase,
        anchorNormalized: Point2D,
        translationDp: Point2D,
        velocityDp: Point2D,
        viewportSizeDp: Size2D,
    ): List<GestureAction> {
        if (state is State.Pinching) return emptyList()
        val anchor = clamp(anchorNormalized)
        val width = maxOf(1.0, viewportSizeDp.width)
        val height = maxOf(1.0, viewportSizeDp.height)
        return when (phase) {
            GesturePhase.BEGAN -> {
                val actions = catchMomentumIfNeeded().toMutableList()
                lastScrollTranslation = translationDp
                state = State.Scrolling(anchor, hasMoved = false)
                actions.add(GestureAction.Scroll(anchor.x, anchor.y, 0.0, 0.0, ScrollGesturePhase.BEGAN))
                actions
            }
            GesturePhase.CHANGED -> {
                val sign = if (isNaturalScrolling) 1.0 else -1.0
                val dx = ((translationDp.x - lastScrollTranslation.x) / width) * sign
                val dy = ((translationDp.y - lastScrollTranslation.y) / height) * sign
                lastScrollTranslation = translationDp
                if (dx == 0.0 && dy == 0.0) return emptyList()
                state = State.Scrolling(anchor, hasMoved = true)
                listOf(GestureAction.Scroll(anchor.x, anchor.y, dx, dy, ScrollGesturePhase.CHANGED))
            }
            GesturePhase.ENDED -> {
                val sign = if (isNaturalScrolling) 1.0 else -1.0
                val actions = mutableListOf<GestureAction>(
                    GestureAction.Scroll(anchor.x, anchor.y, 0.0, 0.0, ScrollGesturePhase.ENDED),
                )
                if (hypot(velocityDp.x, velocityDp.y) > momentumVelocityThreshold) {
                    actions.add(
                        GestureAction.Scroll(
                            anchor.x,
                            anchor.y,
                            (velocityDp.x / width) * sign,
                            (velocityDp.y / height) * sign,
                            ScrollGesturePhase.MOMENTUM_BEGAN,
                        ),
                    )
                    state = State.ScrollMomentum(anchor)
                } else {
                    state = State.Idle
                }
                lastScrollTranslation = Point2D.ZERO
                actions
            }
            GesturePhase.CANCELLED -> {
                lastScrollTranslation = Point2D.ZERO
                state = State.Idle
                listOf(GestureAction.Scroll(anchor.x, anchor.y, 0.0, 0.0, ScrollGesturePhase.ENDED))
            }
        }
    }

    fun handlePinch(
        phase: GesturePhase,
        anchorNormalized: Point2D,
        scale: Double,
    ): List<GestureAction> {
        val anchor = clamp(anchorNormalized)
        return when (phase) {
            GesturePhase.BEGAN -> {
                val actions = catchMomentumIfNeeded().toMutableList()
                (state as? State.Scrolling)?.let { scrollState ->
                    actions.add(GestureAction.Scroll(scrollState.anchor.x, scrollState.anchor.y, 0.0, 0.0, ScrollGesturePhase.ENDED))
                    lastScrollTranslation = Point2D.ZERO
                }
                lastPinchScale = if (scale.isFinite() && scale > 0.001) scale else 1.0
                pinchActivated = false
                state = State.Pinching(anchor)
                actions.add(GestureAction.Magnify(anchor.x, anchor.y, 0.0, MagnifyPhase.BEGAN))
                actions
            }
            GesturePhase.CHANGED -> {
                if (!scale.isFinite() || scale <= 0.001) return emptyList()
                if (!pinchActivated && abs(scale - 1.0) < pinchDeadzone) return emptyList()
                pinchActivated = true
                val rawDelta = (scale / maxOf(0.001, lastPinchScale)) - 1.0
                lastPinchScale = scale
                val clamped = rawDelta.coerceIn(-maxMagnifyDelta, maxMagnifyDelta)
                state = State.Pinching(anchor)
                if (clamped == 0.0) return emptyList()
                listOf(GestureAction.Magnify(anchor.x, anchor.y, clamped, MagnifyPhase.CHANGED))
            }
            GesturePhase.ENDED, GesturePhase.CANCELLED -> {
                lastPinchScale = 1.0
                pinchActivated = false
                state = State.Idle
                listOf(GestureAction.Magnify(anchor.x, anchor.y, 0.0, MagnifyPhase.ENDED))
            }
        }
    }

    fun reset(): List<GestureAction> {
        val actions = when (val current = state) {
            is State.Dragging -> listOf(
                GestureAction.Pointer(current.current.x, current.current.y, PointerButtons.NONE),
                GestureAction.CursorVisual(current.current, CursorVisualStyle.HIDDEN, false),
            )
            is State.LongPressArmed -> listOf(
                GestureAction.CursorVisual(current.origin, CursorVisualStyle.HIDDEN, false),
            )
            is State.Scrolling -> listOf(
                GestureAction.Scroll(current.anchor.x, current.anchor.y, 0.0, 0.0, ScrollGesturePhase.ENDED),
            )
            is State.ScrollMomentum -> listOf(
                GestureAction.Scroll(current.anchor.x, current.anchor.y, 0.0, 0.0, ScrollGesturePhase.MOMENTUM_ENDED),
            )
            is State.Pinching -> listOf(
                GestureAction.Magnify(current.anchor.x, current.anchor.y, 0.0, MagnifyPhase.ENDED),
            )
            State.Idle -> emptyList()
        }
        lastTap = null
        lastScrollTranslation = Point2D.ZERO
        lastPinchScale = 1.0
        pinchActivated = false
        state = State.Idle
        return actions
    }

    private fun clamp(point: Point2D): Point2D =
        Point2D(point.x.coerceIn(0.0, 1.0), point.y.coerceIn(0.0, 1.0))

    private fun normalizedPoint(
        viewPoint: Point2D,
        videoRect: Rect2D,
        snapEdgeInset: Double?,
    ): Pair<Point2D, Boolean> {
        val width = maxOf(1.0, videoRect.width)
        val height = maxOf(1.0, videoRect.height)
        var nx = ((viewPoint.x - videoRect.left) / width).coerceIn(0.0, 1.0)
        var ny = ((viewPoint.y - videoRect.top) / height).coerceIn(0.0, 1.0)
        var isEdge = false
        if (snapEdgeInset != null) {
            val leftDist = viewPoint.x - videoRect.left
            val rightDist = videoRect.right - viewPoint.x
            val topDist = viewPoint.y - videoRect.top
            val bottomDist = videoRect.bottom - viewPoint.y
            val borderX = minOf(0.02, 2.0 / width)
            val borderY = minOf(0.02, 2.0 / height)

            if (leftDist in -snapEdgeInset..snapEdgeInset) {
                nx = borderX
                isEdge = true
            } else if (rightDist in -snapEdgeInset..snapEdgeInset) {
                nx = 1.0 - borderX
                isEdge = true
            }
            if (topDist in -snapEdgeInset..snapEdgeInset) {
                ny = borderY
                isEdge = true
            } else if (bottomDist in -snapEdgeInset..snapEdgeInset) {
                ny = 1.0 - borderY
                isEdge = true
            }
        }
        return Point2D(nx, ny) to isEdge
    }

    /**
     * Routes a single-finger pan in Touchscreen mode to trackpad-style smooth scroll
     * (matching iOS `SessionCanvasViewController.handleOneFingerPan`), never left-button drag.
     * Text selection / window dragging uses 0.5s long-press + move via [handleLongPress].
     */
    fun routeSingleFingerPan(
        phase: GesturePhase,
        anchorNormalized: Point2D,
        translationDp: Point2D,
        velocityDp: Point2D,
        viewportSizeDp: Size2D,
    ): List<GestureAction> = handleScroll(
        phase = phase,
        anchorNormalized = anchorNormalized,
        translationDp = translationDp,
        velocityDp = velocityDp,
        viewportSizeDp = viewportSizeDp,
    )
}
