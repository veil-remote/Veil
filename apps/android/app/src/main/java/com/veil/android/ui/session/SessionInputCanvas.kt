package com.veil.android.ui.session

import android.util.Log
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.dp
import com.veil.android.input.GestureAction
import com.veil.android.input.GesturePhase
import com.veil.android.input.HapticStyle
import com.veil.android.input.Point2D
import com.veil.android.input.Rect2D
import com.veil.android.input.Size2D
import com.veil.android.input.TouchscreenGestureEngine
import com.veil.android.input.TrackpadGestureEngine
import com.veil.android.storage.InputMode
import com.veil.protocol.InputEvent
import com.veil.protocol.PointerButtons
import com.veil.protocol.ScrollGesturePhase
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot

/**
 * Multi-touch input canvas bridging Compose pointer events 1:1 to [TrackpadGestureEngine] or
 * [TouchscreenGestureEngine] (no stylus/Pencil, no external display).
 * Uses `pointerInput(Unit)` + `rememberUpdatedState` so layout/IME/video-size updates never
 * cancel in-flight gestures or swallow tap releases.
 */
@Composable
fun SessionInputCanvas(
    inputMode: InputMode,
    trackpadSensitivity: Float,
    naturalScrolling: Boolean = true,
    videoSize: Size,
    videoOrigin: Offset,
    imeOffsetYProvider: () -> Float = { 0f },
    activeVideoRectProvider: () -> VideoRectPx = {
        VideoRectPx(
            left = videoOrigin.x,
            top = videoOrigin.y + imeOffsetYProvider(),
            width = videoSize.width.coerceAtLeast(1f),
            height = videoSize.height.coerceAtLeast(1f),
        )
    },
    localViewportZoomEnabled: Boolean = false,
    isViewportZoomedProvider: () -> Boolean = { false },
    onLocalZoomPinch: (prevCentroid: Offset, newCentroid: Offset, scaleFactor: Float) -> Unit = { _, _, _ -> },
    onLocalZoomPan: (deltaX: Float, deltaY: Float) -> Unit = { _, _ -> },
    onLocalZoomGestureEnd: () -> Unit = {},
    onTrackpadCursorUpdated: (Offset) -> Unit = {},
    blocked: Boolean,
    cursorPositionState: MutableState<Offset>,
    cursorVisibleState: MutableState<Boolean>,
    trackpadEngine: TrackpadGestureEngine,
    touchscreenEngine: TouchscreenGestureEngine,
    onSendInput: (InputEvent) -> Unit,
    onSendDelayedPointerRelease: (x: Double, y: Double, delayMs: Long) -> Unit = { x, y, _ ->
        onSendInput(InputEvent.Pointer(x, y, com.veil.protocol.PointerButtons.NONE))
    },
    onSendKeyCombo: (List<UInt>, UInt) -> Unit,
    onRecentTap: (Offset) -> Unit,
    onClickFeedback: (Float, Float, ClickFeedbackKind) -> Unit = { _, _, _ -> },
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    val currentInputMode by rememberUpdatedState(inputMode)
    val currentActiveVideoRectProvider by rememberUpdatedState(activeVideoRectProvider)
    val currentLocalZoomEnabled by rememberUpdatedState(localViewportZoomEnabled)
    val currentIsViewportZoomedProvider by rememberUpdatedState(isViewportZoomedProvider)
    val currentOnLocalZoomPinch by rememberUpdatedState(onLocalZoomPinch)
    val currentOnLocalZoomPan by rememberUpdatedState(onLocalZoomPan)
    val currentOnLocalZoomGestureEnd by rememberUpdatedState(onLocalZoomGestureEnd)
    val currentOnTrackpadCursorUpdated by rememberUpdatedState(onTrackpadCursorUpdated)
    val currentBlocked by rememberUpdatedState(blocked)
    val currentDensity by rememberUpdatedState(density)
    val currentOnSendInput by rememberUpdatedState(onSendInput)
    val currentOnDelayedRelease by rememberUpdatedState(onSendDelayedPointerRelease)
    val currentOnSendKeyCombo by rememberUpdatedState(onSendKeyCombo)
    val currentOnRecentTap by rememberUpdatedState(onRecentTap)
    val currentOnClickFeedback by rememberUpdatedState(onClickFeedback)

    val aspect = if (videoSize.height > 0f) (videoSize.width / videoSize.height).toDouble() else (16.0 / 9.0)
    trackpadEngine.pointerSensitivity = trackpadSensitivity.toDouble()
    trackpadEngine.displayAspectRatio = aspect
    trackpadEngine.isNaturalScrolling = naturalScrolling
    touchscreenEngine.isNaturalScrolling = naturalScrolling

    val dispatchActions = remember(haptic, cursorPositionState, cursorVisibleState) {
        var scrollChangedCount = 0
        { actions: List<GestureAction> ->
            actions.forEach { action ->
                when (action) {
                    is GestureAction.Pointer -> {
                        if (action.buttons != PointerButtons.NONE) {
                            Log.d(INPUT_TAG, "dispatchPointer norm=(${fmt(action.x)},${fmt(action.y)}) buttons=${action.buttons}")
                        }
                        currentOnSendInput(
                            InputEvent.Pointer(action.x, action.y, action.buttons),
                        )
                    }
                    is GestureAction.DelayedPointerRelease -> currentOnDelayedRelease(
                        action.x,
                        action.y,
                        action.delayMs.toLong(),
                    )
                    is GestureAction.Scroll -> {
                        val shouldLog = when (action.phase) {
                            ScrollGesturePhase.BEGAN -> {
                                scrollChangedCount = 0
                                true
                            }
                            ScrollGesturePhase.CHANGED -> {
                                scrollChangedCount++
                                scrollChangedCount == 1 || scrollChangedCount % 5 == 0
                            }
                            ScrollGesturePhase.ENDED,
                            ScrollGesturePhase.MOMENTUM_BEGAN,
                            ScrollGesturePhase.MOMENTUM_ENDED,
                            -> true
                            else -> false
                        }
                        if (shouldLog) {
                            Log.d(
                                INPUT_TAG,
                                "dispatchScroll phase=${action.phase} anchor=(${fmt(action.x)},${fmt(action.y)}) delta=(${fmt(action.dx)},${fmt(action.dy)})",
                            )
                        }
                        currentOnSendInput(
                            InputEvent.Scroll(action.x, action.y, action.dx, action.dy, action.phase),
                        )
                    }
                    is GestureAction.Magnify -> currentOnSendInput(
                        InputEvent.Magnify(action.x, action.y, action.amount, action.phase),
                    )
                    is GestureAction.KeyCombo -> currentOnSendKeyCombo(action.modifiers, action.keysym)
                    is GestureAction.Haptic -> {
                        val type = if (action.style == HapticStyle.MEDIUM) {
                            HapticFeedbackType.LongPress
                        } else {
                            HapticFeedbackType.TextHandleMove
                        }
                        haptic.performHapticFeedback(type)
                    }
                    is GestureAction.CursorVisual -> {
                        cursorPositionState.value = Offset(action.normalized.x.toFloat(), action.normalized.y.toFloat())
                        cursorVisibleState.value = if (currentInputMode == InputMode.TOUCHSCREEN) {
                            false
                        } else {
                            action.visible
                        }
                    }
                }
            }
        }
    }

    Box(
        modifier = modifier.pointerInput(Unit) {
            var suppressSingleFingerUntilMs = 0L
            awaitEachGesture {
                val firstDown = awaitFirstDown(requireUnconsumed = true)
                if (currentBlocked) return@awaitEachGesture

                val activeMode = currentInputMode
                val d = currentDensity.density.toDouble().coerceAtLeast(1.0)
                fun currentVideoRect(): VideoRectPx {
                    val raw = currentActiveVideoRectProvider()
                    return VideoRectPx(
                        left = raw.left,
                        top = raw.top,
                        width = raw.width.coerceAtLeast(1f),
                        height = raw.height.coerceAtLeast(1f),
                    )
                }
                val initialVr = currentVideoRect()
                val videoRectDp = Rect2D(
                    left = initialVr.left / d,
                    top = initialVr.top / d,
                    width = (initialVr.width / d).coerceAtLeast(1.0),
                    height = (initialVr.height / d).coerceAtLeast(1.0),
                )
                val videoSizeDp = Size2D(videoRectDp.width, videoRectDp.height)
                val viewSizeDp = Size2D(size.width / d, size.height / d)
                val tapSlopPx = maxOf(viewConfiguration.touchSlop, with(currentDensity) { 12.dp.toPx() }).toDouble()
                val pinchSlopPx = with(currentDensity) { ViewportZoomMath.PINCH_SLOP_DP.dp.toPx() }.toDouble()

                fun toNormPoint(pos: Offset): Point2D {
                    val vr = currentVideoRect()
                    val (nx, ny) = SessionViewportGeometry.normalizeTouchToVideo(pos.x, pos.y, vr)
                    return Point2D(nx, ny)
                }

                val downTimeMs = firstDown.uptimeMillis
                val suppressedAtDown = downTimeMs < suppressSingleFingerUntilMs
                val downPos = firstDown.position
                val oneFingerVelocityTracker = VelocityTracker().apply {
                    addPointerInputChange(firstDown)
                }
                var maxPointers = 1
                var movedBeyondSlop = false
                var longPressFired = false
                var singleFingerScrolling = false
                var oneFingerScrollAnchor = Point2D.ZERO
                var oneFingerScrollAccumDp = Point2D.ZERO
                var prevPos = downPos
                var prevTimeMs = downTimeMs
                var lastPanDeltaTimeMs = downTimeMs
                var panVelocityDp = Point2D.ZERO
                var scrollAccumDp = Point2D.ZERO
                var twoFingerBaseDist = 0.0
                var twoFingerBaseAngle = 0.0
                var twoFingerBaseCentroid = Offset.Zero
                var prevTwoFingerCentroid = Offset.Zero
                var prevTwoFingerDist = 1.0
                var twoFingerStarted = false
                var twoFingerFinalized = false
                var twoFingerRoute = TwoFingerRoute.UNDECIDED
                var threeFingerStarted = false
                var fourFingerStarted = false

                fun finalizeTwoFinger(nowAngle: Double, nowScaleRatio: Double) {
                    if (!twoFingerStarted || twoFingerFinalized) return
                    twoFingerFinalized = true
                    when (twoFingerRoute) {
                        TwoFingerRoute.LOCAL_ZOOM -> {
                            Log.d(INPUT_TAG, "localZoom ENDED")
                            currentOnLocalZoomGestureEnd()
                        }
                        TwoFingerRoute.LOCAL_PAN -> {
                            currentOnLocalZoomGestureEnd()
                        }
                        TwoFingerRoute.REMOTE_PINCH -> {
                            if (activeMode == InputMode.TRACKPAD) {
                                dispatchActions(trackpadEngine.handlePinch(GesturePhase.ENDED, 1.0))
                            } else {
                                dispatchActions(touchscreenEngine.handlePinch(GesturePhase.ENDED, toNormPoint(twoFingerBaseCentroid), 1.0))
                            }
                        }
                        TwoFingerRoute.REMOTE_SCROLL -> {
                            if (activeMode == InputMode.TRACKPAD) {
                                dispatchActions(trackpadEngine.handleScroll(GesturePhase.ENDED, scrollAccumDp, panVelocityDp, viewSizeDp))
                            } else {
                                dispatchActions(touchscreenEngine.handleScroll(GesturePhase.ENDED, toNormPoint(twoFingerBaseCentroid), scrollAccumDp, panVelocityDp, viewSizeDp))
                            }
                        }
                        TwoFingerRoute.UNDECIDED -> {
                            if (maxPointers == 2 && !movedBeyondSlop && activeMode == InputMode.TRACKPAD) {
                                currentOnClickFeedback(
                                    trackpadEngine.targetCursor.x.toFloat(),
                                    trackpadEngine.targetCursor.y.toFloat(),
                                    ClickFeedbackKind.RIGHT_CLICK,
                                )
                                dispatchActions(trackpadEngine.handleTwoFingerTap())
                            }
                        }
                    }
                    val _unusedAngle = nowAngle
                    val _unusedRatio = nowScaleRatio
                }

                if (!suppressedAtDown) {
                    if (activeMode == InputMode.TRACKPAD) {
                        dispatchActions(trackpadEngine.catchMomentumIfNeeded())
                    } else {
                        dispatchActions(touchscreenEngine.catchMomentumIfNeeded())
                    }
                }

                // 0.5s long-press detector for single finger
                val longPressJob = scope.launch {
                    delay(500L)
                    if (!suppressedAtDown && !movedBeyondSlop && maxPointers == 1 && !currentBlocked) {
                        longPressFired = true
                        if (activeMode == InputMode.TRACKPAD) {
                            dispatchActions(trackpadEngine.handleLongPressDrag(GesturePhase.BEGAN, Point2D.ZERO, Point2D.ZERO, viewSizeDp))
                        } else {
                            val ptDp = Point2D(downPos.x / d, downPos.y / d)
                            val norm = toNormPoint(downPos)
                            Log.d(INPUT_TAG, "canvasLongPress mode=TOUCHSCREEN dp=(${ptDp.x.toInt()},${ptDp.y.toInt()})")
                            currentOnClickFeedback(norm.x.toFloat(), norm.y.toFloat(), ClickFeedbackKind.LONG_PRESS)
                            dispatchActions(touchscreenEngine.handleLongPress(GesturePhase.BEGAN, ptDp, videoRectDp))
                        }
                    }
                }

                try {
                    while (true) {
                        val event = awaitPointerEvent()
                        val pressedChanges = event.changes.filter { it.pressed }
                        val count = pressedChanges.size
                        val eventTimeMs = event.changes.firstOrNull()?.uptimeMillis ?: prevTimeMs
                        if (count > maxPointers) maxPointers = count
                        if (count >= 2 && !longPressFired) {
                            longPressJob.cancel()
                        }
                        if (count >= 2 && singleFingerScrolling) {
                            dispatchActions(
                                touchscreenEngine.routeSingleFingerPan(
                                    phase = GesturePhase.CANCELLED,
                                    anchorNormalized = oneFingerScrollAnchor,
                                    translationDp = oneFingerScrollAccumDp,
                                    velocityDp = Point2D.ZERO,
                                    viewportSizeDp = videoSizeDp,
                                ),
                            )
                            singleFingerScrolling = false
                        }

                        if (count == 0) {
                            longPressJob.cancel()
                            val nowSec = eventTimeMs / 1000.0
                            if (maxPointers >= 2) {
                                suppressSingleFingerUntilMs = maxOf(
                                    suppressSingleFingerUntilMs,
                                    eventTimeMs + ViewportZoomMath.POST_MULTI_FINGER_SUPPRESS_MS,
                                )
                            }
                            when {
                                fourFingerStarted && activeMode == InputMode.TRACKPAD -> {
                                    dispatchActions(trackpadEngine.handleFourFingerGesture(GesturePhase.ENDED, emptyList(), nowSec))
                                }
                                threeFingerStarted && activeMode == InputMode.TRACKPAD -> {
                                    dispatchActions(trackpadEngine.handleThreeFingerDrag(GesturePhase.ENDED, Point2D.ZERO, Point2D.ZERO, viewSizeDp))
                                }
                                twoFingerStarted -> {
                                    finalizeTwoFinger(twoFingerBaseAngle, 1.0)
                                }
                                longPressFired -> {
                                    if (activeMode == InputMode.TRACKPAD) {
                                        dispatchActions(trackpadEngine.handleLongPressDrag(GesturePhase.ENDED, Point2D.ZERO, Point2D.ZERO, viewSizeDp))
                                    } else {
                                        val wasStationaryRightClick = touchscreenEngine.state is TouchscreenGestureEngine.State.LongPressArmed
                                        if (wasStationaryRightClick) {
                                            val origin = (touchscreenEngine.state as TouchscreenGestureEngine.State.LongPressArmed).origin
                                            currentOnClickFeedback(origin.x.toFloat(), origin.y.toFloat(), ClickFeedbackKind.RIGHT_CLICK)
                                        }
                                        val ptDp = Point2D(prevPos.x / d, prevPos.y / d)
                                        dispatchActions(touchscreenEngine.handleLongPress(GesturePhase.ENDED, ptDp, videoRectDp))
                                    }
                                }
                                suppressedAtDown && maxPointers == 1 -> {
                                    Log.d(INPUT_TAG, "suppressed post-multi-finger single tap")
                                }
                                maxPointers == 1 && !movedBeyondSlop -> {
                                    if (activeMode == InputMode.TRACKPAD) {
                                        Log.d(
                                            INPUT_TAG,
                                            "canvasTap mode=TRACKPAD cursor=(${fmt(trackpadEngine.targetCursor.x)},${fmt(trackpadEngine.targetCursor.y)})",
                                        )
                                        currentOnClickFeedback(
                                            trackpadEngine.targetCursor.x.toFloat(),
                                            trackpadEngine.targetCursor.y.toFloat(),
                                            ClickFeedbackKind.LEFT_TAP,
                                        )
                                        dispatchActions(trackpadEngine.handleTap(nowSec))
                                    } else {
                                        val vrNow = currentVideoRect()
                                        val norm = toNormPoint(downPos)
                                        Log.d(
                                            INPUT_TAG,
                                            "canvasTap mode=TOUCHSCREEN norm=(${fmt(norm.x)},${fmt(norm.y)}) down=(${downPos.x.toInt()},${downPos.y.toInt()}) rect=(${vrNow.left.toInt()},${vrNow.top.toInt()},${vrNow.width.toInt()}x${vrNow.height.toInt()})",
                                        )
                                        currentOnRecentTap(Offset(norm.x.toFloat(), norm.y.toFloat()))
                                        currentOnClickFeedback(norm.x.toFloat(), norm.y.toFloat(), ClickFeedbackKind.LEFT_TAP)
                                        dispatchActions(touchscreenEngine.handleTap(norm, nowSec))
                                    }
                                }
                                maxPointers == 1 && movedBeyondSlop -> {
                                    if (activeMode == InputMode.TRACKPAD) {
                                        dispatchActions(trackpadEngine.handleRelativeMove(GesturePhase.ENDED, Point2D.ZERO, Point2D.ZERO, viewSizeDp))
                                    } else if (singleFingerScrolling) {
                                        event.changes.firstOrNull { it.id == firstDown.id }?.let { oneFingerVelocityTracker.addPointerInputChange(it) }
                                        val vPx = oneFingerVelocityTracker.calculateVelocity()
                                        val velDp = Point2D(vPx.x / d, vPx.y / d)
                                        Log.d(
                                            INPUT_TAG,
                                            "touchScroll ENDED anchor=(${fmt(oneFingerScrollAnchor.x)},${fmt(oneFingerScrollAnchor.y)}) totalDp=(${fmt(oneFingerScrollAccumDp.x)},${fmt(oneFingerScrollAccumDp.y)}) velDp=(${fmt(velDp.x)},${fmt(velDp.y)})",
                                        )
                                        dispatchActions(
                                            touchscreenEngine.routeSingleFingerPan(
                                                phase = GesturePhase.ENDED,
                                                anchorNormalized = oneFingerScrollAnchor,
                                                translationDp = oneFingerScrollAccumDp,
                                                velocityDp = velDp,
                                                viewportSizeDp = videoSizeDp,
                                            ),
                                        )
                                        singleFingerScrolling = false
                                    }
                                }
                            }
                            break
                        }

                        event.changes.forEach { if (it.positionChanged()) it.consume() }

                        if (count >= 4 && activeMode == InputMode.TRACKPAD) {
                            val pts = pressedChanges.map { Point2D(it.position.x / d, it.position.y / d) }
                            val tSec = pressedChanges.first().uptimeMillis / 1000.0
                            if (!fourFingerStarted) {
                                fourFingerStarted = true
                                dispatchActions(trackpadEngine.handleFourFingerGesture(GesturePhase.BEGAN, pts, tSec))
                            } else {
                                dispatchActions(trackpadEngine.handleFourFingerGesture(GesturePhase.CHANGED, pts, tSec))
                            }
                            continue
                        }

                        if (count == 3 && activeMode == InputMode.TRACKPAD && !fourFingerStarted) {
                            val c = centroidOf(pressedChanges)
                            val dt = ((pressedChanges.first().uptimeMillis - prevTimeMs).coerceAtLeast(1L)) / 1000.0
                            val deltaDp = Point2D((c.x - prevPos.x) / d, (c.y - prevPos.y) / d)
                            val velDp = Point2D(deltaDp.x / dt, deltaDp.y / dt)
                            if (!threeFingerStarted) {
                                threeFingerStarted = true
                                prevPos = c
                                prevTimeMs = pressedChanges.first().uptimeMillis
                                dispatchActions(trackpadEngine.handleThreeFingerDrag(GesturePhase.BEGAN, Point2D.ZERO, Point2D.ZERO, viewSizeDp))
                            } else {
                                prevPos = c
                                prevTimeMs = pressedChanges.first().uptimeMillis
                                dispatchActions(trackpadEngine.handleThreeFingerDrag(GesturePhase.CHANGED, deltaDp, velDp, viewSizeDp))
                            }
                            continue
                        }

                        if (count == 2 && !threeFingerStarted && !fourFingerStarted && !twoFingerFinalized) {
                            val p0 = pressedChanges[0].position
                            val p1 = pressedChanges[1].position
                            val centroid = Offset((p0.x + p1.x) / 2f, (p0.y + p1.y) / 2f)
                            val dist = hypot((p1.x - p0.x).toDouble(), (p1.y - p0.y).toDouble()).coerceAtLeast(1.0)
                            val angle = atan2((p1.y - p0.y).toDouble(), (p1.x - p0.x).toDouble())
                            val nowMs = pressedChanges.first().uptimeMillis

                            if (!twoFingerStarted) {
                                twoFingerStarted = true
                                twoFingerBaseDist = dist
                                twoFingerBaseAngle = angle
                                twoFingerBaseCentroid = centroid
                                prevTwoFingerCentroid = centroid
                                prevTwoFingerDist = dist
                                prevPos = centroid
                                prevTimeMs = nowMs
                                scrollAccumDp = Point2D.ZERO
                                twoFingerRoute = TwoFingerRoute.UNDECIDED
                            } else {
                                val dt = ((nowMs - lastPanDeltaTimeMs).coerceAtLeast(4L)) / 1000.0
                                val stepDxPx = centroid.x - prevTwoFingerCentroid.x
                                val stepDyPx = centroid.y - prevTwoFingerCentroid.y
                                val stepDxDp = stepDxPx / d
                                val stepDyDp = stepDyPx / d
                                scrollAccumDp = Point2D(scrollAccumDp.x + stepDxDp, scrollAccumDp.y + stepDyDp)
                                panVelocityDp = Point2D(stepDxDp / dt, stepDyDp / dt)
                                val prevCent = prevTwoFingerCentroid
                                val stepScale = (dist / prevTwoFingerDist).toFloat().coerceIn(0.25f, 4.0f)
                                prevTwoFingerCentroid = centroid
                                prevTwoFingerDist = dist
                                lastPanDeltaTimeMs = nowMs
                                prevPos = centroid

                                val scaleRatio = dist / twoFingerBaseDist
                                val distDeltaPx = dist - twoFingerBaseDist
                                val panDistPx = hypot(
                                    (centroid.x - twoFingerBaseCentroid.x).toDouble(),
                                    (centroid.y - twoFingerBaseCentroid.y).toDouble(),
                                )
                                val localZoomEnabled = currentLocalZoomEnabled
                                val zoomedNow = currentIsViewportZoomedProvider()

                                if (twoFingerRoute == TwoFingerRoute.UNDECIDED) {
                                    val decided = TwoFingerGestureClassifier.classify(
                                        panDistPx = panDistPx,
                                        distDeltaPx = distDeltaPx,
                                        scaleRatio = scaleRatio,
                                        tapSlopPx = tapSlopPx,
                                        pinchSlopPx = pinchSlopPx,
                                        localViewportZoomEnabled = localZoomEnabled,
                                        isViewportZoomed = zoomedNow,
                                        inputMode = activeMode,
                                    )
                                    if (decided != TwoFingerRoute.UNDECIDED) {
                                        movedBeyondSlop = true
                                        longPressJob.cancel()
                                        twoFingerRoute = decided
                                        when (decided) {
                                            TwoFingerRoute.LOCAL_ZOOM -> {
                                                Log.d(
                                                    INPUT_TAG,
                                                    "localZoom BEGAN mode=$activeMode distDelta=${distDeltaPx.toInt()} scaleRatio=${fmt(scaleRatio)}",
                                                )
                                                currentOnLocalZoomPinch(twoFingerBaseCentroid, centroid, scaleRatio.toFloat())
                                            }
                                            TwoFingerRoute.LOCAL_PAN -> {
                                                Log.d(INPUT_TAG, "localPan BEGAN mode=$activeMode")
                                                currentOnLocalZoomPan(
                                                    centroid.x - twoFingerBaseCentroid.x,
                                                    centroid.y - twoFingerBaseCentroid.y,
                                                )
                                            }
                                            TwoFingerRoute.REMOTE_PINCH -> {
                                                if (activeMode == InputMode.TRACKPAD) {
                                                    dispatchActions(trackpadEngine.handlePinch(GesturePhase.BEGAN, scaleRatio))
                                                    if (!zoomedNow) {
                                                        dispatchActions(trackpadEngine.handleRotation(GesturePhase.BEGAN, angle, scaleRatio - 1.0))
                                                    }
                                                } else {
                                                    dispatchActions(touchscreenEngine.handlePinch(GesturePhase.BEGAN, toNormPoint(centroid), scaleRatio))
                                                }
                                            }
                                            TwoFingerRoute.REMOTE_SCROLL -> {
                                                if (activeMode == InputMode.TRACKPAD) {
                                                    dispatchActions(trackpadEngine.handleScroll(GesturePhase.BEGAN, scrollAccumDp, panVelocityDp, viewSizeDp))
                                                } else {
                                                    dispatchActions(touchscreenEngine.handleScroll(GesturePhase.BEGAN, toNormPoint(centroid), scrollAccumDp, panVelocityDp, viewSizeDp))
                                                }
                                            }
                                            TwoFingerRoute.UNDECIDED -> Unit
                                        }
                                    }
                                } else if (
                                    TwoFingerGestureClassifier.shouldPromoteToLocalZoom(
                                        currentRoute = twoFingerRoute,
                                        localViewportZoomEnabled = localZoomEnabled,
                                        distDeltaPx = distDeltaPx,
                                        pinchSlopPx = pinchSlopPx,
                                    )
                                ) {
                                    if (twoFingerRoute == TwoFingerRoute.REMOTE_SCROLL) {
                                        if (activeMode == InputMode.TRACKPAD) {
                                            dispatchActions(trackpadEngine.handleScroll(GesturePhase.ENDED, scrollAccumDp, Point2D.ZERO, viewSizeDp))
                                        } else {
                                            dispatchActions(touchscreenEngine.handleScroll(GesturePhase.ENDED, toNormPoint(twoFingerBaseCentroid), scrollAccumDp, Point2D.ZERO, viewSizeDp))
                                        }
                                    }
                                    twoFingerRoute = TwoFingerRoute.LOCAL_ZOOM
                                    Log.d(INPUT_TAG, "localZoom PROMOTED from scroll distDelta=${distDeltaPx.toInt()}")
                                    currentOnLocalZoomPinch(prevCent, centroid, stepScale)
                                } else {
                                    when (twoFingerRoute) {
                                        TwoFingerRoute.LOCAL_ZOOM -> {
                                            currentOnLocalZoomPinch(prevCent, centroid, stepScale)
                                        }
                                        TwoFingerRoute.LOCAL_PAN -> {
                                            currentOnLocalZoomPan(stepDxPx, stepDyPx)
                                        }
                                        TwoFingerRoute.REMOTE_PINCH -> {
                                            if (activeMode == InputMode.TRACKPAD) {
                                                dispatchActions(trackpadEngine.handlePinch(GesturePhase.CHANGED, scaleRatio))
                                                if (!zoomedNow) {
                                                    dispatchActions(trackpadEngine.handleRotation(GesturePhase.CHANGED, angle, scaleRatio - 1.0))
                                                }
                                            } else {
                                                dispatchActions(touchscreenEngine.handlePinch(GesturePhase.CHANGED, toNormPoint(centroid), scaleRatio))
                                            }
                                        }
                                        TwoFingerRoute.REMOTE_SCROLL -> {
                                            if (activeMode == InputMode.TRACKPAD) {
                                                dispatchActions(trackpadEngine.handleScroll(GesturePhase.CHANGED, scrollAccumDp, panVelocityDp, viewSizeDp))
                                            } else {
                                                dispatchActions(touchscreenEngine.handleScroll(GesturePhase.CHANGED, toNormPoint(centroid), scrollAccumDp, panVelocityDp, viewSizeDp))
                                            }
                                        }
                                        TwoFingerRoute.UNDECIDED -> Unit
                                    }
                                }
                            }
                            continue
                        }

                        // After any multi-finger gesture drops back to 1 finger, finalize and suppress residual finger immediately.
                        if (maxPointers >= 2) {
                            if (twoFingerStarted && !twoFingerFinalized) {
                                finalizeTwoFinger(twoFingerBaseAngle, 1.0)
                                suppressSingleFingerUntilMs = maxOf(
                                    suppressSingleFingerUntilMs,
                                    eventTimeMs + ViewportZoomMath.POST_MULTI_FINGER_SUPPRESS_MS,
                                )
                            }
                            continue
                        }

                        if (suppressedAtDown) {
                            continue
                        }

                        // Single finger
                        val c = pressedChanges.first()
                        oneFingerVelocityTracker.addPointerInputChange(c)
                        val distFromDown = hypot((c.position.x - downPos.x).toDouble(), (c.position.y - downPos.y).toDouble())
                        val dt = ((c.uptimeMillis - prevTimeMs).coerceAtLeast(1L)) / 1000.0
                        val deltaDp = Point2D((c.position.x - prevPos.x) / d, (c.position.y - prevPos.y) / d)

                        if (longPressFired) {
                            prevPos = c.position
                            prevTimeMs = c.uptimeMillis
                            val velDp = Point2D(deltaDp.x / dt, deltaDp.y / dt)
                            if (activeMode == InputMode.TRACKPAD) {
                                dispatchActions(trackpadEngine.handleLongPressDrag(GesturePhase.CHANGED, deltaDp, velDp, viewSizeDp))
                                if (currentLocalZoomEnabled && currentIsViewportZoomedProvider()) {
                                    currentOnTrackpadCursorUpdated(cursorPositionState.value)
                                }
                            } else {
                                dispatchActions(touchscreenEngine.handleLongPress(GesturePhase.CHANGED, Point2D(c.position.x / d, c.position.y / d), videoRectDp))
                            }
                        } else if (movedBeyondSlop || distFromDown > tapSlopPx) {
                            val wasMoving = movedBeyondSlop
                            if (!movedBeyondSlop) {
                                movedBeyondSlop = true
                                longPressJob.cancel()
                            }
                            prevPos = c.position
                            prevTimeMs = c.uptimeMillis
                            if (activeMode == InputMode.TRACKPAD) {
                                val velDp = Point2D(deltaDp.x / dt, deltaDp.y / dt)
                                val phase = if (!wasMoving) GesturePhase.BEGAN else GesturePhase.CHANGED
                                dispatchActions(trackpadEngine.handleRelativeMove(phase, deltaDp, velDp, viewSizeDp))
                                if (currentLocalZoomEnabled && currentIsViewportZoomedProvider()) {
                                    currentOnTrackpadCursorUpdated(cursorPositionState.value)
                                }
                            } else {
                                val accumDp = Point2D((c.position.x - downPos.x) / d, (c.position.y - downPos.y) / d)
                                val vPx = oneFingerVelocityTracker.calculateVelocity()
                                val velDp = Point2D(vPx.x / d, vPx.y / d)
                                if (!singleFingerScrolling) {
                                    singleFingerScrolling = true
                                    oneFingerScrollAnchor = toNormPoint(downPos)
                                    oneFingerScrollAccumDp = accumDp
                                    Log.d(
                                        INPUT_TAG,
                                        "touchScroll BEGAN anchor=(${fmt(oneFingerScrollAnchor.x)},${fmt(oneFingerScrollAnchor.y)}) deltaDp=(${fmt(accumDp.x)},${fmt(accumDp.y)})",
                                    )
                                    dispatchActions(
                                        touchscreenEngine.routeSingleFingerPan(
                                            phase = GesturePhase.BEGAN,
                                            anchorNormalized = oneFingerScrollAnchor,
                                            translationDp = Point2D.ZERO,
                                            velocityDp = Point2D.ZERO,
                                            viewportSizeDp = videoSizeDp,
                                        ),
                                    )
                                    dispatchActions(
                                        touchscreenEngine.routeSingleFingerPan(
                                            phase = GesturePhase.CHANGED,
                                            anchorNormalized = oneFingerScrollAnchor,
                                            translationDp = accumDp,
                                            velocityDp = velDp,
                                            viewportSizeDp = videoSizeDp,
                                        ),
                                    )
                                } else {
                                    oneFingerScrollAccumDp = accumDp
                                    dispatchActions(
                                        touchscreenEngine.routeSingleFingerPan(
                                            phase = GesturePhase.CHANGED,
                                            anchorNormalized = oneFingerScrollAnchor,
                                            translationDp = accumDp,
                                            velocityDp = velDp,
                                            viewportSizeDp = videoSizeDp,
                                        ),
                                    )
                                }
                            }
                        }
                    }
                } finally {
                    longPressJob.cancel()
                }
            }
        },
    )
}

private const val INPUT_TAG = "VeilInput"

private fun fmt(value: Double): String = ((value * 1000.0).toInt() / 1000.0).toString()

private fun centroidOf(changes: List<PointerInputChange>): Offset {
    var sx = 0f
    var sy = 0f
    changes.forEach {
        sx += it.position.x
        sy += it.position.y
    }
    val n = changes.size.coerceAtLeast(1)
    return Offset(sx / n, sy / n)
}
