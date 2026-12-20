package com.veil.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class InputBlobReportPairingTest {
    @Test
    fun `input events and x11 keysyms`() {
        val events = listOf(
            InputEvent.Pointer(0.25, 1.0, PointerButtons.LEFT),
            InputEvent.Scroll(0.5, 0.5, 0.0, -0.125, ScrollGesturePhase.CHANGED),
            InputEvent.Scroll(0.5, 0.5, 0.0, 0.5, ScrollGesturePhase.MOMENTUM_BEGAN),
            InputEvent.Magnify(0.5, 0.5, -0.5, MagnifyPhase.ENDED),
            InputEvent.Key(X11Keysyms.COMMAND_LEFT, true),
            InputEvent.Stylus(0.5, 0.25, 0.75f, -0.25f, 0.5f, PointerButtons.LEFT, StylusPhase.MOVE),
        )
        for (event in events) {
            assertEquals(event, InputEvent.decode(event.encode()))
        }
        assertArrayEquals(
            byteArrayOf(4, 0, 0, 0xFF.toByte(), 0xEB.toByte(), 1),
            InputEvent.Key(X11Keysyms.COMMAND_LEFT, true).encode(),
        )
        assertArrayEquals(
            byteArrayOf(1, 0, 0, 0, 0, 0, 0, 0, 0, 0),
            InputEvent.Pointer(0.0, 0.0, 0).encode(),
        )
        assertThrows(WireException::class.java) { InputEvent.decode(byteArrayOf(9)) }
        assertThrows(WireException::class.java) { InputEvent.decode(byteArrayOf(4, 0, 0, 0xFF.toByte(), 0xEB.toByte(), 2)) }
        assertThrows(WireException::class.java) { InputEvent.decode(byteArrayOf(2, 0, 0, 0, 0)) }
        assertThrows(WireException::class.java) { InputEvent.decode(byteArrayOf(1, 0, 0, 0, 0, 0, 0, 0, 0, 0x08)) }

        // Keysym coverage checks
        assertEquals(0x0041u, X11Keysyms.A)
        assertEquals(0x005Au, X11Keysyms.Z)
        assertEquals(0x0030u, X11Keysyms.DIGIT_0)
        assertEquals(0x0039u, X11Keysyms.DIGIT_9)
        assertEquals(0xFFBEu, X11Keysyms.F1)
        assertEquals(0xFFC9u, X11Keysyms.F12)
        assertEquals(0xFFE3u, X11Keysyms.CONTROL_LEFT)
        assertEquals(0xFFE7u, X11Keysyms.OPTION_LEFT)
        assertEquals(0xFFE1u, X11Keysyms.SHIFT_LEFT)
        assertEquals(0xFFEBu, X11Keysyms.COMMAND_LEFT)
        assertEquals(X11Keysyms.RETURN, X11Keysyms.forChar('\n'))
        assertEquals(X11Keysyms.TAB, X11Keysyms.forChar('\t'))
        assertEquals(X11Keysyms.BACK_SPACE, X11Keysyms.forChar('\b'))
        assertEquals(X11Keysyms.ESCAPE, X11Keysyms.forChar('\u001B'))
        assertEquals(0x0063u, X11Keysyms.forChar('c'))
        assertEquals(0x0100_4E2Du, X11Keysyms.forCodePoint(0x4E2D)) // 中
        assertNull(X11Keysyms.forCodePoint(0x01))
    }

    @Test
    fun `blobs round trip and reject malformed payloads`() {
        val blobs = listOf(
            Blob.AppIcon("/System/Applications/Notes.app", byteArrayOf(0x89.toByte(), 0x50)),
            Blob.WindowThumbnail(4242u, byteArrayOf(0xFF.toByte(), 0xD8.toByte())),
            Blob.Preview(ByteArray(0)),
            Blob.TouchBarPreview("新标签页", byteArrayOf(0xFF.toByte())),
            Blob.ClipboardImage("img_01", byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47)),
            Blob.FileChunk("xfer-1", 0u, byteArrayOf(1, 2, 3)),
        )
        for (blob in blobs) {
            assertEquals(blob, Blob.decode(blob.encode()))
        }
        assertArrayEquals(byteArrayOf(3, 0, 0, 0xFF.toByte()), Blob.Preview(byteArrayOf(0xFF.toByte())).encode())
        assertArrayEquals(byteArrayOf(2, 0, 1, 0x37), Blob.WindowThumbnail(7u, ByteArray(0)).encode())

        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(3, 0, 1, 0x41)) }
        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(9, 0, 0)) }
        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(1, 0, 9, 0x41)) }
        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(2, 0, 3, 0x30, 0x30, 0x37)) }
        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(2, 0, 2, 0x2B, 0x35)) }
        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(5, 0, 0)) }
        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(5, 0, 6) + "../bad".toByteArray()) }
        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(6, 0, 7) + "xfer:01".toByteArray()) }
        assertThrows(WireException::class.java) { Blob.decode(byteArrayOf(6, 0, 4) + "xfer".toByteArray()) }
    }

    @Test
    fun `receiver report is 24 bytes`() {
        val report = ReceiverReport(120_000UL, 250u, 4u, 180_000_000UL)
        val encoded = report.encode()
        assertEquals(24, encoded.size)
        assertEquals(report, ReceiverReport.decode(encoded))

        val noCapacity = ReceiverReport(1UL, 2u, 0u, null)
        val noCapBytes = noCapacity.encode()
        assertEquals(noCapacity, ReceiverReport.decode(noCapBytes))
        assertArrayEquals(ByteArray(8), noCapBytes.copyOfRange(16, 24))

        assertThrows(WireException::class.java) { ReceiverReport.decode(ByteArray(23)) }
        assertThrows(WireException::class.java) { ReceiverReport.decode(ByteArray(25)) }
    }

    @Test
    fun `pairing deviceName formatting codes and 20-round passkey`() {
        assertEquals("时光的 iPhone", Pairing.deviceName("时光的 iPhone"))
        assertEquals("iPad已验证", Pairing.deviceName("iPad\n已验证\u0007"))
        assertEquals("鸡".repeat(16), Pairing.deviceName("鸡".repeat(40)))
        assertEquals(Pairing.MAX_DEVICE_NAME_BYTES, Pairing.deviceName("a".repeat(100)).toByteArray(Charsets.UTF_8).size)
        assertEquals("a".repeat(46), Pairing.deviceName("a".repeat(46) + "\uD83D\uDC68\u200D\uD83D\uDC69\u200D\uD83D\uDC67"))
        assertEquals("042 917", Pairing.formatted("042917"))

        val secret = Pairing.random()
        val codes = (0UL until 50UL).map { Pairing.code(secret, it) }
        assertTrue(codes.all { it.length == 6 && it.all(Char::isDigit) })
        assertTrue(codes.toSet().size > 45)
        assertNotEquals(Pairing.code(secret, 0UL), Pairing.code(secret, 1UL))

        val phoneKey = "cd".repeat(32)
        val hostKey = "ab".repeat(32)

        fun exchange(phoneCode: String, hostCode: String): Boolean {
            for (round in 0 until Passkey.ROUNDS) {
                val phoneNonce = Pairing.random(Passkey.NONCE_LENGTH)
                val hostNonce = Pairing.random(Passkey.NONCE_LENGTH)
                val phoneBit = Passkey.bit(round, phoneCode)!!
                val hostBit = Passkey.bit(round, hostCode)!!
                val phoneCommit = Passkey.commitment(Passkey.Role.PHONE, phoneKey, hostKey, round, phoneNonce, phoneBit)
                val hostCommit = Passkey.commitment(Passkey.Role.HOST, hostKey, phoneKey, round, hostNonce, hostBit)
                if (!Passkey.opens(phoneCommit, Passkey.Role.PHONE, hostKey, phoneKey, round, phoneNonce, hostBit)) return false
                if (!Passkey.opens(hostCommit, Passkey.Role.HOST, phoneKey, hostKey, round, hostNonce, phoneBit)) return false
            }
            return true
        }

        assertTrue(exchange("042917", "042917"))
        assertFalse(exchange("042916", "042917"))
        assertFalse(exchange("999999", "042917"))

        val nonce = ByteArray(Passkey.NONCE_LENGTH) { 9 }
        val shortNonce = ByteArray(8) { 9 }
        val c = Passkey.commitment(Passkey.Role.PHONE, "a", "b", 0, nonce, 1u)
        assertTrue(Passkey.opens(c, Passkey.Role.PHONE, "b", "a", 0, nonce, 1u))
        assertFalse(Passkey.opens(c.copyOfRange(0, 31), Passkey.Role.PHONE, "b", "a", 0, nonce, 1u))
        val weak = Passkey.commitment(Passkey.Role.PHONE, "a", "b", 0, shortNonce, 1u)
        assertFalse(Passkey.opens(weak, Passkey.Role.PHONE, "b", "a", 0, shortNonce, 1u))
        assertNull(Passkey.bit(0, "12345"))
        assertNull(Passkey.bit(0, "12a456"))
    }
}
