package com.veil.android

import androidx.datastore.preferences.core.mutablePreferencesOf
import com.veil.android.storage.AppSettings
import com.veil.android.storage.AppSettingsStore
import com.veil.android.storage.AudioQualityPreference
import com.veil.android.storage.DisplayPreset
import com.veil.android.storage.InputMode
import com.veil.android.storage.VideoScaleMode
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioProfile
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class AppSettingsAlignmentTest {

    @Test
    fun defaultsMatchIosOneToOne() {
        val defaults = AppSettings()
        assertEquals(InputMode.TOUCHSCREEN, defaults.inputMode)
        assertEquals(1.0f, defaults.trackpadSensitivity, 0.0001f)
        assertTrue(defaults.isNaturalScrollingEnabled)
        assertEquals(VideoScaleMode.ASPECT_FIT, defaults.videoScaleMode)
        assertTrue(defaults.muteHostAudio)
        assertEquals(AudioDeliveryMode.QUALITY_PRIORITY, defaults.audioDeliveryMode)
        assertEquals(AudioQualityPreference.AUTO, defaults.preferredAudioProfile)
        assertEquals(AudioProfile.AUTO, defaults.preferredAudioProfile.profile)
        assertFalse(defaults.allowAudioMixWithOthers)
        assertEquals(DisplayPreset.MATCH_SCREEN, defaults.defaultDisplayPreset)
        assertFalse(defaults.adaptiveDataSaver)
        assertTrue(defaults.autoShowKeyboardOnTextInput)
        assertTrue(defaults.clipboardSyncEnabled)
        assertFalse(defaults.streamQualityHudEnabled)
        assertFalse(defaults.showAudioDiagnosticsStrip)
        assertFalse(defaults.useSurfaceViewFallback)
    }

    @Test
    fun sensitivitySnappingAndTierLabelsMatchIos() {
        assertEquals(0.4f, AppSettings.snapSensitivity(0.1f), 0.001f)
        assertEquals(2.0f, AppSettings.snapSensitivity(3.5f), 0.001f)
        assertEquals(1.0f, AppSettings.snapSensitivity(Float.NaN), 0.001f)
        assertEquals(1.05f, AppSettings.snapSensitivity(1.04f), 0.001f)
        assertEquals("1.0x（Mac 默认）", AppSettings.sensitivityTierLabel(1.0f))
        assertTrue(AppSettings.sensitivityTierLabel(0.6f).endsWith("精细"))
        assertTrue(AppSettings.sensitivityTierLabel(0.85f).endsWith("较慢"))
        assertTrue(AppSettings.sensitivityTierLabel(1.2f).endsWith("偏快"))
        assertTrue(AppSettings.sensitivityTierLabel(1.6f).endsWith("快速"))
    }

    @Test
    fun decodePreferencesRoundTripsAllFieldsAndMigratesEmpty() {
        val migrated = AppSettingsStore.decode(mutablePreferencesOf())
        assertEquals(AppSettings(), migrated)

        val populated = mutablePreferencesOf(
            AppSettingsStore.KEY_INPUT_MODE to InputMode.TRACKPAD.rawValue,
            AppSettingsStore.KEY_TRACKPAD_SENSITIVITY to 1.45f,
            AppSettingsStore.KEY_NATURAL_SCROLLING to false,
            AppSettingsStore.KEY_VIDEO_SCALE_MODE to VideoScaleMode.ASPECT_FILL.rawValue,
            AppSettingsStore.KEY_MUTE_HOST_AUDIO to false,
            AppSettingsStore.KEY_AUDIO_DELIVERY_MODE to AudioDeliveryMode.LOW_LATENCY.rawValue,
            AppSettingsStore.KEY_AUDIO_PROFILE to AudioQualityPreference.LOSSLESS.rawValue,
            AppSettingsStore.KEY_ALLOW_AUDIO_MIX to true,
            AppSettingsStore.KEY_DISPLAY_PRESET to DisplayPreset.MAC_1920X1080.rawValue,
            AppSettingsStore.KEY_ADAPTIVE_DATA_SAVER to true,
            AppSettingsStore.KEY_AUTO_KEYBOARD to false,
            AppSettingsStore.KEY_CLIPBOARD_SYNC to false,
            AppSettingsStore.KEY_STREAM_QUALITY_HUD to true,
            AppSettingsStore.KEY_AUDIO_DIAGNOSTICS_STRIP to true,
            AppSettingsStore.KEY_SURFACE_VIEW_FALLBACK to true,
        )
        val decoded = AppSettingsStore.decode(populated)
        assertEquals(InputMode.TRACKPAD, decoded.inputMode)
        assertEquals(1.45f, decoded.trackpadSensitivity, 0.001f)
        assertFalse(decoded.isNaturalScrollingEnabled)
        assertEquals(VideoScaleMode.ASPECT_FILL, decoded.videoScaleMode)
        assertFalse(decoded.muteHostAudio)
        assertEquals(AudioDeliveryMode.LOW_LATENCY, decoded.audioDeliveryMode)
        assertEquals(AudioQualityPreference.LOSSLESS, decoded.preferredAudioProfile)
        assertTrue(decoded.allowAudioMixWithOthers)
        assertEquals(DisplayPreset.MAC_1920X1080, decoded.defaultDisplayPreset)
        assertTrue(decoded.adaptiveDataSaver)
        assertFalse(decoded.autoShowKeyboardOnTextInput)
        assertFalse(decoded.clipboardSyncEnabled)
        assertTrue(decoded.streamQualityHudEnabled)
        assertTrue(decoded.showAudioDiagnosticsStrip)
        assertTrue(decoded.useSurfaceViewFallback)
    }
}
