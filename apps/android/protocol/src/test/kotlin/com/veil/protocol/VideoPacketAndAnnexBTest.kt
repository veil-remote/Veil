package com.veil.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.ByteArrayOutputStream

class VideoPacketAndAnnexBTest {
    private fun hvccStream(vararg units: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        for (unit in units) {
            out.writeU32(unit.size.toUInt())
            out.write(unit)
        }
        return out.toByteArray()
    }

    @Test
    fun `video packet round trip and malformed checks`() {
        val vps = byteArrayOf(0x40, 0x01, 0x0C) // (0x40 >> 1) & 0x3F = 32
        val sps = byteArrayOf(0x42, 0x01, 0x01, 0x60) // 33
        val pps = byteArrayOf(0x44, 0x01, 0xC0.toByte()) // 34
        val idr = byteArrayOf(0x26, 0x01, 0xAF.toByte(), 0x09) // 19

        val packet = VideoPacket(
            keyframe = true,
            sequence = 0x0A0B_0C0Du,
            sentAt = 0x0102_0304_0506_0708UL,
            nalUnits = hvccStream(vps, sps, pps, idr),
        )
        val encoded = packet.encode()
        assertArrayEquals(
            byteArrayOf(1, 0x0A, 0x0B, 0x0C, 0x0D, 1, 2, 3, 4, 5, 6, 7, 8),
            encoded.copyOfRange(0, 13),
        )
        val decoded = VideoPacket.decode(encoded)
        assertEquals(packet, decoded)
        val units = decoded.units()
        assertEquals(4, units.size)
        assertArrayEquals(vps, units[0])
        assertArrayEquals(sps, units[1])
        assertArrayEquals(pps, units[2])
        assertArrayEquals(idr, units[3])

        val header = byteArrayOf(1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0)
        assertThrows(WireException::class.java) { VideoPacket.decode(byteArrayOf(1, 2, 3)) }
        assertThrows(WireException::class.java) { VideoPacket.decode(header) }
        assertThrows(WireException::class.java) { VideoPacket.decode(header + byteArrayOf(0, 0, 0, 0)) }
        assertThrows(WireException::class.java) { VideoPacket.decode(header + byteArrayOf(0, 0, 0, 5, 1, 2)) }
    }

    @Test
    fun `in-place hvcc to annex-b conversion detects hevc vps sps pps with zero copy`() {
        val vps = byteArrayOf(0x40, 0x01, 0x0C) // 32
        val sps = byteArrayOf(0x42, 0x01, 0x01, 0x60) // 33
        val pps = byteArrayOf(0x44, 0x01, 0xC0.toByte()) // 34
        val idr = byteArrayOf(0x26, 0x01, 0xAF.toByte(), 0x09) // 19
        val buffer = hvccStream(vps, sps, pps, idr)

        val expected = byteArrayOf(
            0, 0, 0, 1, *vps,
            0, 0, 0, 1, *sps,
            0, 0, 0, 1, *pps,
            0, 0, 0, 1, *idr,
        )

        val info = VideoPacket.convertHvccToAnnexBInPlace(buffer, codec = VideoCodec.HEVC)
        assertEquals(4, info.nalCount)
        assertTrue(info.hasVps)
        assertTrue(info.hasSps)
        assertTrue(info.hasPps)
        assertTrue(info.hasParameterSets)
        assertTrue(info.hasCompleteHevcParameterSets)
        assertArrayEquals(expected, buffer)
    }

    @Test
    fun `h264 parameter set detection and malformed buffer stays untouched`() {
        val sps = byteArrayOf(0x67, 0x64, 0x00, 0x1F) // type 7
        val pps = byteArrayOf(0x68, 0xEB.toByte(), 0xE3.toByte()) // type 8
        val buffer = hvccStream(sps, pps)
        val info = VideoPacket.convertHvccToAnnexBInPlace(buffer, codec = VideoCodec.H264)
        assertEquals(2, info.nalCount)
        assertFalse(info.hasVps)
        assertTrue(info.hasSps)
        assertTrue(info.hasPps)
        assertFalse(info.hasCompleteHevcParameterSets)

        val bad = byteArrayOf(0, 0, 0, 2, 0x40, 0x01, 0, 0, 0, 5, 0x42, 0x01)
        val snapshot = bad.copyOf()
        assertThrows(WireException::class.java) {
            VideoPacket.convertHvccToAnnexBInPlace(bad, codec = VideoCodec.HEVC)
        }
        assertArrayEquals(snapshot, bad, "malformed buffer must not be mutated")
    }
}
