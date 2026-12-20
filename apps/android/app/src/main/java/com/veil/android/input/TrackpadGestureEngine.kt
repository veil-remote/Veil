package com.veil.android.input

import com.veil.protocol.MagnifyPhase
import com.veil.protocol.PointerButtons
import com.veil.protocol.ScrollGesturePhase
import com.veil.protocol.X11Keysyms
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.hypot

/**
 * 1:1 port of iOS `TrackpadGestureStateMachine`:
 * - C1-continuous monotone cubic Hermite macOS IOHID acceleration curve (`1.15 -> 1.22 -> 2.55 -> 4.75`)
 * - Asymmetric EMA speed-only smoothing (`alpha_up = 0.32`, `alpha_down = 0.45`), zero-lag displacement
 * - Isotropic `1600x900` reference desktop diagonal ensuring exact 1:1 circularity on any aspect ratio
 * - Tap/double/triple click, two-finger right-click, two-finger natural scroll + momentum,
 *   pinch-to-magnify, Smart Zoom, rotation (`⌘R`/`⌘L`), long-press drag, three-finger drag, four-finger gestures.
 */
class TrackpadGestureEngine {
    enum class State {
        IDLE,
        MOVING_POINTER,
        LONG_PRESS_DRAGGING,
        THREE_FINGER_DRAGGING,
        SCROLLING,
        SCROLL_MOMENTUM,
        MAGNIFYING,
        ROTATING,
        FOUR_FINGER_GESTURE,
    }

    enum class RecognizedTapKind {
        SINGLE,
        DOUBLE,
        TRIPLE,
    }

    enum class FourFingerGestureKind {
        MISSION_CONTROL,
        APP_EXPOSE,
        SPACE_NEXT,
        SPACE_PREVIOUS,
        SHOW_DESKTOP,
        RESTORE_DESKTOP,
    }

    var state: State = State.IDLE
        private set
    var targetCursor: Point2D = Point2D(0.5, 0.5)
        private set
    var smoothedCursor: Point2D = Point2D(0.5, 0.5)
        private set
    var currentFilteredSpeed: Double = 0.0
        private set
    var isHoveringContent: Boolean = true
        private set
    var isPointerHiddenByUser: Boolean = false
        private set
    var lastTapKind: RecognizedTapKind? = null
        private set
    var isSmartZoomedIn: Boolean = false
        private set
    var lastFourFingerGestureKind: FourFingerGestureKind? = null
        private set

    var pointerSensitivity: Double = DEFAULT_SENSITIVITY
    var displayAspectRatio: Double? = null
    var isNaturalScrolling: Boolean = true
    var doubleTapWindowSec: Double = 0.35
    var momentumVelocityThreshold: Double = 80.0
    var maxMagnifyDelta: Double = 0.5
    var rotationActivationRadians: Double = 0.28
    var rotationStepRadians: Double = PI / 4.0
    var fourFingerSwipeThreshold: Double = 48.0
    var fourFingerSpreadDeltaThreshold: Double = 34.0
    var fourFingerCooldownSeconds: Double = 0.38

    val isDragging: Boolean
        get() = state == State.LONG_PRESS_DRAGGING || state == State.THREE_FINGER_DRAGGING
    val isPointerVisible: Boolean
        get() = isHoveringContent && !isPointerHiddenByUser

    private var lastTapTimeSec: Double? = null
    private var consecutiveTapCount: Int = 0
    private var lastScrollTranslation: Point2D = Point2D.ZERO
    private var lastPinchScale: Double = 1.0
    private var pinchHasMoved: Boolean = false
    private var lastRotationRadians: Double = 0.0
    private var rotationAccumulatedRadians: Double = 0.0
    private var rotationHasEntered: Boolean = false
    private var fourFingerBaselineCentroid: Point2D? = null
    private var fourFingerBaselineRadius: Double = 0.0
    private var fourFingerHasTriggered: Boolean = false
    private var lastFourFingerTriggerTimeSec: Double = -10.0
    private var hasSpeedSampleInGesture: Boolean = false

    fun effectiveMultiplier(speedDpPerSec: Double): Double =
        macOSCurveGain(speedDpPerSec) * clampedSensitivity(pointerSensitivity)

    fun syncCursorPosition(normalized: Point2D) {
        val clamped = clamp(normalized)
        targetCursor = clamped
        smoothedCursor = clamped
    }

    fun setPointerHiddenByUser(hidden: Boolean): List<GestureAction> {
        isPointerHiddenByUser = hidden
        val style = when {
            isDragging -> CursorVisualStyle.TRACKPAD_DRAG
            isHoveringContent -> CursorVisualStyle.TRACKPAD_HOVER
            else -> CursorVisualStyle.HIDDEN
        }
        return listOf(GestureAction.CursorVisual(smoothedCursor, style, isPointerVisible))
    }

    fun catchMomentumIfNeeded(): List<GestureAction> {
        if (state != State.SCROLL_MOMENTUM) return emptyList()
        state = State.IDLE
        return listOf(
            GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.MOMENTUM_ENDED),
        )
    }

    fun handleRelativeMove(
        phase: GesturePhase,
        deltaDp: Point2D,
        velocityDp: Point2D,
        viewportSizeDp: Size2D,
        explicitAspectRatio: Double? = null,
    ): List<GestureAction> = when (phase) {
        GesturePhase.BEGAN -> {
            val actions = catchMomentumIfNeeded().toMutableList()
            resetSpeedFilter()
            state = State.MOVING_POINTER
            isHoveringContent = true
            actions.add(GestureAction.CursorVisual(smoothedCursor, CursorVisualStyle.TRACKPAD_HOVER, isPointerVisible))
            actions
        }
        GesturePhase.CHANGED -> {
            applyRelativePointerDelta(deltaDp, velocityDp, viewportSizeDp, explicitAspectRatio)
            state = State.MOVING_POINTER
            isHoveringContent = true
            listOf(
                GestureAction.Pointer(smoothedCursor.x, smoothedCursor.y, PointerButtons.NONE),
                GestureAction.CursorVisual(smoothedCursor, CursorVisualStyle.TRACKPAD_HOVER, isPointerVisible),
            )
        }
        GesturePhase.ENDED, GesturePhase.CANCELLED -> {
            resetSpeedFilter()
            state = State.IDLE
            listOf(GestureAction.CursorVisual(smoothedCursor, CursorVisualStyle.TRACKPAD_HOVER, isPointerVisible))
        }
    }

    fun handleTap(timestampSec: Double): List<GestureAction> {
        val actions = catchMomentumIfNeeded().toMutableList()
        smoothedCursor = targetCursor
        isHoveringContent = true

        val prev = lastTapTimeSec
        consecutiveTapCount = if (prev != null && timestampSec - prev <= doubleTapWindowSec) {
            if (consecutiveTapCount >= 3) 1 else consecutiveTapCount + 1
        } else {
            1
        }
        lastTapTimeSec = timestampSec
        lastTapKind = when (consecutiveTapCount) {
            2 -> RecognizedTapKind.DOUBLE
            3 -> RecognizedTapKind.TRIPLE
            else -> RecognizedTapKind.SINGLE
        }

        actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.NONE))
        actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.LEFT))
        actions.add(GestureAction.DelayedPointerRelease(targetCursor.x, targetCursor.y, 25))
        actions.add(GestureAction.CursorVisual(targetCursor, CursorVisualStyle.TRACKPAD_CLICK, isPointerVisible))
        return actions
    }

    fun handleDoubleClick(): List<GestureAction> {
        val actions = catchMomentumIfNeeded().toMutableList()
        smoothedCursor = targetCursor
        isHoveringContent = true
        lastTapKind = RecognizedTapKind.DOUBLE
        actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.NONE))
        actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.LEFT))
        actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.NONE))
        actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.LEFT))
        actions.add(GestureAction.DelayedPointerRelease(targetCursor.x, targetCursor.y, 25))
        actions.add(GestureAction.CursorVisual(targetCursor, CursorVisualStyle.TRACKPAD_CLICK, isPointerVisible))
        return actions
    }

    fun handleTwoFingerTap(): List<GestureAction> {
        val actions = catchMomentumIfNeeded().toMutableList()
        smoothedCursor = targetCursor
        isHoveringContent = true
        actions.add(GestureAction.Haptic(HapticStyle.LIGHT))
        actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.NONE))
        actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.RIGHT))
        actions.add(GestureAction.DelayedPointerRelease(targetCursor.x, targetCursor.y, 30))
        actions.add(GestureAction.CursorVisual(targetCursor, CursorVisualStyle.TRACKPAD_CLICK, isPointerVisible))
        return actions
    }

    fun handleLongPressDrag(
        phase: GesturePhase,
        deltaDp: Point2D,
        velocityDp: Point2D,
        viewportSizeDp: Size2D,
        explicitAspectRatio: Double? = null,
    ): List<GestureAction> = handlePointerDrag(
        targetState = State.LONG_PRESS_DRAGGING,
        emitStartHaptic = true,
        releaseDelayMs = 0,
        phase = phase,
        deltaDp = deltaDp,
        velocityDp = velocityDp,
        viewportSizeDp = viewportSizeDp,
        explicitAspectRatio = explicitAspectRatio,
    )

    fun handleThreeFingerDrag(
        phase: GesturePhase,
        deltaDp: Point2D,
        velocityDp: Point2D,
        viewportSizeDp: Size2D,
        releaseDelayMs: Int = 0,
        explicitAspectRatio: Double? = null,
    ): List<GestureAction> = handlePointerDrag(
        targetState = State.THREE_FINGER_DRAGGING,
        emitStartHaptic = false,
        releaseDelayMs = releaseDelayMs,
        phase = phase,
        deltaDp = deltaDp,
        velocityDp = velocityDp,
        viewportSizeDp = viewportSizeDp,
        explicitAspectRatio = explicitAspectRatio,
    )

    private fun handlePointerDrag(
        targetState: State,
        emitStartHaptic: Boolean,
        releaseDelayMs: Int,
        phase: GesturePhase,
        deltaDp: Point2D,
        velocityDp: Point2D,
        viewportSizeDp: Size2D,
        explicitAspectRatio: Double?,
    ): List<GestureAction> = when (phase) {
        GesturePhase.BEGAN -> {
            val actions = mutableListOf<GestureAction>()
            if (state == State.SCROLLING) {
                actions.add(GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.ENDED))
                lastScrollTranslation = Point2D.ZERO
            }
            actions.addAll(catchMomentumIfNeeded())
            resetSpeedFilter()
            smoothedCursor = targetCursor
            state = targetState
            isHoveringContent = true
            if (emitStartHaptic) actions.add(GestureAction.Haptic(HapticStyle.MEDIUM))
            actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.NONE))
            actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.LEFT))
            actions.add(GestureAction.CursorVisual(targetCursor, CursorVisualStyle.TRACKPAD_DRAG, isPointerVisible))
            actions
        }
        GesturePhase.CHANGED -> {
            applyRelativePointerDelta(deltaDp, velocityDp, viewportSizeDp, explicitAspectRatio)
            state = targetState
            isHoveringContent = true
            listOf(
                GestureAction.Pointer(smoothedCursor.x, smoothedCursor.y, PointerButtons.LEFT),
                GestureAction.CursorVisual(smoothedCursor, CursorVisualStyle.TRACKPAD_DRAG, isPointerVisible),
            )
        }
        GesturePhase.ENDED -> {
            resetSpeedFilter()
            smoothedCursor = targetCursor
            state = State.IDLE
            val release = if (releaseDelayMs > 0) {
                GestureAction.DelayedPointerRelease(targetCursor.x, targetCursor.y, releaseDelayMs)
            } else {
                GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.NONE)
            }
            listOf(
                release,
                GestureAction.CursorVisual(targetCursor, CursorVisualStyle.TRACKPAD_HOVER, isPointerVisible),
            )
        }
        GesturePhase.CANCELLED -> {
            resetSpeedFilter()
            smoothedCursor = targetCursor
            state = State.IDLE
            listOf(
                GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.NONE),
                GestureAction.CursorVisual(targetCursor, CursorVisualStyle.TRACKPAD_HOVER, isPointerVisible),
            )
        }
    }

    fun handleScroll(
        phase: GesturePhase,
        translationDp: Point2D,
        velocityDp: Point2D,
        viewportSizeDp: Size2D,
    ): List<GestureAction> {
        if (state == State.MAGNIFYING || state == State.ROTATING || state == State.FOUR_FINGER_GESTURE || isDragging) {
            return emptyList()
        }
        val width = maxOf(1.0, viewportSizeDp.width)
        val height = maxOf(1.0, viewportSizeDp.height)
        val sign = if (isNaturalScrolling) 1.0 else -1.0

        return when (phase) {
            GesturePhase.BEGAN -> {
                val actions = catchMomentumIfNeeded().toMutableList()
                lastScrollTranslation = translationDp
                state = State.SCROLLING
                actions.add(GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.BEGAN))
                actions
            }
            GesturePhase.CHANGED -> {
                val dx = ((translationDp.x - lastScrollTranslation.x) / width) * sign
                val dy = ((translationDp.y - lastScrollTranslation.y) / height) * sign
                lastScrollTranslation = translationDp
                if (dx == 0.0 && dy == 0.0) return emptyList()
                state = State.SCROLLING
                listOf(GestureAction.Scroll(targetCursor.x, targetCursor.y, dx, dy, ScrollGesturePhase.CHANGED))
            }
            GesturePhase.ENDED -> {
                val actions = mutableListOf<GestureAction>(
                    GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.ENDED),
                )
                if (hypot(velocityDp.x, velocityDp.y) > momentumVelocityThreshold) {
                    actions.add(
                        GestureAction.Scroll(
                            targetCursor.x,
                            targetCursor.y,
                            (velocityDp.x / width) * sign,
                            (velocityDp.y / height) * sign,
                            ScrollGesturePhase.MOMENTUM_BEGAN,
                        ),
                    )
                    state = State.SCROLL_MOMENTUM
                } else {
                    state = State.IDLE
                }
                lastScrollTranslation = Point2D.ZERO
                actions
            }
            GesturePhase.CANCELLED -> {
                lastScrollTranslation = Point2D.ZERO
                state = State.IDLE
                listOf(GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.ENDED))
            }
        }
    }

    fun handlePinch(phase: GesturePhase, scale: Double): List<GestureAction> {
        if (state == State.ROTATING || state == State.FOUR_FINGER_GESTURE || isDragging) return emptyList()
        return when (phase) {
            GesturePhase.BEGAN -> {
                val actions = catchMomentumIfNeeded().toMutableList()
                if (state == State.SCROLLING) {
                    actions.add(GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.ENDED))
                    lastScrollTranslation = Point2D.ZERO
                }
                isSmartZoomedIn = false
                pinchHasMoved = false
                lastPinchScale = if (scale.isFinite() && scale > 0.001) scale else 1.0
                state = State.MAGNIFYING
                actions.add(GestureAction.Magnify(targetCursor.x, targetCursor.y, 0.0, MagnifyPhase.BEGAN))
                actions
            }
            GesturePhase.CHANGED -> {
                if (!scale.isFinite() || scale <= 0.001) return emptyList()
                val rawDelta = (scale / maxOf(0.001, lastPinchScale)) - 1.0
                lastPinchScale = scale
                val delta = rawDelta.coerceIn(-maxMagnifyDelta, maxMagnifyDelta)
                if (delta == 0.0) return emptyList()
                if (abs(scale - 1.0) >= 0.03 || abs(delta) >= 0.015) {
                    pinchHasMoved = true
                }
                listOf(GestureAction.Magnify(targetCursor.x, targetCursor.y, delta, MagnifyPhase.CHANGED))
            }
            GesturePhase.ENDED, GesturePhase.CANCELLED -> {
                lastPinchScale = 1.0
                pinchHasMoved = false
                state = State.IDLE
                listOf(GestureAction.Magnify(targetCursor.x, targetCursor.y, 0.0, MagnifyPhase.ENDED))
            }
        }
    }

    fun handleTwoFingerDoubleTapSmartZoom(): List<GestureAction> {
        val actions = catchMomentumIfNeeded().toMutableList()
        smoothedCursor = targetCursor
        isHoveringContent = true
        val zoomIn = !isSmartZoomedIn
        isSmartZoomedIn = zoomIn
        val step1 = if (zoomIn) 0.18 else -0.18
        val step2 = if (zoomIn) 0.17 else -0.17
        actions.add(GestureAction.Haptic(HapticStyle.LIGHT))
        actions.add(GestureAction.Magnify(targetCursor.x, targetCursor.y, 0.0, MagnifyPhase.BEGAN))
        actions.add(GestureAction.Magnify(targetCursor.x, targetCursor.y, step1, MagnifyPhase.CHANGED))
        actions.add(GestureAction.Magnify(targetCursor.x, targetCursor.y, step2, MagnifyPhase.CHANGED))
        actions.add(GestureAction.Magnify(targetCursor.x, targetCursor.y, 0.0, MagnifyPhase.ENDED))
        actions.add(GestureAction.CursorVisual(targetCursor, CursorVisualStyle.TRACKPAD_HOVER, isPointerVisible))
        return actions
    }

    fun handleRotation(
        phase: GesturePhase,
        rotationRadians: Double,
        pinchScaleDelta: Double = 0.0,
    ): List<GestureAction> {
        return when (phase) {
        GesturePhase.BEGAN -> {
            if (state == State.FOUR_FINGER_GESTURE || isDragging || (state == State.MAGNIFYING && pinchHasMoved)) {
                emptyList()
            } else {
                val actions = catchMomentumIfNeeded()
                lastRotationRadians = if (rotationRadians.isFinite()) rotationRadians else 0.0
                rotationAccumulatedRadians = 0.0
                rotationHasEntered = false
                actions
            }
        }
        GesturePhase.CHANGED -> {
            if (!rotationRadians.isFinite() || state == State.FOUR_FINGER_GESTURE || isDragging) return emptyList()
            if (state == State.MAGNIFYING && pinchHasMoved) return emptyList()
            if (!rotationHasEntered && abs(pinchScaleDelta) >= 0.14) return emptyList()

            val delta = rotationRadians - lastRotationRadians
            lastRotationRadians = rotationRadians
            rotationAccumulatedRadians += delta
            val actions = mutableListOf<GestureAction>()
            if (!rotationHasEntered) {
                if (abs(rotationAccumulatedRadians) < rotationActivationRadians) return emptyList()
                rotationHasEntered = true
                if (state == State.SCROLLING) {
                    actions.add(GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.ENDED))
                    lastScrollTranslation = Point2D.ZERO
                } else if (state == State.MAGNIFYING) {
                    actions.add(GestureAction.Magnify(targetCursor.x, targetCursor.y, 0.0, MagnifyPhase.ENDED))
                    lastPinchScale = 1.0
                    pinchHasMoved = false
                }
                state = State.ROTATING
            }
            while (abs(rotationAccumulatedRadians) >= rotationStepRadians) {
                val cw = rotationAccumulatedRadians >= rotationStepRadians
                val keysym = if (cw) X11Keysyms.r else X11Keysyms.l
                actions.add(GestureAction.Haptic(HapticStyle.LIGHT))
                actions.add(GestureAction.KeyCombo(listOf(X11Keysyms.COMMAND_LEFT), keysym))
                rotationAccumulatedRadians += if (cw) -rotationStepRadians else rotationStepRadians
            }
            actions
        }
        GesturePhase.ENDED, GesturePhase.CANCELLED -> {
            lastRotationRadians = 0.0
            rotationAccumulatedRadians = 0.0
            rotationHasEntered = false
            if (state == State.ROTATING) state = State.IDLE
            emptyList()
        }
    }
    }

    fun handleFourFingerGesture(
        phase: GesturePhase,
        touchPoints: List<Point2D>,
        timestampSec: Double,
    ): List<GestureAction> {
        return when (phase) {
        GesturePhase.BEGAN -> {
            val actions = catchMomentumIfNeeded().toMutableList()
            when {
                isDragging -> actions.add(GestureAction.Pointer(targetCursor.x, targetCursor.y, PointerButtons.NONE))
                state == State.SCROLLING -> actions.add(GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.ENDED))
                state == State.MAGNIFYING -> actions.add(GestureAction.Magnify(targetCursor.x, targetCursor.y, 0.0, MagnifyPhase.ENDED))
            }
            lastScrollTranslation = Point2D.ZERO
            lastPinchScale = 1.0
            pinchHasMoved = false
            lastRotationRadians = 0.0
            rotationAccumulatedRadians = 0.0
            rotationHasEntered = false
            state = State.FOUR_FINGER_GESTURE
            fourFingerHasTriggered = false
            val metrics = centroidAndRadius(touchPoints)
            fourFingerBaselineCentroid = metrics?.first
            fourFingerBaselineRadius = metrics?.second ?: 0.0
            actions
        }
        GesturePhase.CHANGED -> {
            if (state != State.FOUR_FINGER_GESTURE || fourFingerHasTriggered) return emptyList()
            val metrics = centroidAndRadius(touchPoints) ?: return emptyList()
            val baseline = fourFingerBaselineCentroid ?: run {
                fourFingerBaselineCentroid = metrics.first
                fourFingerBaselineRadius = metrics.second
                return emptyList()
            }
            if (timestampSec - lastFourFingerTriggerTimeSec < fourFingerCooldownSeconds) return emptyList()

            val dx = metrics.first.x - baseline.x
            val dy = metrics.first.y - baseline.y
            val displacement = hypot(dx, dy)
            val deltaR = metrics.second - fourFingerBaselineRadius
            val ratio = metrics.second / maxOf(20.0, fourFingerBaselineRadius)

            val resolved: Triple<FourFingerGestureKind, List<UInt>, UInt>? = when {
                deltaR >= fourFingerSpreadDeltaThreshold && ratio >= 1.24 && displacement < abs(deltaR) * 1.15 ->
                    Triple(FourFingerGestureKind.SHOW_DESKTOP, emptyList(), X11Keysyms.F11)
                deltaR <= -fourFingerSpreadDeltaThreshold && ratio <= 0.78 && displacement < abs(deltaR) * 1.15 ->
                    Triple(FourFingerGestureKind.RESTORE_DESKTOP, emptyList(), X11Keysyms.F11)
                abs(deltaR) < 26.0 && abs(dy) >= fourFingerSwipeThreshold && abs(dy) >= abs(dx) * 1.25 ->
                    if (dy < 0) Triple(FourFingerGestureKind.MISSION_CONTROL, listOf(X11Keysyms.CONTROL_LEFT), X11Keysyms.UP)
                    else Triple(FourFingerGestureKind.APP_EXPOSE, listOf(X11Keysyms.CONTROL_LEFT), X11Keysyms.DOWN)
                abs(deltaR) < 26.0 && abs(dx) >= fourFingerSwipeThreshold && abs(dx) >= abs(dy) * 1.25 ->
                    if (dx < 0) Triple(FourFingerGestureKind.SPACE_NEXT, listOf(X11Keysyms.CONTROL_LEFT), X11Keysyms.RIGHT)
                    else Triple(FourFingerGestureKind.SPACE_PREVIOUS, listOf(X11Keysyms.CONTROL_LEFT), X11Keysyms.LEFT)
                else -> null
            }
            if (resolved == null) return emptyList()
            fourFingerHasTriggered = true
            lastFourFingerTriggerTimeSec = timestampSec
            lastFourFingerGestureKind = resolved.first
            listOf(
                GestureAction.Haptic(HapticStyle.LIGHT),
                GestureAction.KeyCombo(resolved.second, resolved.third),
            )
        }
        GesturePhase.ENDED, GesturePhase.CANCELLED -> {
            fourFingerBaselineCentroid = null
            fourFingerBaselineRadius = 0.0
            fourFingerHasTriggered = false
            if (state == State.FOUR_FINGER_GESTURE) state = State.IDLE
            emptyList()
        }
    }
    }

    fun reset(): List<GestureAction> {
        val actions = when (state) {
            State.LONG_PRESS_DRAGGING, State.THREE_FINGER_DRAGGING ->
                listOf(GestureAction.Pointer(smoothedCursor.x, smoothedCursor.y, PointerButtons.NONE))
            State.SCROLLING ->
                listOf(GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.ENDED))
            State.SCROLL_MOMENTUM ->
                listOf(GestureAction.Scroll(targetCursor.x, targetCursor.y, 0.0, 0.0, ScrollGesturePhase.MOMENTUM_ENDED))
            State.MAGNIFYING ->
                listOf(GestureAction.Magnify(targetCursor.x, targetCursor.y, 0.0, MagnifyPhase.ENDED))
            else -> emptyList()
        }
        lastTapTimeSec = null
        consecutiveTapCount = 0
        lastScrollTranslation = Point2D.ZERO
        lastPinchScale = 1.0
        pinchHasMoved = false
        isSmartZoomedIn = false
        lastRotationRadians = 0.0
        rotationAccumulatedRadians = 0.0
        rotationHasEntered = false
        fourFingerBaselineCentroid = null
        fourFingerBaselineRadius = 0.0
        fourFingerHasTriggered = false
        resetSpeedFilter()
        state = State.IDLE
        return actions
    }

    private fun resetSpeedFilter() {
        currentFilteredSpeed = 0.0
        hasSpeedSampleInGesture = false
    }

    private fun applyRelativePointerDelta(
        deltaDp: Point2D,
        velocityDp: Point2D,
        viewportSizeDp: Size2D,
        explicitAspectRatio: Double?,
    ) {
        val dx = if (deltaDp.x.isFinite()) deltaDp.x else 0.0
        val dy = if (deltaDp.y.isFinite()) deltaDp.y else 0.0
        val vx = if (velocityDp.x.isFinite()) velocityDp.x else 0.0
        val vy = if (velocityDp.y.isFinite()) velocityDp.y else 0.0

        val rawSpeed = hypot(vx, vy).coerceIn(0.0, MAX_TRACKED_SPEED_DP_PER_SEC)
        if (!hasSpeedSampleInGesture) {
            currentFilteredSpeed = rawSpeed
            hasSpeedSampleInGesture = true
        } else {
            val alpha = if (rawSpeed >= currentFilteredSpeed) {
                SPEED_FILTER_RISING_ALPHA
            } else {
                SPEED_FILTER_FALLING_ALPHA
            }
            currentFilteredSpeed = currentFilteredSpeed * (1.0 - alpha) + rawSpeed * alpha
        }

        val multiplier = effectiveMultiplier(currentFilteredSpeed)
        val resolvedAspect = when {
            explicitAspectRatio != null && explicitAspectRatio.isFinite() && explicitAspectRatio > 0.1 ->
                explicitAspectRatio
            displayAspectRatio != null && displayAspectRatio!!.isFinite() && displayAspectRatio!! > 0.1 ->
                displayAspectRatio!!
            else -> maxOf(1.0, viewportSizeDp.width) / maxOf(1.0, viewportSizeDp.height)
        }
        val refSize = referenceDesktopSize(resolvedAspect)

        // Zero-lag displacement mapped onto the isotropic reference plane.
        val next = clamp(
            Point2D(
                x = targetCursor.x + (dx * multiplier) / refSize.width,
                y = targetCursor.y + (dy * multiplier) / refSize.height,
            ),
        )
        targetCursor = next
        smoothedCursor = next
    }

    private fun centroidAndRadius(points: List<Point2D>): Pair<Point2D, Double>? {
        if (points.size != 4) return null
        var sumX = 0.0
        var sumY = 0.0
        for (pt in points) {
            if (!pt.x.isFinite() || !pt.y.isFinite()) return null
            sumX += pt.x
            sumY += pt.y
        }
        val cx = sumX / 4.0
        val cy = sumY / 4.0
        var rSum = 0.0
        for (pt in points) {
            rSum += hypot(pt.x - cx, pt.y - cy)
        }
        return Point2D(cx, cy) to (rSum / 4.0)
    }

    companion object {
        const val DEFAULT_SENSITIVITY: Double = 1.0
        const val MIN_SENSITIVITY: Double = 0.4
        const val MAX_SENSITIVITY: Double = 2.0
        val REFERENCE_DIAGONAL_DP: Double = hypot(1600.0, 900.0)
        const val MAX_TRACKED_SPEED_DP_PER_SEC: Double = 4000.0
        const val SPEED_FILTER_RISING_ALPHA: Double = 0.32
        const val SPEED_FILTER_FALLING_ALPHA: Double = 0.45

        fun clampedSensitivity(value: Double): Double =
            if (value.isFinite()) value.coerceIn(MIN_SENSITIVITY, MAX_SENSITIVITY) else DEFAULT_SENSITIVITY

        fun referenceDesktopSize(aspectRatio: Double): Size2D {
            val aspect = if (aspectRatio.isFinite() && aspectRatio > 0.1) {
                aspectRatio.coerceIn(0.25, 4.0)
            } else {
                16.0 / 9.0
            }
            val refHeight = REFERENCE_DIAGONAL_DP / hypot(aspect, 1.0)
            return Size2D(width = refHeight * aspect, height = refHeight)
        }

        /** C1-continuous monotone cubic Hermite acceleration curve modeled after macOS IOHID trackpad response. */
        fun macOSCurveGain(speedDpPerSec: Double): Double {
            val v = if (speedDpPerSec.isFinite() && speedDpPerSec > 0.0) speedDpPerSec else 0.0
            return when {
                v <= 80.0 -> 1.15
                v <= 120.0 -> cubicHermite(v, 80.0, 1.15, 0.0, 120.0, 1.22, 0.0028)
                v <= 550.0 -> cubicHermite(v, 120.0, 1.22, 0.0028, 550.0, 2.55, 0.0033)
                v < 1600.0 -> cubicHermite(v, 550.0, 2.55, 0.0033, 1600.0, 4.75, 0.0)
                else -> 4.75
            }
        }

        private fun cubicHermite(
            x: Double,
            x0: Double,
            y0: Double,
            m0: Double,
            x1: Double,
            y1: Double,
            m1: Double,
        ): Double {
            val h = x1 - x0
            val t = (x - x0) / h
            val t2 = t * t
            val t3 = t2 * t
            val h00 = 2.0 * t3 - 3.0 * t2 + 1.0
            val h10 = t3 - 2.0 * t2 + t
            val h01 = -2.0 * t3 + 3.0 * t2
            val h11 = t3 - t2
            return h00 * y0 + h10 * h * m0 + h01 * y1 + h11 * h * m1
        }

        private fun clamp(point: Point2D): Point2D =
            Point2D(point.x.coerceIn(0.0, 1.0), point.y.coerceIn(0.0, 1.0))
    }
}
