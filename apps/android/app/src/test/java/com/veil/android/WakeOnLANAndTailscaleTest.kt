package com.veil.android

import com.veil.android.network.TailscaleAddressDetector
import com.veil.android.network.WakeOnLANService
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class WakeOnLANAndTailscaleTest {

    @Test
    fun macNormalizationAndMagicPacketLayout() {
        assertEquals("AA:BB:CC:DD:EE:FF", WakeOnLANService.normalizeMacAddress("aa-bb-cc-dd-ee-ff"))
        assertEquals("00:11:22:33:44:55", WakeOnLANService.normalizeMacAddress("001122334455"))
        assertNull(WakeOnLANService.normalizeMacAddress("zz:bb:cc:dd:ee:ff"))
        assertNull(WakeOnLANService.normalizeMacAddress("aa:bb:cc"))

        val macBytes = WakeOnLANService.parseMacBytes("AA:BB:CC:DD:EE:FF")!!
        val magic = WakeOnLANService.buildMagicPacket(macBytes)
        assertEquals(102, magic.size)
        for (i in 0 until 6) assertEquals(0xFF.toByte(), magic[i])
        for (rep in 0 until 16) {
            val slice = magic.copyOfRange(6 + rep * 6, 6 + (rep + 1) * 6)
            assertArrayEquals(macBytes, slice)
        }
    }

    @Test
    fun ipv4AndDirectedBroadcastInference() {
        assertTrue(WakeOnLANService.isValidIPv4("192.168.1.255"))
        assertFalse(WakeOnLANService.isValidIPv4("192.168.1.999"))
        assertFalse(WakeOnLANService.isValidIPv4("not-an-ip"))
        assertEquals("192.168.1.255", WakeOnLANService.inferDirectedBroadcastFromEndpoint("192.168.1.20:5988"))
        assertNull(WakeOnLANService.inferDirectedBroadcastFromEndpoint("[::1]:5988"))
    }

    @Test
    fun tailscaleDetectionRangesAndRouteLabels() {
        assertTrue(TailscaleAddressDetector.isTailscaleCGNAT(byteArrayOf(100, 64, 0, 1)))
        assertTrue(TailscaleAddressDetector.isTailscaleCGNAT(byteArrayOf(100, 127, 255.toByte(), 254.toByte())))
        assertFalse(TailscaleAddressDetector.isTailscaleCGNAT(byteArrayOf(100, 63, 255.toByte(), 1)))
        assertFalse(TailscaleAddressDetector.isTailscaleCGNAT(byteArrayOf(192.toByte(), 168.toByte(), 31, 173.toByte())))

        assertTrue(TailscaleAddressDetector.isFakeIpRange(byteArrayOf(198.toByte(), 18, 0, 1)))
        assertTrue(TailscaleAddressDetector.isFakeIpRange(byteArrayOf(198.toByte(), 19, 255.toByte(), 1)))
        assertFalse(TailscaleAddressDetector.isFakeIpRange(byteArrayOf(198.toByte(), 20, 0, 1)))

        val ula = ByteArray(16)
        ula[0] = 0xFD.toByte(); ula[1] = 0x7A.toByte(); ula[2] = 0x11.toByte()
        ula[3] = 0x5C.toByte(); ula[4] = 0xA1.toByte(); ula[5] = 0xE0.toByte()
        assertTrue(TailscaleAddressDetector.isTailscaleULA(ula))
        ula[5] = 0xE1.toByte()
        assertFalse(TailscaleAddressDetector.isTailscaleULA(ula))

        assertEquals("局域网 · 192.168.1.20", TailscaleAddressDetector.classifyRouteLabel("192.168.1.20:5988"))
        assertEquals("Tailscale · 100.88.12.5", TailscaleAddressDetector.classifyRouteLabel("100.88.12.5:5988"))
        assertEquals("Tailscale · my-mac.tailnet.ts.net", TailscaleAddressDetector.classifyRouteLabel("my-mac.tailnet.ts.net:5988"))
    }
}
