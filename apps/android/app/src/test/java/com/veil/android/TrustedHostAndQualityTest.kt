package com.veil.android

import com.veil.android.storage.HostBitrateOption
import com.veil.android.storage.HostFpsOption
import com.veil.android.storage.HostQualityPreset
import com.veil.android.storage.HostQualitySettings
import com.veil.android.storage.HostScaleOption
import com.veil.android.storage.InputMode
import com.veil.android.storage.TrustedHost
import org.json.JSONArray
import org.json.JSONObject
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class TrustedHostAndQualityTest {

    @Test
    fun qualityPresetsResolveWithAndWithoutAdaptiveDataSaver() {
        val autoNormal = HostQualitySettings(HostQualityPreset.AUTO).resolve(adaptiveDataSaver = false)
        assertEquals(30_000_000, autoNormal.maxBitrateBps)
        assertEquals(60, autoNormal.maxFps)
        assertEquals(1.0, autoNormal.scale, 0.001)

        val autoSaver = HostQualitySettings(HostQualityPreset.AUTO).resolve(adaptiveDataSaver = true)
        assertEquals(8_000_000, autoSaver.maxBitrateBps)

        val balanced = HostQualitySettings(HostQualityPreset.BALANCED).resolve(adaptiveDataSaver = true)
        assertEquals(12_000_000, balanced.maxBitrateBps)
        assertEquals(60, balanced.maxFps)
        assertEquals(0.75, balanced.scale, 0.001)

        val dataSaver = HostQualitySettings(HostQualityPreset.DATA_SAVER).resolve(adaptiveDataSaver = false)
        assertEquals(4_000_000, dataSaver.maxBitrateBps)
        assertEquals(30, dataSaver.maxFps)
        assertEquals(0.5, dataSaver.scale, 0.001)

        val custom = HostQualitySettings(
            preset = HostQualityPreset.CUSTOM,
            customScale = HostScaleOption.SCALE_75,
            customFps = HostFpsOption.FPS_30,
            customBitrate = HostBitrateOption.MBPS_6,
        ).resolve(adaptiveDataSaver = false)
        assertEquals(6_000_000, custom.maxBitrateBps)
        assertEquals(30, custom.maxFps)
        assertEquals(0.75, custom.scale, 0.001)
    }

    @Test
    fun trustedHostJsonRoundTripAndLegacyMigration() {
        val legacyJson = JSONObject()
            .put("hostKey", "ABCD".repeat(16))
            .put("name", "Mac Studio")
            .put("addresses", JSONArray(listOf("192.168.1.20:5988")))
            .put("lastConnectedAtMs", 1234L)
        val migrated = TrustedHost.fromJson(legacyJson)
        assertNotNull(migrated)
        assertEquals("Mac Studio", migrated!!.displayName)
        assertNull(migrated.customName)
        assertNull(migrated.interactionMode)
        assertTrue(migrated.autoReconnectAfterReboot)
        assertEquals(HostQualityPreset.AUTO, migrated.qualitySettings.preset)

        val edited = migrated.copy(
            customName = "家里主力 Mac",
            isPinned = true,
            interactionMode = InputMode.TRACKPAD,
            qualitySettings = HostQualitySettings(HostQualityPreset.HIGH),
            macAddress = "AA:BB:CC:DD:EE:FF",
            broadcastSubnet = "192.168.1.255",
            autoReconnectAfterReboot = false,
            lastWakeSentAtMs = 9999L,
        )
        val restored = TrustedHost.fromJson(edited.toJson())
        assertNotNull(restored)
        assertEquals("家里主力 Mac", restored!!.displayName)
        assertEquals("Mac Studio", restored.name)
        assertEquals(InputMode.TRACKPAD, restored.interactionMode)
        assertEquals(HostQualityPreset.HIGH, restored.qualitySettings.preset)
        assertEquals("AA:BB:CC:DD:EE:FF", restored.macAddress)
        assertEquals("192.168.1.255", restored.broadcastSubnet)
        assertEquals(false, restored.autoReconnectAfterReboot)
        assertEquals(9999L, restored.lastWakeSentAtMs)
    }
}
