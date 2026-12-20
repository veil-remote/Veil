package com.veil.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.ByteArrayOutputStream

class RelayAndDeflateTest {
    private fun frameHeader(rawChannel: Int, length: Int): ByteArray {
        val out = ByteArrayOutputStream(Relay.PREAMBLE.size + 5)
        out.write(Relay.PREAMBLE)
        out.writeU8(rawChannel)
        out.writeU32(length.toUInt())
        return out.toByteArray()
    }

    @Test
    fun `frame batching and fragmented reads`() {
        val hello = ControlResponse.Hello(
            HostInfo("Mac", HostPlatform.MACOS, listOf(HostFeature.LAUNCHER, HostFeature.MENU_BAR), null, null),
        )
        val stream = Relay.PREAMBLE +
            RelayFrame.control(hello) +
            RelayFrame(RelayChannel.VIDEO, ByteArray(1200) { 0xAB.toByte() }).encode() +
            RelayFrame(RelayChannel.PING, ByteArray(8) { 1 }).encode()

        val parser = RelayFrameParser(RelayPeer.HOST)
        val frames = ArrayList<RelayFrame>()
        var idx = 0
        while (idx < stream.size) {
            val end = minOf(idx + 7, stream.size)
            parser.append(stream.copyOfRange(idx, end))
            while (true) {
                val frame = parser.next() ?: break
                frames.add(frame)
            }
            idx = end
        }
        assertEquals(3, frames.size)
        assertEquals(hello, ControlResponse.decode(frames[0].payload))
        assertEquals(RelayChannel.VIDEO, frames[1].channel)
        assertEquals(1200, frames[1].payload.size)
        assertEquals(RelayChannel.PING, frames[2].channel)
        assertEquals(0, parser.pendingBytes)
    }

    @Test
    fun `preamble validation`() {
        val partial = RelayFrameParser(RelayPeer.HOST)
        partial.append(byteArrayOf(0x42, 0x4E))
        assertNull(partial.next())

        val wrongVersion = RelayFrameParser(RelayPeer.HOST)
        wrongVersion.append(byteArrayOf(0x42, 0x4E, 0x02, 0x00))
        assertEquals(RelayFrameException.UnsupportedVersion(2), assertThrows(RelayFrameException::class.java) { wrongVersion.next() })

        val badFlags = RelayFrameParser(RelayPeer.HOST)
        badFlags.append(byteArrayOf(0x42, 0x4E, 0x01, 0x80.toByte()))
        assertEquals(RelayFrameException.BadPreamble, assertThrows(RelayFrameException::class.java) { badFlags.next() })

        val http = RelayFrameParser(RelayPeer.HOST)
        http.append("HTTP".toByteArray(Charsets.UTF_8))
        assertEquals(RelayFrameException.BadPreamble, assertThrows(RelayFrameException::class.java) { http.next() })
    }

    @Test
    fun `channel direction limits fixed lengths and admission gates`() {
        fun parseError(peer: RelayPeer, data: ByteArray, controlLimit: Int? = null): RelayFrameException? {
            val parser = RelayFrameParser(peer)
            if (controlLimit != null) parser.controlLimit = controlLimit
            parser.append(data)
            return try {
                parser.next()
                null
            } catch (e: RelayFrameException) {
                e
            }
        }

        assertEquals(RelayFrameException.UnknownChannel(RelayChannel.AUDIO.rawValue), parseError(RelayPeer.CLIENT, frameHeader(0x03, 1)))
        assertNull(parseError(RelayPeer.HOST, frameHeader(0x03, 1)))
        assertEquals(RelayFrameException.UnknownChannel(RelayChannel.BLOB.rawValue), parseError(RelayPeer.CLIENT, frameHeader(0x05, 1)))
        assertNull(parseError(RelayPeer.CLIENT, frameHeader(0x05, Relay.CLIENT_BLOB_LIMIT), Relay.CLIENT_CONTROL_LIMIT))
        assertEquals(
            RelayFrameException.FrameTooLarge(Relay.CLIENT_BLOB_LIMIT + 1),
            parseError(RelayPeer.CLIENT, frameHeader(0x05, Relay.CLIENT_BLOB_LIMIT + 1), Relay.CLIENT_CONTROL_LIMIT),
        )
        assertEquals(RelayFrameException.UnknownChannel(RelayChannel.INPUT.rawValue), parseError(RelayPeer.HOST, frameHeader(0x04, 1)))
        assertEquals(RelayFrameException.UnknownChannel(RelayChannel.REPORT.rawValue), parseError(RelayPeer.HOST, frameHeader(0x08, 1)))
        assertEquals(RelayFrameException.WrongLength(23), parseError(RelayPeer.CLIENT, frameHeader(0x08, 23)))
        assertNull(parseError(RelayPeer.CLIENT, frameHeader(0x08, 24)))
        assertEquals(RelayFrameException.WrongLength(7), parseError(RelayPeer.CLIENT, frameHeader(0x06, 7)))
        assertEquals(RelayFrameException.FrameTooLarge(9), parseError(RelayPeer.HOST, frameHeader(0x07, 9)))
        assertEquals(
            RelayFrameException.FrameTooLarge(Relay.ADMISSION_CONTROL_LIMIT + 1),
            parseError(RelayPeer.CLIENT, frameHeader(0x01, Relay.ADMISSION_CONTROL_LIMIT + 1)),
        )
        assertNull(parseError(RelayPeer.CLIENT, frameHeader(0x01, Relay.ADMISSION_CONTROL_LIMIT + 1), Relay.CLIENT_CONTROL_LIMIT))
        assertEquals(RelayFrameException.FrameTooLarge(24), parseError(RelayPeer.CLIENT, frameHeader(0x04, 24)))
        assertEquals(RelayFrameException.FrameTooLarge(257), parseError(RelayPeer.HOST, frameHeader(0x42, 257)))
    }

    @Test
    fun `raw deflate threshold bomb protection and malformed rejection`() {
        val compressible = ByteArray(300) { 0x61 }
        val wire = RelayFrame(RelayChannel.CONTROL, compressible).encode()
        assertEquals(0x81, wire[0].toInt() and 0xFF)
        assertTrue(wire.size < Relay.HEADER_SIZE + compressible.size)

        val parser = RelayFrameParser(RelayPeer.HOST)
        parser.append(Relay.PREAMBLE + wire)
        assertArrayEquals(compressible, parser.next()!!.payload)

        // 255B stays plain
        val plain = RelayFrame(RelayChannel.CONTROL, ByteArray(255) { 0x61 }).encode()
        assertEquals(0x01, plain[0].toInt() and 0xFF)

        // Non-control channel with deflate flag rejected
        val deflated = RawDeflate.compress(ByteArray(1000))!!
        val badNonControl = RelayFrameParser(RelayPeer.HOST)
        badNonControl.append(frameHeader(RelayChannel.VIDEO.rawValue or Relay.DEFLATE_FLAG, deflated.size) + deflated)
        assertEquals(
            RelayFrameException.UnknownChannel(RelayChannel.VIDEO.rawValue or Relay.DEFLATE_FLAG),
            assertThrows(RelayFrameException::class.java) { badNonControl.next() },
        )

        // Malformed deflate rejected
        val badDeflate = RelayFrameParser(RelayPeer.HOST)
        badDeflate.append(Relay.PREAMBLE + byteArrayOf(0x81.toByte(), 0, 0, 0, 3, 0xFF.toByte(), 0xFF.toByte(), 0xFF.toByte()))
        assertEquals(RelayFrameException.MalformedDeflate, assertThrows(RelayFrameException::class.java) { badDeflate.next() })

        // 16 MiB zero deflate bomb rejected against control limit
        val bomb = RawDeflate.compress(ByteArray(Relay.MAX_FRAME_SIZE))!!
        assertTrue(bomb.size < Relay.CLIENT_CONTROL_LIMIT)
        val bombParser = RelayFrameParser(RelayPeer.CLIENT).apply { controlLimit = Relay.CLIENT_CONTROL_LIMIT }
        bombParser.append(frameHeader(0x81, bomb.size) + bomb)
        assertEquals(
            RelayFrameException.FrameTooLarge(Relay.CLIENT_CONTROL_LIMIT + 1),
            assertThrows(RelayFrameException::class.java) { bombParser.next() },
        )
    }

    @Test
    fun `video packet splits into 16KiB parts and reassembles with interleaved audio`() {
        val packet = ByteArray(Relay.VIDEO_PART_SIZE * 2 + 100) { it.toByte() }
        val parts = RelayFrame.video(packet)
        assertEquals(3, parts.size)

        val audio = RelayFrame(RelayChannel.AUDIO, byteArrayOf(1, 2, 3)).encode()
        val parser = RelayFrameParser(RelayPeer.HOST)
        parser.append(Relay.PREAMBLE + parts[0] + audio + parts[1] + parts[2])

        val channels = ArrayList<RelayChannel>()
        val joined = ByteArrayOutputStream()
        while (true) {
            val frame = parser.next() ?: break
            channels.add(frame.channel)
            if (frame.channel != RelayChannel.AUDIO) joined.write(frame.payload)
        }
        assertEquals(listOf(RelayChannel.VIDEO_PART, RelayChannel.AUDIO, RelayChannel.VIDEO_PART, RelayChannel.VIDEO), channels)
        assertArrayEquals(packet, joined.toByteArray())

        val exact = ByteArray(Relay.VIDEO_PART_SIZE)
        assertEquals(1, RelayFrame.video(exact).size)
    }
}
