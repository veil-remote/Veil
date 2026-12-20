package com.veil.android

import com.veil.android.video.MaskDismissReason
import com.veil.android.video.MaskDismissalEvidenceMachine
import com.veil.protocol.DisplaySize
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class MaskDismissalEvidenceMachineTest {
    @Test
    fun `reconfiguration dismisses promptly after single static frame plus stability and min display`() {
        var now = 1_000L
        val machine = MaskDismissalEvidenceMachine { now }
        machine.beginReconfiguration(DisplaySize(1280, 720), settleWindowId = 42u, nowMs = now)
        assertTrue(machine.isActive)

        // Single matching frame at t=1050ms satisfies requiredConsecutiveFrames=1 on static desktops.
        machine.noteDecodedFrame(1281, 719, nowMs = 1_050L)
        assertEquals(1, machine.consecutiveMatchingFrames)

        // minDisplay=180ms (1180ms), stability=120ms from 1050ms (1170ms) -> ready at 1180ms
        assertNull(machine.pollDueActions(nowMs = 1_179L).dismissRecord)
        val dismissed = machine.pollDueActions(nowMs = 1_180L).dismissRecord
        assertNotNull(dismissed)
        assertEquals(MaskDismissReason.STABLE, dismissed!!.reason)
        assertFalse(machine.isActive)
    }

    @Test
    fun `reconfiguration accepts reasonable aspect-different frame instead of waiting for watchdog`() {
        val machine = MaskDismissalEvidenceMachine { 0L }
        machine.beginReconfiguration(DisplaySize(1560, 822), settleWindowId = 1u, nowMs = 0L)
        // Host returned FULL_DESKTOP 1920x1080 instead of exact target
        machine.noteDecodedFrame(1920, 1080, nowMs = 40L)
        assertEquals(0, machine.consecutiveMatchingFrames)
        assertEquals(1, machine.totalQualifyingFrames)

        // Dismisses at 40 + 180 = 220ms instead of stalling until 1500ms watchdog.
        assertNull(machine.pollDueActions(nowMs = 219L).dismissRecord)
        val dismissed = machine.pollDueActions(nowMs = 220L).dismissRecord
        assertNotNull(dismissed)
        assertEquals(MaskDismissReason.STABLE, dismissed!!.reason)
    }

    @Test
    fun `window launch ignores pre-confirmation frames and retries keyframes 3 times`() {
        val machine = MaskDismissalEvidenceMachine { 0L }
        machine.beginWindowLaunch(settleWindowId = 7u, hostConfirmed = false, nowMs = 0L)

        // Pre-confirmation stale frame and windowSettled must be ignored
        machine.noteDecodedFrame(1280, 720, nowMs = 50L)
        assertFalse(machine.noteHostWindowSettled(7u, 1280u, 720u, DisplaySize(1280, 720), nowMs = 60L))
        assertNull(machine.lastObservedDecodedSize)

        // Confirm launch at t=100ms
        machine.markHostLaunchConfirmed(settleWindowId = 7u, nowMs = 100L)

        // Keyframe retries at 500ms, 750ms, 1000ms (max 3) when 0 frames arrive
        assertFalse(machine.pollDueActions(nowMs = 499L).requestKeyframe)
        assertTrue(machine.pollDueActions(nowMs = 500L).requestKeyframe)
        assertTrue(machine.pollDueActions(nowMs = 750L).requestKeyframe)
        assertTrue(machine.pollDueActions(nowMs = 1_000L).requestKeyframe)
        assertFalse(machine.pollDueActions(nowMs = 1_250L).requestKeyframe)
        assertEquals(3, machine.keyframeRetriesSent)

        // Host settled arrives after confirmation with decoded frame -> 90ms paint delay
        machine.noteDecodedFrame(1440, 900, nowMs = 1_100L)
        assertTrue(machine.noteHostWindowSettled(7u, 1440u, 900u, null, nowMs = 1_110L))
        assertNull(machine.pollDueActions(nowMs = 1_199L).dismissRecord)
        val dismissed = machine.pollDueActions(nowMs = 1_200L).dismissRecord
        assertNotNull(dismissed)
        assertEquals(MaskDismissReason.HOST_SETTLED, dismissed!!.reason)
    }

    @Test
    fun `window launch falls back to 2500ms watchdog`() {
        val machine = MaskDismissalEvidenceMachine { 0L }
        machine.beginWindowLaunch(settleWindowId = 9u, hostConfirmed = false, nowMs = 0L)
        machine.markHostLaunchConfirmed(settleWindowId = 9u, nowMs = 100L)
        assertNull(machine.pollDueActions(nowMs = 2_599L).dismissRecord)
        val dismissed = machine.pollDueActions(nowMs = 2_600L).dismissRecord
        assertNotNull(dismissed)
        assertEquals(MaskDismissReason.WATCHDOG, dismissed!!.reason)
    }
}
