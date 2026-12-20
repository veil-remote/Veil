package com.veil.android.session

import com.veil.protocol.ReceiverReport

/**
 * Tracks arriving video packets and produces 250ms 24-byte [ReceiverReport] payloads (`Protocol/v1.md` §5.3 & §7).
 * 1:1 port of iOS `ReceiverMetrics.swift`.
 */
class ReceiverMetrics {
    private var windowBytes: Long = 0L
    private var windowStartUs: Long? = null
    private var minClockOffsetUs: Long? = null
    private var lastQueueDelayMs: Long = 0L
    private var lastCapacityBps: ULong? = null

    @Synchronized
    fun reset() {
        windowBytes = 0L
        windowStartUs = null
        minClockOffsetUs = null
        lastQueueDelayMs = 0L
        lastCapacityBps = null
    }

    @Synchronized
    fun recordVideoPacket(
        sentAtUs: ULong,
        payloadByteCount: Int,
        tookUs: UInt,
        nowUs: Long = monotonicNowUs(),
    ) {
        if (windowStartUs == null) {
            windowStartUs = nowUs
        }
        windowBytes += maxOf(0, payloadByteCount).toLong()

        val rawOffset = nowUs - sentAtUs.toLong()
        val baseline = minClockOffsetUs
        if (baseline != null) {
            if (rawOffset < baseline) {
                minClockOffsetUs = rawOffset
                lastQueueDelayMs = 0L
            } else {
                lastQueueDelayMs = maxOf(0L, (rawOffset - baseline) / 1000L)
            }
        } else {
            minClockOffsetUs = rawOffset
            lastQueueDelayMs = 0L
        }

        if (payloadByteCount >= 16_000 && tookUs >= 1_500u) {
            val bits = payloadByteCount.toULong() * 8UL
            val bps = (bits * 1_000_000UL) / tookUs.toULong()
            lastCapacityBps = bps
        }
    }

    @Synchronized
    fun drainReport(nowUs: Long = monotonicNowUs()): ReceiverReport? {
        val start = windowStartUs
        if (windowBytes <= 0L || start == null) {
            windowStartUs = nowUs
            return null
        }
        val elapsedMs = maxOf(1L, if (nowUs >= start) (nowUs - start) / 1000L else 0L)
        val report = ReceiverReport(
            bytes = windowBytes.toULong(),
            milliseconds = elapsedMs.coerceAtMost(UInt.MAX_VALUE.toLong()).toUInt(),
            queueDelay = lastQueueDelayMs.coerceAtMost(UInt.MAX_VALUE.toLong()).toUInt(),
            capacity = lastCapacityBps,
        )
        windowBytes = 0L
        windowStartUs = nowUs
        lastCapacityBps = null
        return report
    }

    companion object {
        fun monotonicNowUs(): Long = System.nanoTime() / 1_000L
    }
}
