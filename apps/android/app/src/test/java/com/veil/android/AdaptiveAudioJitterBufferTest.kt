package com.veil.android

import com.veil.android.audio.AdaptiveAudioJitterBuffer
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioPacket
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class AdaptiveAudioJitterBufferTest {
    private fun pcmChunk(ms: Int, sample: Short = 1000): ByteArray {
        val frames = ms * AdaptiveAudioJitterBuffer.FRAMES_PER_MS
        val bytes = ByteArray(frames * AdaptiveAudioJitterBuffer.BYTES_PER_FRAME)
        val lo = (sample.toInt() and 0xFF).toByte()
        val hi = ((sample.toInt() ushr 8) and 0xFF).toByte()
        for (f in 0 until frames) {
            val base = f * 4
            bytes[base] = lo
            bytes[base + 1] = hi
            bytes[base + 2] = lo
            bytes[base + 3] = hi
        }
        return bytes
    }

    @Test
    fun `quality priority primes to 160ms and stays stable inside deadband`() {
        val jb = AdaptiveAudioJitterBuffer(AudioDeliveryMode.QUALITY_PRIORITY)
        jb.configure(AudioDeliveryMode.QUALITY_PRIORITY, generation = 1u)

        // Push 140ms — still below 160ms target, reads silence
        repeat(7) { seq ->
            assertTrue(jb.pushPacket(1u, seq.toUInt(), 0, pcmChunk(20, 500)))
        }
        val out = ByteArray(10 * AdaptiveAudioJitterBuffer.BYTES_PER_MS)
        jb.readPcm16(out)
        assertTrue(out.all { it == 0.toByte() })
        assertTrue(jb.stats().isPriming)

        // Push one more 20ms packet -> 160ms, unprimes cleanly
        assertTrue(jb.pushPacket(1u, 7u, 0, pcmChunk(20, 500)))
        jb.readPcm16(out)
        assertFalse(jb.stats().isPriming)
        assertTrue(out.any { it != 0.toByte() })
        assertEquals(150.0, jb.stats().bufferedMs, 1e-6)
        assertEquals(0L, jb.stats().droppedOverflow)

        // Push 30ms -> 180ms (still inside 160 +/- 25 deadband) -> zero drops
        assertTrue(jb.pushPacket(1u, 8u, 0, pcmChunk(30, 500)))
        assertEquals(0L, jb.stats().droppedOverflow)
        assertEquals(180.0, jb.stats().bufferedMs, 1e-6)

        // Push 220ms -> 400ms (> hardMax 360ms) -> trims down cleanly
        assertTrue(jb.pushPacket(1u, 9u, 0, pcmChunk(220, 500)))
        assertTrue(jb.stats().droppedOverflow > 0L)
        assertEquals(160.0, jb.stats().bufferedMs, 1e-6)
    }

    @Test
    fun `generation mismatch drops stale packets and accepts new generation without flag`() {
        val jb = AdaptiveAudioJitterBuffer(AudioDeliveryMode.QUALITY_PRIORITY)
        jb.configure(AudioDeliveryMode.QUALITY_PRIORITY, generation = 2u)

        // Pre-seed generation 2
        assertTrue(jb.pushPacket(2u, 0u, 0, pcmChunk(40, 1200)))
        // Stale packet from generation 1 is rejected
        assertFalse(jb.pushPacket(1u, 99u, 0, pcmChunk(20, 1200)))
        assertEquals(1L, jb.stats().droppedOldGeneration)

        // Switch to generation 3 (sets pendingGenerationDiscontinuity = true)
        jb.configure(AudioDeliveryMode.QUALITY_PRIORITY, generation = 3u)
        // Old gen 2 rejected
        assertFalse(jb.pushPacket(2u, 1u, 0, pcmChunk(20, 1200)))
        assertEquals(2L, jb.stats().droppedOldGeneration)

        // First packet of gen 3 without explicit FLAG_DISCONTINUITY resets old gen-2 tail cleanly
        assertTrue(jb.pushPacket(3u, 0u, flags = 0, pcm16Le = pcmChunk(20, 800)))
        assertEquals(20.0, jb.stats().bufferedMs, 1e-6)
    }

    @Test
    fun `discontinuity and silence reset buffer with micro fade-out`() {
        val jb = AdaptiveAudioJitterBuffer(AudioDeliveryMode.LOW_LATENCY)
        jb.configure(AudioDeliveryMode.LOW_LATENCY, generation = 1u)
        assertEquals(35, jb.stats().targetMs)

        jb.pushPacket(1u, 0u, 0, pcmChunk(40, 10_000))
        val out = ByteArray(10 * AdaptiveAudioJitterBuffer.BYTES_PER_MS)
        jb.readPcm16(out) // unprimes & sets lastOutput sample to 10_000
        assertFalse(jb.stats().isPriming)

        // Silence clears buffer and arms micro-fade-out
        jb.pushPacket(1u, 1u, AudioPacket.FLAG_SILENCE, ByteArray(0))
        assertEquals(0.0, jb.stats().bufferedMs, 1e-6)
        assertTrue(jb.stats().isPriming)

        val fade = ByteArray(10 * AdaptiveAudioJitterBuffer.BYTES_PER_MS)
        jb.readPcm16(fade)
        val firstLeft = ((fade[0].toInt() and 0xFF) or (fade[1].toInt() shl 8)).toShort().toInt()
        val lastLeft = ((fade[fade.size - 4].toInt() and 0xFF) or (fade[fade.size - 3].toInt() shl 8)).toShort().toInt()
        assertTrue(firstLeft > 0 && firstLeft < 10_000, "expected smooth fade-out start, got $firstLeft")
        assertEquals(0, lastLeft)

        // Discontinuity resets buffer cleanly
        jb.pushPacket(1u, 2u, 0, pcmChunk(60, 2000))
        jb.pushPacket(1u, 3u, AudioPacket.FLAG_DISCONTINUITY, pcmChunk(20, 3000))
        assertEquals(20.0, jb.stats().bufferedMs, 1e-6)
    }

    @Test
    fun `reset with clearGeneration forgets previous session generation`() {
        val jb = AdaptiveAudioJitterBuffer(AudioDeliveryMode.QUALITY_PRIORITY)
        jb.configure(AudioDeliveryMode.QUALITY_PRIORITY, generation = 5u)
        assertTrue(jb.pushPacket(5u, 0u, 0, pcmChunk(20, 1200)))
        jb.reset(clearGeneration = true)
        assertEquals(null, jb.stats().activeGeneration)
        // Fresh session generation=1 must be accepted without being dropped as stale!
        jb.configure(AudioDeliveryMode.QUALITY_PRIORITY, generation = 1u)
        assertTrue(jb.pushPacket(1u, 0u, 0, pcmChunk(20, 900)))
        assertEquals(20.0, jb.stats().bufferedMs, 1e-6)
    }
}
