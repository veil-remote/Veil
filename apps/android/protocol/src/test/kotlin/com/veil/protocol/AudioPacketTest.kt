package com.veil.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * Mirrors `RelayProtocolTests.swift:461-526` for 24-byte `"PA"` framed audio packets and legacy fallbacks.
 */
class AudioPacketTest {
    @Test
    fun `5ms pcm16 packet with discontinuity round trips`() {
        val pcmPayload = ByteArray(960) { 0x3C }
        val pcm = AudioPacket(
            flags = AudioPacket.FLAG_DISCONTINUITY,
            codec = AudioWireCodec.PCM_INT16_LE,
            generation = 3u,
            channels = 2u,
            sampleFrames = 240u,
            sequence = 0x0102_0304u,
            sentAtUs = 0x0011_2233_4455_6677UL,
            captureDelayUs = 4_500u,
            payload = pcmPayload,
        )
        val encoded = pcm.encode()
        assertEquals(24 + 960, encoded.size)
        assertTrue(AudioPacket.hasMagicHeader(encoded))
        assertFalse(AudioPacket.isLegacyRawFallback(encoded))
        assertFalse(AudioPacket.hasMagicHeader(byteArrayOf(0x01, 0x02)))
        assertTrue(AudioPacket.isLegacyRawFallback(byteArrayOf(0x01, 0x02)))
        assertTrue(AudioPacket.isLegacySilenceMarker(ByteArray(0)))
        assertFalse(AudioPacket.isLegacyRawFallback(ByteArray(0)))
        assertEquals(pcm, AudioPacket.decode(encoded))
        assertTrue(AudioPacket.decode(encoded).isDiscontinuity)
        assertFalse(AudioPacket.decode(encoded).isSilence)
    }

    @Test
    fun `20ms reliable pcm16 packet exceeds datagram cap and fits reliable cap`() {
        val pcmPayload = ByteArray(960 * 2 * 2) { 0x2A }
        val pcm20ms = AudioPacket(
            flags = 0,
            codec = AudioWireCodec.PCM_INT16_LE,
            generation = 5u,
            channels = 2u,
            sampleFrames = 960u,
            sequence = 42u,
            sentAtUs = 999_000UL,
            captureDelayUs = 2_100u,
            payload = pcmPayload,
        )
        val encoded = pcm20ms.encode()
        assertEquals(24 + 3840, encoded.size)
        assertTrue(encoded.size > AudioPacket.MAX_DATAGRAM_PAYLOAD_BYTES)
        assertTrue(encoded.size <= AudioPacket.MAX_RELIABLE_PAYLOAD_BYTES)
        assertEquals(pcm20ms, AudioPacket.decode(encoded))
    }

    @Test
    fun `10ms opus and silence packets round trip`() {
        val opusPayload = ByteArray(240) { it.toByte() }
        val opus = AudioPacket(
            flags = 0,
            codec = AudioWireCodec.OPUS,
            generation = 2u,
            channels = 2u,
            sampleFrames = 480u,
            sequence = 7u,
            sentAtUs = 500_000UL,
            captureDelayUs = 1_200u,
            payload = opusPayload,
        )
        val decodedOpus = AudioPacket.decode(opus.encode())
        assertEquals(opus, decodedOpus)
        assertArrayEquals(opusPayload, decodedOpus.payload)

        val silence = AudioPacket(
            flags = AudioPacket.FLAG_SILENCE,
            codec = AudioWireCodec.OPUS,
            generation = 4u,
            channels = 2u,
            sampleFrames = 0u,
            sequence = 99u,
            sentAtUs = 123_456UL,
            captureDelayUs = 0u,
            payload = ByteArray(0),
        )
        val encodedSilence = silence.encode()
        assertEquals(24, encodedSilence.size)
        assertEquals(silence, AudioPacket.decode(encodedSilence))
        assertTrue(AudioPacket.decode(encodedSilence).isSilence)
    }

    @Test
    fun `malformed audio packets are rejected`() {
        val validPcm = AudioPacket(
            flags = AudioPacket.FLAG_DISCONTINUITY,
            codec = AudioWireCodec.PCM_INT16_LE,
            generation = 1u,
            channels = 2u,
            sampleFrames = 240u,
            sequence = 1u,
            sentAtUs = 100UL,
            captureDelayUs = 50u,
            payload = ByteArray(960) { 1 },
        ).encode()

        val validSilence = AudioPacket(
            flags = AudioPacket.FLAG_SILENCE,
            codec = AudioWireCodec.OPUS,
            generation = 1u,
            channels = 2u,
            sampleFrames = 0u,
            sequence = 2u,
            sentAtUs = 200UL,
            captureDelayUs = 0u,
            payload = ByteArray(0),
        ).encode()

        // Short header
        assertThrows(WireException::class.java) { AudioPacket.decode(ByteArray(23)) }
        // Bad magic
        val badMagic = validPcm.copyOf().also { it[0] = 0x00 }
        assertThrows(WireException::class.java) { AudioPacket.decode(badMagic) }
        // Unknown flags bit
        val badFlags = validPcm.copyOf().also { it[2] = 0x04 }
        assertThrows(WireException::class.java) { AudioPacket.decode(badFlags) }
        // Unknown codec
        val badCodec = validPcm.copyOf().also { it[3] = 0x09 }
        assertThrows(WireException::class.java) { AudioPacket.decode(badCodec) }
        // Invalid channel count (0 or 3)
        val badCh0 = validPcm.copyOf().also { it[5] = 0 }
        assertThrows(WireException::class.java) { AudioPacket.decode(badCh0) }
        val badCh3 = validPcm.copyOf().also { it[5] = 3 }
        assertThrows(WireException::class.java) { AudioPacket.decode(badCh3) }
        // Truncated PCM16 payload
        assertThrows(WireException::class.java) { AudioPacket.decode(validPcm.copyOfRange(0, validPcm.size - 2)) }
        // Non-empty silence payload
        assertThrows(WireException::class.java) { AudioPacket.decode(validSilence + byteArrayOf(0x01)) }
        // Silence with non-zero sampleFrames
        val badSilenceFrames = validSilence.copyOf().also { it[7] = 1 }
        assertThrows(WireException::class.java) { AudioPacket.decode(badSilenceFrames) }
    }
}
