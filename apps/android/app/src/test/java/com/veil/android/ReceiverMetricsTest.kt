package com.veil.android

import com.veil.android.session.ReceiverMetrics
import com.veil.protocol.ReceiverReport
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Test

class ReceiverMetricsTest {
    @Test
    fun `computes queueDelay in milliseconds and capacity in bps with 24B wire round trip`() {
        val metrics = ReceiverMetrics()
        // Baseline packet: sent at 1_000_000 us, arrived at 1_010_000 us (offset = 10_000 us)
        metrics.recordVideoPacket(
            sentAtUs = 1_000_000uL,
            payloadByteCount = 4_000,
            tookUs = 800u,
            nowUs = 1_010_000L,
        )
        // Second packet: offset = 35_000 us -> queueDelay = (35_000 - 10_000) / 1000 = 25 ms (NOT 25000 us!)
        // Size = 20_000 B >= 16_000 B and tookUs = 2_000 us >= 1_500 us -> capacity = (20_000 * 8 * 1_000_000) / 2_000 = 80_000_000 bps
        metrics.recordVideoPacket(
            sentAtUs = 1_020_000uL,
            payloadByteCount = 20_000,
            tookUs = 2_000u,
            nowUs = 1_055_000L,
        )

        val report = metrics.drainReport(nowUs = 1_260_000L)
        assertNotNull(report)
        assertEquals(24_000uL, report!!.bytes)
        assertEquals(250u, report.milliseconds)
        assertEquals(25u, report.queueDelay)
        assertEquals(80_000_000uL, report.capacity)

        val wire = report.encode()
        assertEquals(24, wire.size)
        val decoded = ReceiverReport.decode(wire)
        assertEquals(report, decoded)

        // Draining again with no new packets returns null
        assertNull(metrics.drainReport(nowUs = 1_510_000L))
    }

    @Test
    fun `ignores capacity estimate for small or ultra-fast LAN packets`() {
        val metrics = ReceiverMetrics()
        metrics.recordVideoPacket(
            sentAtUs = 100_000uL,
            payloadByteCount = 12_000,
            tookUs = 5_000u,
            nowUs = 105_000L,
        )
        metrics.recordVideoPacket(
            sentAtUs = 120_000uL,
            payloadByteCount = 30_000,
            tookUs = 1_000u,
            nowUs = 125_000L,
        )
        val report = metrics.drainReport(nowUs = 355_000L)
        assertNotNull(report)
        assertEquals(0u, report!!.queueDelay)
        assertNull(report.capacity)
    }
}
