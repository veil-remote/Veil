package com.veil.android

import com.veil.android.ui.session.ClickFeedbackKind
import com.veil.android.ui.session.ClickFeedbackState
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class ClickFeedbackStateTest {
    @Test
    fun `emits clamps and caps active click dots`() {
        var clock = 1_000_000_000L
        val state = ClickFeedbackState(maxDots = 3, clockNs = { clock })
        assertFalse(state.hasActive)

        state.emit(-0.5f, 1.5f, ClickFeedbackKind.LEFT_TAP)
        assertTrue(state.hasActive)
        val first = state.snapshotDots().single()
        assertEquals(0f, first.normalizedX)
        assertEquals(1f, first.normalizedY)
        assertEquals(ClickFeedbackKind.LEFT_TAP, first.kind)

        clock += 10_000_000L
        state.emit(0.2f, 0.3f, ClickFeedbackKind.RIGHT_CLICK)
        clock += 10_000_000L
        state.emit(0.4f, 0.5f, ClickFeedbackKind.LONG_PRESS)
        clock += 10_000_000L
        state.emit(0.8f, 0.9f, ClickFeedbackKind.LEFT_TAP)

        val dots = state.snapshotDots()
        assertEquals(3, dots.size)
        assertEquals(ClickFeedbackKind.RIGHT_CLICK, dots.first().kind)
        assertEquals(0.8f, dots.last().normalizedX)
    }

    @Test
    fun `sampleDot expands smoothly fades to zero and expires cleanly`() {
        val state = ClickFeedbackState(clockNs = { 0L })
        state.emit(0.5f, 0.5f, ClickFeedbackKind.RIGHT_CLICK, nowNs = 100L)
        val dot = state.snapshotDots().single()

        val start = ClickFeedbackState.sampleDot(dot, 100L)
        val mid = ClickFeedbackState.sampleDot(dot, 100L + ClickFeedbackState.RIGHT_CLICK_DURATION_NS / 2)
        val expired = ClickFeedbackState.sampleDot(dot, 100L + ClickFeedbackState.RIGHT_CLICK_DURATION_NS)

        assertNotNull(start)
        assertNotNull(mid)
        assertNull(expired)
        assertTrue(start!!.isAccent)
        assertTrue(mid!!.ringRadiusDp > start.ringRadiusDp)
        assertTrue(mid.coreRadiusDp > start.coreRadiusDp)
        assertTrue(mid.ringAlpha < start.ringAlpha)
        assertTrue(mid.coreFillAlpha < start.coreFillAlpha)

        state.pruneExpired(100L + ClickFeedbackState.RIGHT_CLICK_DURATION_NS)
        assertFalse(state.hasActive)
        assertTrue(state.snapshotDots().isEmpty())
    }
}
