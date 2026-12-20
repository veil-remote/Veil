package com.veil.android

import androidx.compose.ui.unit.dp
import com.veil.android.storage.ShortcutSlot
import com.veil.android.ui.shortcuts.CutoutRectDp
import com.veil.android.ui.shortcuts.resolveAndroidShortcutSlots
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class SideShortcutGeometryTest {
    @Test
    fun `returns null in portrait and on tablet height`() {
        assertNull(
            resolveAndroidShortcutSlots(
                screenW = 393.dp,
                screenH = 852.dp,
                cutoutLeftRectDp = null,
                cutoutRightRectDp = null,
                safeLeftInset = 0.dp,
                safeRightInset = 0.dp,
            ),
        )
        assertNull(
            resolveAndroidShortcutSlots(
                screenW = 1024.dp,
                screenH = 768.dp,
                cutoutLeftRectDp = null,
                cutoutRightRectDp = null,
                safeLeftInset = 0.dp,
                safeRightInset = 0.dp,
            ),
        )
        assertNull(
            resolveAndroidShortcutSlots(
                screenW = 900.dp,
                screenH = 500.dp,
                cutoutLeftRectDp = null,
                cutoutRightRectDp = null,
                safeLeftInset = 0.dp,
                safeRightInset = 0.dp,
            ),
        )
    }

    @Test
    fun `centered left cutout reserves 10dp channel and 8dp inter-slot gap`() {
        val cutout = CutoutRectDp(left = 0f, top = 166.5f, right = 42f, bottom = 226.5f) // height=60, centerY=196.5
        val geo = resolveAndroidShortcutSlots(
            screenW = 852.dp,
            screenH = 393.dp,
            cutoutLeftRectDp = cutout,
            cutoutRightRectDp = null,
            safeLeftInset = 44.dp,
            safeRightInset = 0.dp,
        )
        assertNotNull(geo)
        geo!!
        assertFalse(geo.isTrailing)
        assertTrue(geo.hasCenteredCutout)
        assertEquals(40.dp, geo.diameter)
        assertEquals(50.dp, geo.laneWidth)
        // Top gap between topInner bottom edge and cutout top is >= 10dp
        assertTrue(cutout.top - (geo.topInnerY.value + geo.diameter.value) >= 9.9f)
        // Bottom gap between cutout bottom and bottomInner top edge is >= 10dp
        assertTrue(geo.bottomInnerY.value - cutout.bottom >= 9.9f)
        // Inter-slot gaps are 8dp
        assertEquals(8f, geo.topInnerY.value - (geo.topOuterY.value + geo.diameter.value), 0.01f)
        assertEquals(8f, geo.bottomOuterY.value - (geo.bottomInnerY.value + geo.diameter.value), 0.01f)
    }

    @Test
    fun `centered right cutout marks trailing and shifts right rail orthogonally`() {
        val rightCutout = CutoutRectDp(left = 810f, top = 166.5f, right = 852f, bottom = 226.5f)
        val geo = resolveAndroidShortcutSlots(
            screenW = 852.dp,
            screenH = 393.dp,
            cutoutLeftRectDp = null,
            cutoutRightRectDp = rightCutout,
            safeLeftInset = 0.dp,
            safeRightInset = 48.dp,
        )
        assertNotNull(geo)
        geo!!
        assertTrue(geo.isTrailing)
        assertTrue(geo.hasCenteredCutout)
        assertEquals(54.dp, geo.laneWidth)
        assertTrue(geo.originX.value > 790f)
        assertTrue(geo.trailingRailEndMargin(48.dp) >= geo.laneWidth + 4.dp)
        // Slot Y ordering strictly ascending
        assertTrue(geo.yForSlot(ShortcutSlot.TOP_OUTER) < geo.yForSlot(ShortcutSlot.TOP_INNER))
        assertTrue(geo.yForSlot(ShortcutSlot.TOP_INNER) < geo.yForSlot(ShortcutSlot.BOTTOM_INNER))
        assertTrue(geo.yForSlot(ShortcutSlot.BOTTOM_INNER) < geo.yForSlot(ShortcutSlot.BOTTOM_OUTER))
    }

    @Test
    fun `off-center corner cutout anchors left midline and shifts clear of cutout`() {
        val topLeftCutout = CutoutRectDp(left = 8f, top = 8f, right = 38f, bottom = 120f)
        val geo = resolveAndroidShortcutSlots(
            screenW = 852.dp,
            screenH = 393.dp,
            cutoutLeftRectDp = topLeftCutout,
            cutoutRightRectDp = null,
            safeLeftInset = 0.dp,
            safeRightInset = 0.dp,
        )
        assertNotNull(geo)
        geo!!
        assertFalse(geo.isTrailing)
        assertFalse(geo.hasCenteredCutout)
        assertEquals(12.dp, geo.originX)
        assertTrue(geo.topOuterY.value >= topLeftCutout.bottom + 10f - 0.01f)
    }

    @Test
    fun `no cutout anchors left midline with diameter tiers 38 40 42`() {
        val small = resolveAndroidShortcutSlots(812.dp, 375.dp, null, null, 0.dp, 0.dp)!!
        val medium = resolveAndroidShortcutSlots(852.dp, 393.dp, null, null, 0.dp, 0.dp)!!
        val large = resolveAndroidShortcutSlots(932.dp, 430.dp, null, null, 0.dp, 0.dp)!!
        assertEquals(38.dp, small.diameter)
        assertEquals(40.dp, medium.diameter)
        assertEquals(42.dp, large.diameter)
        assertEquals(12.dp, medium.originX)
        assertFalse(medium.isTrailing)
        assertFalse(medium.hasCenteredCutout)
        // Central group gap = 12dp
        assertEquals(12f, medium.bottomInnerY.value - (medium.topInnerY.value + medium.diameter.value), 0.01f)
        assertEquals(8f, medium.topInnerY.value - (medium.topOuterY.value + medium.diameter.value), 0.01f)
    }
}
