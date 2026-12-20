package com.veil.android

import com.veil.android.input.GestureAction
import com.veil.android.input.GesturePhase
import com.veil.android.input.Point2D
import com.veil.android.input.Size2D
import com.veil.android.input.TouchscreenGestureEngine
import com.veil.android.session.ClipboardEchoGuard
import com.veil.android.session.VeilSessionClient
import com.veil.android.storage.DisplayPreset
import com.veil.android.storage.VideoScaleMode
import com.veil.android.ui.session.SessionViewportGeometry
import com.veil.android.ui.session.UsableViewport
import com.veil.protocol.DisplaySize
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class SessionGeometryAndInputParityTest {

    @Test
    fun computeVideoRectRespectsAspectFitAndAspectFill() {
        val viewport = UsableViewport(leftPx = 0f, topPx = 0f, widthPx = 1000f, heightPx = 500f)
        val fit = SessionViewportGeometry.computeVideoRect(viewport, 1000, 1000, VideoScaleMode.ASPECT_FIT)
        assertEquals(500f, fit.width, 0.5f)
        assertEquals(500f, fit.height, 0.5f)
        assertEquals(250f, fit.left, 0.5f)
        assertEquals(0f, fit.top, 0.5f)

        val fill = SessionViewportGeometry.computeVideoRect(viewport, 1000, 1000, VideoScaleMode.ASPECT_FILL)
        assertEquals(1000f, fill.width, 0.5f)
        assertEquals(1000f, fill.height, 0.5f)
        assertEquals(0f, fill.left, 0.5f)
        assertEquals(-250f, fill.top, 0.5f)
    }

    @Test
    fun resolveSessionDisplaySizeHonorsPresets() {
        val vp = UsableViewport(0f, 0f, 1080f, 2000f)
        assertEquals(
            DisplaySize(1280, 800),
            SessionViewportGeometry.resolveSessionDisplaySize(vp, 3f, false, DisplayPreset.MAC_1280X800),
        )
        assertEquals(
            DisplaySize(1920, 1080),
            SessionViewportGeometry.resolveSessionDisplaySize(vp, 3f, false, DisplayPreset.MAC_1920X1080),
        )
        val match = SessionViewportGeometry.resolveSessionDisplaySize(vp, 3f, false, DisplayPreset.MATCH_SCREEN)
        assertTrue(match.width > 0 && match.height > match.width)
    }

    @Test
    fun touchscreenNaturalScrollingInvertsDeltaSign() {
        val naturalEngine = TouchscreenGestureEngine().apply { isNaturalScrolling = true }
        naturalEngine.handleScroll(GesturePhase.BEGAN, Point2D(0.5, 0.5), Point2D.ZERO, Point2D.ZERO, Size2D(400.0, 800.0))
        val natDelta = naturalEngine.handleScroll(GesturePhase.CHANGED, Point2D(0.5, 0.5), Point2D(0.0, 80.0), Point2D.ZERO, Size2D(400.0, 800.0))
            .filterIsInstance<GestureAction.Scroll>().single()

        val invertedEngine = TouchscreenGestureEngine().apply { isNaturalScrolling = false }
        invertedEngine.handleScroll(GesturePhase.BEGAN, Point2D(0.5, 0.5), Point2D.ZERO, Point2D.ZERO, Size2D(400.0, 800.0))
        val invDelta = invertedEngine.handleScroll(GesturePhase.CHANGED, Point2D(0.5, 0.5), Point2D(0.0, 80.0), Point2D.ZERO, Size2D(400.0, 800.0))
            .filterIsInstance<GestureAction.Scroll>().single()

        assertTrue(natDelta.dy > 0.0)
        assertEquals(-natDelta.dy, invDelta.dy, 1e-6)
    }

    @Test
    fun clipboardEchoGuardPreventsLoopbackWithinWindow() {
        var now = 1_000L
        val guard = ClipboardEchoGuard(suppressWindowMs = 1_500L) { now }
        guard.recordRemoteApplied("hello mac")
        assertFalse(guard.shouldSendLocal("hello mac"))
        assertTrue(guard.shouldSendLocal("new local text"))
        assertFalse(guard.shouldSendLocal("new local text"))
        now += 2_000L
        assertTrue(guard.shouldSendLocal("hello mac"))
    }

    @Test
    fun recoveryWindowAndBackoffScheduleMatchIos() {
        assertEquals(300, VeilSessionClient.recoveryWindowSeconds(autoReconnectAfterReboot = true))
        assertEquals(45, VeilSessionClient.recoveryWindowSeconds(autoReconnectAfterReboot = false))
        assertEquals(1, VeilSessionClient.reconnectBackoffSeconds(1))
        assertEquals(2, VeilSessionClient.reconnectBackoffSeconds(2))
        assertEquals(3, VeilSessionClient.reconnectBackoffSeconds(3))
        assertEquals(5, VeilSessionClient.reconnectBackoffSeconds(4))
        assertEquals(8, VeilSessionClient.reconnectBackoffSeconds(5))
        assertEquals(10, VeilSessionClient.reconnectBackoffSeconds(6))
        assertEquals(12, VeilSessionClient.reconnectBackoffSeconds(7))
        assertEquals(12, VeilSessionClient.reconnectBackoffSeconds(99))
    }
}
