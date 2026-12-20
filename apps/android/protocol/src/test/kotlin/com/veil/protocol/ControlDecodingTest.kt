package com.veil.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class ControlDecodingTest {
    private fun bytes(vararg values: Int): ByteArray = ByteArray(values.size) { values[it].toByte() }

    private val studio = intArrayOf(0x66, 0x53, 0x74, 0x75, 0x64, 0x69, 0x6F)

    @Test
    fun `known requests and responses decode`() {
        assertEquals(ControlRequest.TakeControl, ControlRequest.decode(bytes(0xA1, 0x07, 0xA0)))
        assertEquals(
            ControlRequest.ResizeDisplay(DisplaySize(1180, 2556)),
            ControlRequest.decode(bytes(0xA1, 0x08, 0xA1, 0x00, 0xA2, 0x00, 0x19, 0x04, 0x9C, 0x01, 0x19, 0x09, 0xFC)),
        )
        assertEquals(
            ControlResponse.Hello(HostInfo("Studio", HostPlatform.MACOS, listOf(HostFeature.LAUNCHER), null, null)),
            ControlResponse.decode(bytes(0xA1, 0x00, 0xA1, 0x00, 0xA3, 0x00, *studio, 0x01, 0x00, 0x02, 0x81, 0x00)),
        )
        assertEquals(ControlResponse.TextInputFocus(null), ControlResponse.decode(bytes(0xA1, 0x18, 0x1A, 0xA0)))
    }

    @Test
    fun `unknown cases reserved keys and unknown fields are refused`() {
        // Reserved 50 and 51
        for (reserved in listOf(50, 51)) {
            assertThrows(WireException::class.java) { ControlRequest.decode(bytes(0xA1, 0x18, reserved, 0xA0)) }
            assertThrows(WireException::class.java) { ControlResponse.decode(bytes(0xA1, 0x18, reserved, 0xA0)) }
        }
        // Unknown case
        assertThrows(WireException::class.java) { ControlRequest.decode(bytes(0xA1, 0x18, 0x63, 0xA0)) }
        assertThrows(WireException::class.java) { ControlResponse.decode(bytes(0xA1, 0x18, 0x63, 0xA0)) }
        // Unknown field on fieldless request
        assertThrows(WireException::class.java) { ControlRequest.decode(bytes(0xA1, 0x07, 0xA1, 0x00, 0xF5)) }
        // Unknown field on fielded request
        assertThrows(WireException::class.java) {
            ControlRequest.decode(bytes(0xA1, 0x08, 0xA2, 0x00, 0xA2, 0x00, 0x19, 0x04, 0x9C, 0x01, 0x19, 0x09, 0xFC, 0x01, 0x02))
        }
        // Unknown field in nested HostInfo
        assertThrows(WireException::class.java) {
            ControlResponse.decode(bytes(0xA1, 0x00, 0xA1, 0x00, 0xA4, 0x00, *studio, 0x01, 0x00, 0x02, 0x81, 0x00, 0x04, 0x02))
        }
    }

    @Test
    fun `null is refused everywhere`() {
        assertThrows(WireException::class.java) { ControlResponse.decode(bytes(0xA1, 0x18, 0x1A, 0xA1, 0x00, 0xF6)) }
        assertThrows(WireException::class.java) { ControlRequest.decode(bytes(0xA1, 0x14, 0xA1, 0x00, 0xF6)) }
        assertThrows(WireException::class.java) { ControlRequest.decode(bytes(0xA1, 0x18, 0x31, 0xA2, 0x00, 0x01, 0x01, 0xF6)) }
        assertThrows(WireException::class.java) { ControlRequest.decode(bytes(0xA1, 0x18, 0x34, 0xA2, 0x00, 0x04, 0x02, 0xF6)) }
        assertThrows(WireException::class.java) { ControlRequest.decode(bytes(0xA1, 0x18, 0x34, 0xA2, 0x00, 0x04, 0x03, 0xF6)) }
    }

    @Test
    fun `utf8 bom is preserved`() {
        val raw = bytes(0xA1, 0x00, 0xA1, 0x00, 0xA2, 0x00, 0x63, 0xEF, 0xBB, 0xBF, 0x01, 0x00)
        assertEquals(ControlRequest.RequestCode(ClientInfo("\uFEFF", DeviceKind.IPHONE)), ControlRequest.decode(raw))
    }

    @Test
    fun `overlong integers and lengths are refused`() {
        val longer = listOf(
            bytes(0xA1, 0x08, 0xA1, 0x00, 0xA2, 0x00, 0x1A, 0x00, 0x00, 0x04, 0x9C, 0x01, 0x19, 0x09, 0xFC),
            bytes(0xA1, 0x08, 0xA1, 0x00, 0xA2, 0x18, 0x00, 0x19, 0x04, 0x9C, 0x01, 0x19, 0x09, 0xFC),
            bytes(0xA1, 0x18, 0x08, 0xA1, 0x00, 0xA2, 0x00, 0x19, 0x04, 0x9C, 0x01, 0x19, 0x09, 0xFC),
            bytes(0xB8, 0x01, 0x07, 0xA0),
            bytes(0xA1, 0x07, 0xB8, 0x00),
            bytes(0xA1, 0x08, 0xA1, 0x00, 0xA2, 0x00, 0x19, 0x00, 0x17, 0x01, 0x19, 0x09, 0xFC),
        )
        for (sample in longer) {
            assertThrows(WireException::class.java) { ControlRequest.decode(sample) }
        }
    }

    @Test
    fun `floats obey strict canonical encoding`() {
        fun quality(scale: IntArray): ByteArray =
            bytes(0xA1, 0x0D, 0xA1, 0x00, 0xA5, 0x00, 0x01, 0x01, 0x02, 0x02, 0xF5, 0x03, *scale, 0x04, 0xF4)

        fun decodeScale(scale: IntArray): Double {
            val response = ControlResponse.decode(quality(scale)) as ControlResponse.Quality
            return response.quality.scale
        }

        assertEquals(0.75, decodeScale(intArrayOf(0xFA, 0x3F, 0x40, 0x00, 0x00)))
        assertEquals(0.1, decodeScale(intArrayOf(0xFB, 0x3F, 0xB9, 0x99, 0x99, 0x99, 0x99, 0x99, 0x9A)))
        assertTrue(decodeScale(intArrayOf(0xFA, 0x7F, 0xC0, 0x00, 0x00)).isNaN())

        val refused = listOf(
            intArrayOf(0x01), // integer instead of float
            intArrayOf(0xF9, 0x3C, 0x00), // half precision
            intArrayOf(0xFB, 0x3F, 0xE8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00), // f64 that fits in f32
            intArrayOf(0xFB, 0x7F, 0xF8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00), // f64 NaN
            intArrayOf(0xFA, 0x7F, 0xC0, 0x00, 0x01), // signaling/non-canonical NaN
            intArrayOf(0xFA, 0xFF, 0xC0, 0x00, 0x00), // negative NaN
        )
        for (bad in refused) {
            assertThrows(WireException::class.java) { ControlResponse.decode(quality(bad)) }
        }

        fun encodeScale(scale: Double): ByteArray =
            ControlResponse.Quality(StreamQuality(1, 2, true, scale, false)).encode()

        assertArrayEquals(quality(intArrayOf(0xFA, 0x3F, 0x40, 0x00, 0x00)), encodeScale(0.75))
        assertArrayEquals(quality(intArrayOf(0xFA, 0x3F, 0x80, 0x00, 0x00)), encodeScale(1.0))
        assertArrayEquals(
            quality(intArrayOf(0xFB, 0x3F, 0xB9, 0x99, 0x99, 0x99, 0x99, 0x99, 0x9A)),
            encodeScale(0.1),
        )
        assertArrayEquals(
            quality(intArrayOf(0xFA, 0x7F, 0xC0, 0x00, 0x00)),
            encodeScale(Double.fromBits(0x7FF8_0000_0000_0001L)),
        )
    }

    @Test
    fun `out-of-order keys multi-entry map trailing bytes nesting depth and huge arrays are refused`() {
        // Out-of-order keys
        assertThrows(WireException::class.java) {
            ControlRequest.decode(bytes(0xA1, 0x08, 0xA1, 0x00, 0xA2, 0x01, 0x19, 0x09, 0xFC, 0x00, 0x19, 0x04, 0x9C))
        }
        // Two entries in outer map
        assertThrows(WireException::class.java) {
            ControlRequest.decode(bytes(0xA2, 0x07, 0xA0, 0x09, 0xA0))
        }
        // Trailing byte
        assertThrows(WireException::class.java) {
            ControlRequest.decode(bytes(0xA1, 0x07, 0xA0, 0x00))
        }
        // Tags rejected (major 6)
        assertThrows(CborException::class.java) {
            CborDecoder.decode(bytes(0xC0, 0x60))
        }
        // Indefinite length rejected
        assertThrows(CborException::class.java) {
            CborDecoder.decode(bytes(0xBF, 0xFF))
        }
        // Nesting depth > 64 rejected
        val deep65 = ByteArray(65) { 0x81.toByte() } + byteArrayOf(0x00)
        assertThrows(CborException::class.java) {
            CborDecoder.decode(deep65)
        }
        // Exactly 64 levels succeeds (63 array wrappers + leaf int)
        val deep64 = ByteArray(63) { 0x81.toByte() } + byteArrayOf(0x00)
        CborDecoder.decode(deep64)
        // Hostile huge array header rejected without OOM
        assertThrows(WireException::class.java) {
            ControlRequest.decode(bytes(0xA1, 0x0C, 0xA1, 0x00, 0x9A, 0x00, 0x0F, 0x42, 0x40))
        }
    }

    @Test
    fun `veil-ext bottle probe and control request phases`() {
        val probe = VeilExtensions.probeFrame()
        assertEquals(RelayChannel.BOTTLE, probe.channel)
        assertEquals("veil-ext/1", probe.payload.decodeToString())

        val allExt = listOf(
            HostFeature.DYNAMIC_STREAM_CONTROL,
            HostFeature.RICH_CLIPBOARD,
            HostFeature.FILE_TRANSFER,
            HostFeature.WINDOW_SETTLED,
            HostFeature.CLIPBOARD,
            HostFeature.STYLUS_PRESSURE,
            HostFeature.AUTH_APPROVAL,
            HostFeature.PROCESS_RECOVERY,
            HostFeature.CURSOR_SHAPE,
            HostFeature.FULL_DESKTOP,
            HostFeature.HIGH_FIDELITY_AUDIO,
        )
        val bottle = VeilExtensions.encodeExtensionBottle(allExt)
        assertTrue(bottle.toByteArray(Charsets.UTF_8).size <= 256)
        assertEquals(allExt, VeilExtensions.decodeExtensionBottle(bottle))
        assertEquals(
            listOf(HostFeature.DYNAMIC_STREAM_CONTROL),
            VeilExtensions.decodeExtensionBottle("veil-ext/1:dynamicStreamControl,futureUnknown"),
        )
        assertNull(VeilExtensions.decodeExtensionBottle(Relay.BOTTLE_TEXT))
        assertFalse(HostFeature.baselineV1.contains(HostFeature.FULL_DESKTOP))
        assertFalse(HostFeature.baselineV1.contains(HostFeature.HIGH_FIDELITY_AUDIO))

        // Phase rules
        assertEquals(setOf(RelayPhase.ADMISSION), ControlRequest.RequestCode(ClientInfo("Pixel", DeviceKind.ANDROID)).phases)
        assertEquals(setOf(RelayPhase.ADMISSION, RelayPhase.ADMITTED), ControlRequest.RequestPairing.phases)
        assertEquals(setOf(RelayPhase.ADMITTED, RelayPhase.SESSION), ControlRequest.FetchPreview.phases)
        assertEquals(
            setOf(RelayPhase.ADMITTED),
            ControlRequest.BeginSession(
                SessionOptions(
                    display = DisplaySize(1080, 2400),
                    maxBitrate = 20_000_000,
                    fullChroma = false,
                    hdr = false,
                    maxFPS = null,
                    fitsContent = true,
                    videoCodecs = listOf(VideoCodec.HEVC),
                    audioCodecs = listOf(AudioCodec.OPUS, AudioCodec.AAC_ELD),
                    audio = false,
                ),
                role = SessionRole.CONTROL,
            ).phases,
        )
        assertEquals(setOf(RelayPhase.SESSION), ControlRequest.SetDesktopMode(DesktopMode.FULL_DESKTOP, null).phases)
        assertEquals(setOf(RelayPhase.SESSION), ControlRequest.SetAudioConfig(AudioProfile.AUTO, null).phases)
    }
}
