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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

class FinderAntiFlickerRegressionTest {
    @Test
    fun `frameSeq barrier rejects stale pre-switch frames and accepts post-switch frames`() {
        val machine = MaskDismissalEvidenceMachine { 0L }
        machine.beginWindowLaunch(settleWindowId = 101u, hostConfirmed = false, nowMs = 0L)
        machine.setMinimumQualifyingFrameSeq(50L)
        machine.markHostLaunchConfirmed(settleWindowId = 101u, nowMs = 20L)

        // Stale frames from before switch (seq 48, 49) must NOT count or dismiss
        machine.noteDecodedFrame(1152, 2150, nowMs = 40L, frameSeq = 48L)
        machine.noteDecodedFrame(1152, 2150, nowMs = 60L, frameSeq = 49L)
        assertEquals(0, machine.totalQualifyingFrames)
        assertNull(machine.pollDueActions(nowMs = 300L).dismissRecord)

        // First post-switch frame (seq 50) counts and dismisses after stability window (180ms)
        machine.noteDecodedFrame(1152, 2150, nowMs = 310L, frameSeq = 50L)
        assertEquals(1, machine.totalQualifyingFrames)
        assertNull(machine.pollDueActions(nowMs = 489L).dismissRecord)
        val dismissed = machine.pollDueActions(nowMs = 490L).dismissRecord
        assertNotNull(dismissed)
        assertEquals(MaskDismissReason.FIRST_FRAME, dismissed!!.reason)
        assertFalse(machine.isActive)
    }

    @Test
    fun `reset and new launch clear minimumQualifyingFrameSeq barrier`() {
        val machine = MaskDismissalEvidenceMachine { 0L }
        machine.beginWindowLaunch(settleWindowId = 1u, hostConfirmed = true, nowMs = 0L)
        machine.setMinimumQualifyingFrameSeq(1000L)
        machine.noteDecodedFrame(1280, 720, nowMs = 10L, frameSeq = 5L)
        assertEquals(0, machine.totalQualifyingFrames)

        machine.beginReconfiguration(DisplaySize(1280, 720), settleWindowId = 2u, nowMs = 50L)
        machine.noteDecodedFrame(1280, 720, nowMs = 60L, frameSeq = 5L)
        assertEquals(1, machine.totalQualifyingFrames)
    }

    @Test
    fun `MaskDismissalEvidenceMachine stays thread-safe under concurrent producer and poller threads`() {
        val machine = MaskDismissalEvidenceMachine { System.nanoTime() / 1_000_000L }
        val pool = Executors.newFixedThreadPool(4)
        val failure = AtomicReference<Throwable?>(null)
        val done = CountDownLatch(4)

        pool.execute {
            try {
                for (i in 0 until 400) {
                    machine.beginWindowLaunch(i.toUInt(), hostConfirmed = false, nowMs = i.toLong())
                    machine.setMinimumQualifyingFrameSeq(i.toLong())
                    machine.markHostLaunchConfirmed(i.toUInt(), nowMs = i.toLong() + 1L)
                }
            } catch (t: Throwable) {
                failure.compareAndSet(null, t)
            } finally {
                done.countDown()
            }
        }
        pool.execute {
            try {
                for (i in 0 until 400) {
                    machine.noteDecodedFrame(1152, 2150, nowMs = i.toLong() + 2L, frameSeq = i.toLong() + 1L)
                }
            } catch (t: Throwable) {
                failure.compareAndSet(null, t)
            } finally {
                done.countDown()
            }
        }
        pool.execute {
            try {
                for (i in 0 until 400) {
                    machine.noteDisplayEvent(DisplaySize(1152 + (i % 2) * 2, 2150), nowMs = i.toLong())
                    machine.nextWakeMs(nowMs = i.toLong())
                }
            } catch (t: Throwable) {
                failure.compareAndSet(null, t)
            } finally {
                done.countDown()
            }
        }
        pool.execute {
            try {
                for (i in 0 until 400) {
                    machine.pollDueActions(nowMs = i.toLong() + 5L)
                }
            } catch (t: Throwable) {
                failure.compareAndSet(null, t)
            } finally {
                done.countDown()
            }
        }

        assertTrue(done.await(10, TimeUnit.SECONDS))
        pool.shutdownNow()
        assertNull(failure.get(), "Unexpected concurrency error: ${failure.get()}")
    }
}
