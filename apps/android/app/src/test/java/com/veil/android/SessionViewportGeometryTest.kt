package com.veil.android

import com.veil.android.ui.session.SessionViewportGeometry
import com.veil.protocol.DisplaySize
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.math.abs

class SessionViewportGeometryTest {
    @Test
    fun `landscape phone avoids cutout and right rail with even proportional display size`() {
        val density = 3.0f
        val vp = SessionViewportGeometry.computeUsableViewport(
            rootWidthPx = 2400f,
            rootHeightPx = 1080f,
            isLandscape = true,
            isTablet = false,
            density = density,
            cutoutLeftPx = 108f,
            cutoutRightPx = 0f,
        )
        // Left clears cutout (108 + 36 = 144) vs min side (64 * 3 = 192), right keeps 192px symmetry.
        assertEquals(192f, vp.leftPx, 0.5f)
        assertEquals(2016f, vp.widthPx, 0.5f)
        assertEquals(1080f, vp.heightPx, 0.5f)

        val display = SessionViewportGeometry.evenProportionalDisplaySize(vp.widthPx, vp.heightPx, density)
        assertEquals(0, display.width % 2)
        assertEquals(0, display.height % 2)
        assertTrue(display.height >= SessionViewportGeometry.MIN_LOGICAL_SHORT_SIDE)
        val vpAspect = vp.widthPx / vp.heightPx
        val dispAspect = display.width.toFloat() / display.height.toFloat()
        assertTrue(abs(vpAspect - dispAspect) < 0.01f, "aspect drift too large: $vpAspect vs $dispAspect")

        // Fitting that virtual display back inside the usable viewport leaves zero letterbox bars.
        val fitted = SessionViewportGeometry.fitVideoRect(vp, display.width, display.height)
        assertEquals(vp.leftPx, fitted.left, 8f)
        assertEquals(vp.topPx, fitted.top, 8f)
        assertEquals(vp.widthPx, fitted.width, 16f)
        assertEquals(vp.heightPx, fitted.height, 16f)
    }

    @Test
    fun `portrait reserves status bar navigation bar and floating bottom dock`() {
        val density = 2.625f
        val vp = SessionViewportGeometry.computeUsableViewport(
            rootWidthPx = 1080f,
            rootHeightPx = 2400f,
            isLandscape = false,
            isTablet = false,
            density = density,
            statusBarTopPx = 100f,
            navBarBottomPx = 60f,
        )
        assertEquals(100f, vp.topPx, 0.5f)
        assertEquals(1080f, vp.widthPx, 0.5f)
        assertTrue(vp.bottomPx <= 2400f - 60f - SessionViewportGeometry.PORTRAIT_BOTTOM_CHROME_DP * density + 1f)

        val display = SessionViewportGeometry.evenProportionalDisplaySize(vp.widthPx, vp.heightPx, density, isTablet = false)
        assertEquals(0, display.width % 2)
        assertEquals(0, display.height % 2)
        assertTrue(display.height > display.width)
        assertTrue(display.width >= 1080, "expected Retina-sharp portrait width >= 1080, got ${display.width}")
    }

    @Test
    fun `K80 portrait and landscape produce crisp Retina virtual display sizes`() {
        val density = 2.8125f
        val portraitVp = SessionViewportGeometry.computeUsableViewport(
            rootWidthPx = 1080f,
            rootHeightPx = 2400f,
            isLandscape = false,
            isTablet = false,
            density = density,
            statusBarTopPx = 121f,
            navBarBottomPx = 45f,
        )
        val portraitDisp = SessionViewportGeometry.evenProportionalDisplaySize(
            portraitVp.widthPx,
            portraitVp.heightPx,
            density,
            isTablet = false,
        )
        assertEquals(1152, portraitDisp.width)
        assertTrue(portraitDisp.height in 2140..2160, "unexpected K80 portrait height: ${portraitDisp.height}")
        assertEquals(0, portraitDisp.height % 2)

        val landscapeVp = SessionViewportGeometry.computeUsableViewport(
            rootWidthPx = 2400f,
            rootHeightPx = 1080f,
            isLandscape = true,
            isTablet = false,
            density = density,
            cutoutLeftPx = 121f,
        )
        val landscapeDisp = SessionViewportGeometry.evenProportionalDisplaySize(
            landscapeVp.widthPx,
            landscapeVp.heightPx,
            density,
            isTablet = false,
        )
        assertEquals(1152, landscapeDisp.height)
        assertTrue(landscapeDisp.width in 2150..2200, "unexpected K80 landscape width: ${landscapeDisp.width}")
        assertEquals(0, landscapeDisp.width % 2)
    }

    @Test
    fun `significant display change ignores tiny inset jitter`() {
        assertFalse(
            SessionViewportGeometry.isSignificantDisplayChange(
                DisplaySize(1560, 822),
                DisplaySize(1568, 824),
            ),
        )
        assertTrue(
            SessionViewportGeometry.isSignificantDisplayChange(
                DisplaySize(1560, 822),
                DisplaySize(1600, 822),
            ),
        )
    }
}
