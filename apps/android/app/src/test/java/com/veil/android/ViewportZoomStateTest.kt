package com.veil.android

import androidx.compose.ui.geometry.Offset
import com.veil.android.storage.InputMode
import com.veil.android.ui.session.SessionViewportGeometry
import com.veil.android.ui.session.TwoFingerGestureClassifier
import com.veil.android.ui.session.TwoFingerRoute
import com.veil.android.ui.session.UsableViewport
import com.veil.android.ui.session.VideoRectPx
import com.veil.android.ui.session.ViewportZoomMath
import com.veil.android.ui.session.ViewportZoomTransform
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class ViewportZoomStateTest {
    private val viewport = UsableViewport(leftPx = 0f, topPx = 100f, widthPx = 1080f, heightPx = 1920f)
    private val baseRect = VideoRectPx(left = 0f, top = 460f, width = 1080f, height = 1200f)

    @Test
    fun `symmetric in-place pinch unlocks via pinchSlopPx even when midpoint does not move`() {
        val routeFullDesktop = TwoFingerGestureClassifier.classify(
            panDistPx = 0.0,
            distDeltaPx = 42.0,
            scaleRatio = 1.25,
            tapSlopPx = 36.0,
            pinchSlopPx = 33.0,
            localViewportZoomEnabled = true,
            isViewportZoomed = false,
            inputMode = InputMode.TOUCHSCREEN,
        )
        assertEquals(TwoFingerRoute.LOCAL_ZOOM, routeFullDesktop)

        val routeSingleApp = TwoFingerGestureClassifier.classify(
            panDistPx = 0.0,
            distDeltaPx = 42.0,
            scaleRatio = 1.25,
            tapSlopPx = 36.0,
            pinchSlopPx = 33.0,
            localViewportZoomEnabled = false,
            isViewportZoomed = false,
            inputMode = InputMode.TOUCHSCREEN,
        )
        assertEquals(TwoFingerRoute.REMOTE_PINCH, routeSingleApp)

        val undecided = TwoFingerGestureClassifier.classify(
            panDistPx = 5.0,
            distDeltaPx = 10.0,
            scaleRatio = 1.02,
            tapSlopPx = 36.0,
            pinchSlopPx = 33.0,
            localViewportZoomEnabled = true,
            isViewportZoomed = false,
            inputMode = InputMode.TOUCHSCREEN,
        )
        assertEquals(TwoFingerRoute.UNDECIDED, undecided)
    }

    @Test
    fun `zoomed two-finger drag pans locally in touchscreen mode but scrolls remotely in trackpad mode`() {
        assertEquals(
            TwoFingerRoute.LOCAL_PAN,
            TwoFingerGestureClassifier.classify(
                panDistPx = 60.0,
                distDeltaPx = 2.0,
                scaleRatio = 1.01,
                tapSlopPx = 36.0,
                pinchSlopPx = 33.0,
                localViewportZoomEnabled = true,
                isViewportZoomed = true,
                inputMode = InputMode.TOUCHSCREEN,
            ),
        )
        assertEquals(
            TwoFingerRoute.REMOTE_SCROLL,
            TwoFingerGestureClassifier.classify(
                panDistPx = 60.0,
                distDeltaPx = 2.0,
                scaleRatio = 1.01,
                tapSlopPx = 36.0,
                pinchSlopPx = 33.0,
                localViewportZoomEnabled = true,
                isViewportZoomed = true,
                inputMode = InputMode.TRACKPAD,
            ),
        )
    }

    @Test
    fun `pinch clamps scale to 1x-4x and keeps anchor pixel aligned under touch coordinate normalization`() {
        val anchor = Offset(270f, 760f) // top-left quarter of baseRect
        val (beforeNx, beforeNy) = SessionViewportGeometry.normalizeTouchToVideo(anchor.x, anchor.y, baseRect)

        val zoomed = ViewportZoomMath.applyPinchAndPan(
            prev = ViewportZoomTransform.IDENTITY,
            baseRect = baseRect,
            viewport = viewport,
            prevCentroid = anchor,
            newCentroid = anchor,
            scaleFactor = 2.5f,
        )
        assertEquals(2.5f, zoomed.scale, 0.001f)
        assertTrue(zoomed.isZoomed)
        assertEquals("2.5×", zoomed.badgeText())

        val activeRect = ViewportZoomMath.computeActiveVideoRect(baseRect, zoomed)
        val (afterNx, afterNy) = SessionViewportGeometry.normalizeTouchToVideo(anchor.x, anchor.y, activeRect)
        assertEquals(beforeNx, afterNx, 0.005)
        assertEquals(beforeNy, afterNy, 0.005)

        // Clamped max scale 4.0x
        val maxZoom = ViewportZoomMath.applyPinchAndPan(
            prev = zoomed,
            baseRect = baseRect,
            viewport = viewport,
            prevCentroid = anchor,
            newCentroid = anchor,
            scaleFactor = 5.0f,
        )
        assertEquals(4.0f, maxZoom.scale, 0.001f)
    }

    @Test
    fun `pan clamps strictly within scaled frame bounds and centers axis smaller than viewport`() {
        // At 1.2x scale: scaledW=1296 (>1080 -> maxPanX=108), scaledH=1440 (<1920 -> maxPanY=0)
        val (cx, cy) = ViewportZoomMath.clampPan(
            scale = 1.2f,
            panX = 500f,
            panY = -300f,
            baseRect = baseRect,
            viewport = viewport,
        )
        assertEquals(108f, cx, 0.1f)
        assertEquals(0f, cy, 0.1f)

        val identity = ViewportZoomMath.applyPan(ViewportZoomTransform.IDENTITY, baseRect, viewport, 50f, 50f)
        assertFalse(identity.isZoomed)
        assertTrue(identity.isIdentity)
    }

    @Test
    fun `trackpad edge auto-pan follows cursor entering inner 14 percent edge band`() {
        val zoomed = ViewportZoomTransform(scale = 2.0f, panX = 0f, panY = 0f)
        val moved = ViewportZoomMath.applyTrackpadEdgeAutoPan(
            prev = zoomed,
            baseRect = baseRect,
            viewport = viewport,
            cursorNorm = Offset(0.05f, 0.5f), // far left edge
        )
        assertTrue(moved.panX > 0f) // panned video rightward to bring left side into view
        assertEquals(0f, moved.panY, 0.1f)
    }
}
