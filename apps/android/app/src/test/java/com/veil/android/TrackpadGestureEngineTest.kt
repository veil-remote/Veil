package com.veil.android.input

import com.veil.protocol.MagnifyPhase
import com.veil.protocol.PointerButtons
import com.veil.protocol.ScrollGesturePhase
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.math.abs

class TrackpadGestureEngineTest {
    @Test
    fun `macOS cubic Hermite curve hits anchors and stays monotonic`() {
        assertEquals(1.15, TrackpadGestureEngine.macOSCurveGain(0.0), 1e-6)
        assertEquals(1.15, TrackpadGestureEngine.macOSCurveGain(80.0), 1e-6)
        assertEquals(1.22, TrackpadGestureEngine.macOSCurveGain(120.0), 1e-6)
        assertEquals(2.55, TrackpadGestureEngine.macOSCurveGain(550.0), 1e-6)
        assertEquals(4.75, TrackpadGestureEngine.macOSCurveGain(1600.0), 1e-6)
        assertEquals(4.75, TrackpadGestureEngine.macOSCurveGain(4000.0), 1e-6)

        var prev = TrackpadGestureEngine.macOSCurveGain(0.0)
        for (v in 1..2000) {
            val cur = TrackpadGestureEngine.macOSCurveGain(v.toDouble())
            assertTrue(cur + 1e-9 >= prev, "gain decreased at v=$v: $prev -> $cur")
            prev = cur
        }
    }

    @Test
    fun `isotropic desktop mapping guarantees 1-to-1 circularity across aspect ratios`() {
        val aspects = listOf(16.0 / 9.0, 21.0 / 9.0, 9.0 / 16.0, 4.0 / 3.0)
        for (aspect in aspects) {
            val engine = TrackpadGestureEngine()
            engine.displayAspectRatio = aspect
            engine.syncCursorPosition(Point2D(0.5, 0.5))
            engine.handleRelativeMove(GesturePhase.BEGAN, Point2D.ZERO, Point2D.ZERO, Size2D(400.0, 800.0))
            engine.handleRelativeMove(
                GesturePhase.CHANGED,
                deltaDp = Point2D(50.0, 50.0),
                velocityDp = Point2D(60.0, 0.0),
                viewportSizeDp = Size2D(400.0, 800.0),
            )
            val dxNorm = engine.smoothedCursor.x - 0.5
            val dyNorm = engine.smoothedCursor.y - 0.5
            // Equal dp motion must yield equal physical travel: dxNorm * aspect == dyNorm
            assertEquals(dxNorm * aspect, dyNorm, 1e-6, "non-isotropic for aspect=$aspect")
        }
    }

    @Test
    fun `sensitivity clamps and scales linearly`() {
        assertEquals(0.4, TrackpadGestureEngine.clampedSensitivity(0.1), 1e-9)
        assertEquals(2.0, TrackpadGestureEngine.clampedSensitivity(5.0), 1e-9)
        assertEquals(1.0, TrackpadGestureEngine.clampedSensitivity(Double.NaN), 1e-9)

        val engine = TrackpadGestureEngine()
        engine.pointerSensitivity = 1.0
        val g1 = engine.effectiveMultiplier(80.0)
        engine.pointerSensitivity = 2.0
        val g2 = engine.effectiveMultiplier(80.0)
        assertEquals(g1 * 2.0, g2, 1e-6)
    }

    @Test
    fun `asymmetric ema speed filter and gestures behave as specified`() {
        val engine = TrackpadGestureEngine()
        engine.handleRelativeMove(GesturePhase.BEGAN, Point2D.ZERO, Point2D.ZERO, Size2D(400.0, 800.0))
        engine.handleRelativeMove(GesturePhase.CHANGED, Point2D(1.0, 0.0), Point2D(100.0, 0.0), Size2D(400.0, 800.0))
        assertEquals(100.0, engine.currentFilteredSpeed, 1e-6)

        // Rising uses alpha = 0.32
        engine.handleRelativeMove(GesturePhase.CHANGED, Point2D(1.0, 0.0), Point2D(1100.0, 0.0), Size2D(400.0, 800.0))
        assertEquals(100.0 * 0.68 + 1100.0 * 0.32, engine.currentFilteredSpeed, 1e-6)

        // Falling uses alpha = 0.45
        val prev = engine.currentFilteredSpeed
        engine.handleRelativeMove(GesturePhase.CHANGED, Point2D(1.0, 0.0), Point2D(100.0, 0.0), Size2D(400.0, 800.0))
        assertEquals(prev * 0.55 + 100.0 * 0.45, engine.currentFilteredSpeed, 1e-6)

        // Tap / Double tap / Two-finger right click
        engine.handleTap(1.0)
        assertEquals(TrackpadGestureEngine.RecognizedTapKind.SINGLE, engine.lastTapKind)
        engine.handleTap(1.2)
        assertEquals(TrackpadGestureEngine.RecognizedTapKind.DOUBLE, engine.lastTapKind)
        val rightClick = engine.handleTwoFingerTap()
        assertTrue(rightClick.any { it is GestureAction.Pointer && it.buttons == PointerButtons.RIGHT })

        // Two-finger scroll + momentum
        engine.handleScroll(GesturePhase.BEGAN, Point2D.ZERO, Point2D.ZERO, Size2D(400.0, 800.0))
        engine.handleScroll(GesturePhase.CHANGED, Point2D(0.0, -40.0), Point2D.ZERO, Size2D(400.0, 800.0))
        val endScroll = engine.handleScroll(GesturePhase.ENDED, Point2D(0.0, -80.0), Point2D(0.0, -200.0), Size2D(400.0, 800.0))
        assertTrue(endScroll.any { it is GestureAction.Scroll && it.phase == ScrollGesturePhase.MOMENTUM_BEGAN })
        assertEquals(TrackpadGestureEngine.State.SCROLL_MOMENTUM, engine.state)

        // Pinch magnify cancels momentum cleanly
        val pinchBegin = engine.handlePinch(GesturePhase.BEGAN, 1.0)
        assertTrue(pinchBegin.any { it is GestureAction.Scroll && it.phase == ScrollGesturePhase.MOMENTUM_ENDED })
        assertTrue(pinchBegin.any { it is GestureAction.Magnify && it.phase == MagnifyPhase.BEGAN })
        val pinchChange = engine.handlePinch(GesturePhase.CHANGED, 1.2)
        assertTrue(pinchChange.any { it is GestureAction.Magnify && abs(it.amount - 0.2) < 1e-6 })
        engine.handlePinch(GesturePhase.ENDED, 1.2)

        // Three-finger drag + reset releases left button
        engine.handleThreeFingerDrag(GesturePhase.BEGAN, Point2D.ZERO, Point2D.ZERO, Size2D(400.0, 800.0))
        assertTrue(engine.isDragging)
        val resetActions = engine.reset()
        assertTrue(resetActions.any { it is GestureAction.Pointer && it.buttons == PointerButtons.NONE })
        assertEquals(TrackpadGestureEngine.State.IDLE, engine.state)
    }

    @Test
    fun `touchscreen stabilizes double tap and forwards pinch magnify`() {
        val touch = TouchscreenGestureEngine()
        val first = touch.handleTap(Point2D(0.40, 0.50), 1.0)
        val firstPt = first.filterIsInstance<GestureAction.Pointer>().first()
        val second = touch.handleTap(Point2D(0.42, 0.51), 1.15)
        val secondPt = second.filterIsInstance<GestureAction.Pointer>().first()
        assertEquals(TouchscreenGestureEngine.RecognizedTapKind.DOUBLE, touch.lastTapKind)
        assertEquals(firstPt.x, secondPt.x, 1e-9)
        assertEquals(firstPt.y, secondPt.y, 1e-9)

        touch.handlePinch(GesturePhase.BEGAN, Point2D(0.5, 0.5), 1.0)
        assertTrue(touch.handlePinch(GesturePhase.CHANGED, Point2D(0.5, 0.5), 1.005).isEmpty()) // deadzone
        val magnified = touch.handlePinch(GesturePhase.CHANGED, Point2D(0.5, 0.5), 1.25)
        assertTrue(magnified.any { it is GestureAction.Magnify && abs(it.amount - 0.25) < 1e-6 })
    }
}
