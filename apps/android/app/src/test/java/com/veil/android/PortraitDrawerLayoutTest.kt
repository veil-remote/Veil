package com.veil.android

import com.veil.android.ui.library.PortraitDrawerDetent
import com.veil.android.ui.library.PortraitDrawerSafeArea
import com.veil.android.ui.library.PortraitWindowReflowPlanner
import com.veil.android.ui.library.groupLauncherWindows
import com.veil.android.ui.theme.VeilSpringPhysics
import com.veil.protocol.LauncherWindow
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class PortraitDrawerLayoutTest {
    @Test
    fun `top safe area clears REDMI K80 cutout and HyperOS notification gesture strip`() {
        // K80 metrics: statusBars=43.0dp, displayCutout=43.0dp, mandatorySystemGestures=55.1dp
        val k80Inset = PortraitDrawerSafeArea.computeTopSafeInsetDp(
            statusBarTopDp = 43.0f,
            cutoutTopDp = 43.0f,
            mandatoryGesturesTopDp = 55.1f,
        )
        assertEquals(67.1f, k80Inset, 0.05f)
        assertEquals(0f, PortraitDrawerSafeArea.interpolatedTopSpacerDp(0f, false, k80Inset))
        assertEquals(k80Inset, PortraitDrawerSafeArea.interpolatedTopSpacerDp(1f, false, k80Inset))
        assertEquals(k80Inset, PortraitDrawerSafeArea.interpolatedTopSpacerDp(0.2f, true, k80Inset))
    }

    @Test
    fun `drawer grabber spacing is tightened and drawer background is solid pure black across detents`() {
        assertTrue(PortraitDrawerSafeArea.GRABBER_HIT_HEIGHT_DP <= 22f)
        assertEquals(
            com.veil.android.ui.theme.VeilColors.PureBlack,
            com.veil.android.ui.theme.VeilColors.bottomDrawerGlassColor(0f),
        )
        assertEquals(
            com.veil.android.ui.theme.VeilColors.PureBlack,
            com.veil.android.ui.theme.VeilColors.bottomDrawerGlassColor(0.5f),
        )
        assertEquals(
            com.veil.android.ui.theme.VeilColors.PureBlack,
            com.veil.android.ui.theme.VeilColors.bottomDrawerGlassColor(1f),
        )
    }

    @Test
    fun `reflow planner switches between 1 row peek and 2 row large with grouping and stacking`() {
        val windows = listOf(
            LauncherWindow(1u, 10, "Tab 1", "Safari", "/Applications/Safari.app", 1200.0, 800.0),
            LauncherWindow(2u, 10, "Tab 2", "Safari", "/Applications/Safari.app", 1200.0, 800.0),
            LauncherWindow(3u, 10, "Tab 3", "Safari", "/Applications/Safari.app", 1200.0, 800.0),
            LauncherWindow(4u, 10, "Tab 4", "Safari", "/Applications/Safari.app", 1200.0, 800.0),
            LauncherWindow(5u, 20, "UltraWide", "Code", "/Applications/Code.app", 4000.0, 1000.0),
            LauncherWindow(6u, 30, "Narrow", "Notes", "/Applications/Notes.app", 300.0, 1200.0),
        )
        val groups = groupLauncherWindows(windows, activeWindowId = 6u, query = "")
        // Multi-window group first (Safari=4), then active (Notes), then Code
        assertEquals(listOf("Safari", "Notes", "Code"), groups.map { it.appName })

        // Aspect clamping [0.58, 2.35] at 96dp height
        assertEquals(96f * 2.35f, PortraitWindowReflowPlanner.tileWidthDp(windows[4]), 0.5f)
        assertEquals(96f * 0.58f, PortraitWindowReflowPlanner.tileWidthDp(windows[5]), 0.5f)

        // Hysteresis between 1 and 2 rows
        assertEquals(1, PortraitWindowReflowPlanner.resolveTargetRows(0.65f, false, currentRows = 1))
        assertEquals(2, PortraitWindowReflowPlanner.resolveTargetRows(0.75f, false, currentRows = 1))
        assertEquals(2, PortraitWindowReflowPlanner.resolveTargetRows(0.65f, false, currentRows = 2))
        assertEquals(1, PortraitWindowReflowPlanner.resolveTargetRows(0.50f, false, currentRows = 2))
        assertEquals(2, PortraitWindowReflowPlanner.resolveTargetRows(0.10f, true, currentRows = 1))

        // .peek (1 row): Safari collapses to 1 stack card with 4 overflow windows
        val peekPlan = PortraitWindowReflowPlanner.plan(groups, targetRows = 1)
        assertEquals(1, peekPlan.effectiveRows)
        assertTrue(peekPlan.groups.first().isStackCollapsed)
        assertEquals(4, peekPlan.groups.first().tiles.single().overflowWindows.size)

        // .large (2 rows): groups flow into 2 distinct Y lanes
        val largePlan = PortraitWindowReflowPlanner.plan(groups, targetRows = 2)
        assertEquals(2, largePlan.effectiveRows)
        val distinctYs = largePlan.groups.map { it.yDp }.distinct()
        assertEquals(2, distinctYs.size)
        assertTrue(largePlan.canvasHeightDp > peekPlan.canvasHeightDp)

        // Expanding Safari reveals all 4 windows and enables collapse pill
        val expandedPlan = PortraitWindowReflowPlanner.plan(
            groups = groups,
            targetRows = 2,
            expandedGroupKeys = setOf(groups.first().key),
        )
        val safariGroup = expandedPlan.groups.first()
        assertFalse(safariGroup.isStackCollapsed)
        assertTrue(safariGroup.canCollapseStack)
        assertEquals(4, safariGroup.tiles.size)
    }

    @Test
    fun `settlePortraitDrawerFromClosed opens smoothly on upward drag instead of snapping closed`() {
        val peekTopY = 1320f
        val startY = 2160f
        // Pulling up 200px slowly should settle at PEEK (not CLOSED!)
        assertEquals(
            PortraitDrawerDetent.PEEK,
            VeilSpringPhysics.settlePortraitDrawerFromClosed(
                currentY = startY - 200f,
                startY = startY,
                velocityYPxPerSec = -200f,
                peekTopY = peekTopY,
                openDistanceThresholdPx = 135f,
                openVelocityThresholdPx = 1180f,
                largeVelocityThresholdPx = 3375f,
            ),
        )
        // Fast upward flick opens directly to LARGE
        assertEquals(
            PortraitDrawerDetent.LARGE,
            VeilSpringPhysics.settlePortraitDrawerFromClosed(
                currentY = startY - 120f,
                startY = startY,
                velocityYPxPerSec = -4000f,
                peekTopY = peekTopY,
                openDistanceThresholdPx = 135f,
                openVelocityThresholdPx = 1180f,
                largeVelocityThresholdPx = 3375f,
            ),
        )
        // Tiny upward nudge below threshold settles back to CLOSED
        assertEquals(
            PortraitDrawerDetent.CLOSED,
            VeilSpringPhysics.settlePortraitDrawerFromClosed(
                currentY = startY - 30f,
                startY = startY,
                velocityYPxPerSec = 0f,
                peekTopY = peekTopY,
                openDistanceThresholdPx = 135f,
                openVelocityThresholdPx = 1180f,
                largeVelocityThresholdPx = 3375f,
            ),
        )
    }
}
