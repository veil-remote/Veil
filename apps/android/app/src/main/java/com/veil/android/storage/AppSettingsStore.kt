package com.veil.android.storage

import android.content.Context
import androidx.compose.runtime.Immutable
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioProfile
import com.veil.protocol.DisplaySize
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

private val Context.veilSettingsDataStore: DataStore<Preferences> by preferencesDataStore(name = "veil_settings")

enum class InputMode(val rawValue: String, val shortLabel: String, val fullLabel: String) {
    TOUCHSCREEN("touchscreen", "触摸", "触摸屏"),
    TRACKPAD("trackpad", "触控板", "触控板");

    companion object {
        fun fromRawValue(raw: String?): InputMode =
            entries.firstOrNull { it.rawValue == raw } ?: TOUCHSCREEN

        fun fromRawValueOrNull(raw: String?): InputMode? =
            if (raw.isNullOrBlank()) null else entries.firstOrNull { it.rawValue == raw }
    }
}

enum class VideoScaleMode(val rawValue: String, val displayTitle: String) {
    ASPECT_FILL("aspectFill", "铺满全屏"),
    ASPECT_FIT("aspectFit", "完整适配");

    companion object {
        fun fromRawValue(raw: String?): VideoScaleMode =
            entries.firstOrNull { it.rawValue == raw } ?: ASPECT_FIT
    }
}

enum class DisplayPreset(
    val rawValue: String,
    val displayTitle: String,
    val fixedSize: DisplaySize?,
) {
    MATCH_SCREEN("matchScreen", "跟随设备比例", null),
    MAC_1280X800("1280x800", "1280 × 800", DisplaySize(1280, 800)),
    MAC_1440X900("1440x900", "1440 × 900", DisplaySize(1440, 900)),
    MAC_1920X1080("1920x1080", "1920 × 1080", DisplaySize(1920, 1080));

    companion object {
        fun fromRawValue(raw: String?): DisplayPreset =
            entries.firstOrNull { it.rawValue == raw } ?: MATCH_SCREEN
    }
}

enum class AudioQualityPreference(
    val rawValue: String,
    val displayTitle: String,
    val profile: AudioProfile,
) {
    AUTO("auto", "自动（局域网无损）", AudioProfile.AUTO),
    LOSSLESS("lossless", "无损 PCM", AudioProfile.PCM_LOSSLESS),
    OPUS_HIGH("opusHigh", "Opus 高音质", AudioProfile.OPUS_HIGH),
    OPUS_STANDARD("opusStandard", "Opus 标准", AudioProfile.OPUS_STANDARD),
    LEGACY_AAC("legacyAAC", "兼容 AAC-ELD", AudioProfile.LEGACY_AAC_ELD);

    companion object {
        fun fromRawValue(raw: String?): AudioQualityPreference =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
    }
}

@Immutable
data class AppSettings(
    val inputMode: InputMode = InputMode.TOUCHSCREEN,
    val trackpadSensitivity: Float = DEFAULT_SENSITIVITY,
    val isNaturalScrollingEnabled: Boolean = true,
    val videoScaleMode: VideoScaleMode = VideoScaleMode.ASPECT_FIT,
    val muteHostAudio: Boolean = true,
    val audioDeliveryMode: AudioDeliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
    val preferredAudioProfile: AudioQualityPreference = AudioQualityPreference.AUTO,
    val allowAudioMixWithOthers: Boolean = false,
    val defaultDisplayPreset: DisplayPreset = DisplayPreset.MATCH_SCREEN,
    val adaptiveDataSaver: Boolean = false,
    val autoShowKeyboardOnTextInput: Boolean = true,
    val clipboardSyncEnabled: Boolean = true,
    val streamQualityHudEnabled: Boolean = false,
    val showAudioDiagnosticsStrip: Boolean = false,
    val useSurfaceViewFallback: Boolean = false,
) {
    companion object {
        const val MIN_SENSITIVITY: Float = 0.4f
        const val MAX_SENSITIVITY: Float = 2.0f
        const val DEFAULT_SENSITIVITY: Float = 1.0f
        const val SENSITIVITY_STEP: Float = 0.05f

        fun clampSensitivity(value: Float): Float =
            if (value.isFinite()) value.coerceIn(MIN_SENSITIVITY, MAX_SENSITIVITY) else DEFAULT_SENSITIVITY

        fun snapSensitivity(value: Float): Float {
            val clamped = clampSensitivity(value)
            val steps = ((clamped - MIN_SENSITIVITY) / SENSITIVITY_STEP).roundToInt()
            val snapped = MIN_SENSITIVITY + steps * SENSITIVITY_STEP
            return clampSensitivity((snapped * 100f).roundToInt() / 100f)
        }

        fun sensitivityTierLabel(value: Float): String {
            val v = snapSensitivity(value)
            if (abs(v - DEFAULT_SENSITIVITY) < 0.03f) {
                return "1.0x（Mac 默认）"
            }
            val num = formatTrimmed(v)
            return when {
                v < 0.7f -> "${num}x 精细"
                v < 0.95f -> "${num}x 较慢"
                v <= 1.35f -> "${num}x 偏快"
                else -> "${num}x 快速"
            }
        }

        private fun formatTrimmed(v: Float): String {
            val formatted = String.format(Locale.US, "%.2f", v)
            return formatted.trimEnd('0').trimEnd('.')
        }
    }
}

class AppSettingsStore(
    private val dataStore: DataStore<Preferences>,
    scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) {
    constructor(context: Context, scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)) :
        this(context.veilSettingsDataStore, scope)

    private val _settings = MutableStateFlow(AppSettings())
    val settings: StateFlow<AppSettings> = _settings.asStateFlow()

    init {
        scope.launch {
            dataStore.data
                .map { prefs -> decode(prefs) }
                .collect { _settings.value = it }
        }
    }

    suspend fun setInputMode(mode: InputMode) {
        dataStore.edit { it[KEY_INPUT_MODE] = mode.rawValue }
    }

    suspend fun setTrackpadSensitivity(sensitivity: Float) {
        dataStore.edit { it[KEY_TRACKPAD_SENSITIVITY] = AppSettings.snapSensitivity(sensitivity) }
    }

    suspend fun setNaturalScrollingEnabled(enabled: Boolean) {
        dataStore.edit { it[KEY_NATURAL_SCROLLING] = enabled }
    }

    suspend fun setVideoScaleMode(mode: VideoScaleMode) {
        dataStore.edit { it[KEY_VIDEO_SCALE_MODE] = mode.rawValue }
    }

    suspend fun setMuteHostAudio(mute: Boolean) {
        dataStore.edit { it[KEY_MUTE_HOST_AUDIO] = mute }
    }

    suspend fun setAudioDeliveryMode(mode: AudioDeliveryMode) {
        dataStore.edit { it[KEY_AUDIO_DELIVERY_MODE] = mode.rawValue }
    }

    suspend fun setPreferredAudioProfile(pref: AudioQualityPreference) {
        dataStore.edit { it[KEY_AUDIO_PROFILE] = pref.rawValue }
    }

    suspend fun setAllowAudioMixWithOthers(allow: Boolean) {
        dataStore.edit { it[KEY_ALLOW_AUDIO_MIX] = allow }
    }

    suspend fun setDefaultDisplayPreset(preset: DisplayPreset) {
        dataStore.edit { it[KEY_DISPLAY_PRESET] = preset.rawValue }
    }

    suspend fun setAdaptiveDataSaver(enabled: Boolean) {
        dataStore.edit { it[KEY_ADAPTIVE_DATA_SAVER] = enabled }
    }

    suspend fun setAutoShowKeyboardOnTextInput(enabled: Boolean) {
        dataStore.edit { it[KEY_AUTO_KEYBOARD] = enabled }
    }

    suspend fun setClipboardSyncEnabled(enabled: Boolean) {
        dataStore.edit { it[KEY_CLIPBOARD_SYNC] = enabled }
    }

    suspend fun setStreamQualityHudEnabled(enabled: Boolean) {
        dataStore.edit { it[KEY_STREAM_QUALITY_HUD] = enabled }
    }

    suspend fun setShowAudioDiagnosticsStrip(enabled: Boolean) {
        dataStore.edit { it[KEY_AUDIO_DIAGNOSTICS_STRIP] = enabled }
    }

    suspend fun setUseSurfaceViewFallback(enabled: Boolean) {
        dataStore.edit { it[KEY_SURFACE_VIEW_FALLBACK] = enabled }
    }

    companion object {
        internal val KEY_INPUT_MODE = stringPreferencesKey("input_mode")
        internal val KEY_TRACKPAD_SENSITIVITY = floatPreferencesKey("trackpad_sensitivity")
        internal val KEY_NATURAL_SCROLLING = booleanPreferencesKey("natural_scrolling_enabled")
        internal val KEY_VIDEO_SCALE_MODE = stringPreferencesKey("video_scale_mode")
        internal val KEY_MUTE_HOST_AUDIO = booleanPreferencesKey("mute_host_audio")
        internal val KEY_AUDIO_DELIVERY_MODE = intPreferencesKey("audio_delivery_mode")
        internal val KEY_AUDIO_PROFILE = stringPreferencesKey("preferred_audio_profile")
        internal val KEY_ALLOW_AUDIO_MIX = booleanPreferencesKey("allow_audio_mix_with_others")
        internal val KEY_DISPLAY_PRESET = stringPreferencesKey("default_display_preset")
        internal val KEY_ADAPTIVE_DATA_SAVER = booleanPreferencesKey("adaptive_data_saver")
        internal val KEY_AUTO_KEYBOARD = booleanPreferencesKey("auto_show_keyboard_on_text_input")
        internal val KEY_CLIPBOARD_SYNC = booleanPreferencesKey("clipboard_sync_enabled")
        internal val KEY_STREAM_QUALITY_HUD = booleanPreferencesKey("stream_quality_hud_enabled")
        internal val KEY_AUDIO_DIAGNOSTICS_STRIP = booleanPreferencesKey("show_audio_diagnostics_strip")
        internal val KEY_SURFACE_VIEW_FALLBACK = booleanPreferencesKey("use_surface_view_fallback")

        fun decode(prefs: Preferences): AppSettings {
            val mode = InputMode.fromRawValue(prefs[KEY_INPUT_MODE])
            val sensitivity = AppSettings.snapSensitivity(
                prefs[KEY_TRACKPAD_SENSITIVITY] ?: AppSettings.DEFAULT_SENSITIVITY,
            )
            val naturalScrolling = prefs[KEY_NATURAL_SCROLLING] ?: true
            val videoScaleMode = VideoScaleMode.fromRawValue(prefs[KEY_VIDEO_SCALE_MODE])
            val muteHostAudio = prefs[KEY_MUTE_HOST_AUDIO] ?: true
            val deliveryRaw = prefs[KEY_AUDIO_DELIVERY_MODE] ?: AudioDeliveryMode.QUALITY_PRIORITY.rawValue
            val deliveryMode = if (deliveryRaw == AudioDeliveryMode.LOW_LATENCY.rawValue) {
                AudioDeliveryMode.LOW_LATENCY
            } else {
                AudioDeliveryMode.QUALITY_PRIORITY
            }
            val audioProfile = AudioQualityPreference.fromRawValue(prefs[KEY_AUDIO_PROFILE])
            val allowMix = prefs[KEY_ALLOW_AUDIO_MIX] ?: false
            val displayPreset = DisplayPreset.fromRawValue(prefs[KEY_DISPLAY_PRESET])
            val dataSaver = prefs[KEY_ADAPTIVE_DATA_SAVER] ?: false
            val autoKeyboard = prefs[KEY_AUTO_KEYBOARD] ?: true
            val clipboardSync = prefs[KEY_CLIPBOARD_SYNC] ?: true
            val streamHud = prefs[KEY_STREAM_QUALITY_HUD] ?: false
            val audioDiagStrip = prefs[KEY_AUDIO_DIAGNOSTICS_STRIP] ?: false
            val useSurfaceViewFallback = prefs[KEY_SURFACE_VIEW_FALLBACK] ?: false
            return AppSettings(
                inputMode = mode,
                trackpadSensitivity = sensitivity,
                isNaturalScrollingEnabled = naturalScrolling,
                videoScaleMode = videoScaleMode,
                muteHostAudio = muteHostAudio,
                audioDeliveryMode = deliveryMode,
                preferredAudioProfile = audioProfile,
                allowAudioMixWithOthers = allowMix,
                defaultDisplayPreset = displayPreset,
                adaptiveDataSaver = dataSaver,
                autoShowKeyboardOnTextInput = autoKeyboard,
                clipboardSyncEnabled = clipboardSync,
                streamQualityHudEnabled = streamHud,
                showAudioDiagnosticsStrip = audioDiagStrip,
                useSurfaceViewFallback = useSurfaceViewFallback,
            )
        }
    }
}
