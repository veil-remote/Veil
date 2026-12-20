package com.veil.android.storage

import android.content.Context
import androidx.compose.runtime.Immutable
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.veil.protocol.DesktopMode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

private val Context.veilDataStore: DataStore<Preferences> by preferencesDataStore(name = "veil_prefs")

enum class HostQualityPreset(val rawValue: String, val displayTitle: String) {
    AUTO("auto", "自动"),
    HIGH("high", "高画质"),
    BALANCED("balanced", "均衡"),
    DATA_SAVER("dataSaver", "流畅省流"),
    CUSTOM("custom", "自定义");

    companion object {
        fun fromRawValue(raw: String?): HostQualityPreset =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
    }
}

enum class HostScaleOption(val rawValue: String, val displayTitle: String, val scaleValue: Double?) {
    AUTO("auto", "自动", null),
    SCALE_100("100", "100%", 1.0),
    SCALE_75("75", "75%", 0.75),
    SCALE_50("50", "50%", 0.5);

    companion object {
        fun fromRawValue(raw: String?): HostScaleOption =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
    }
}

enum class HostFpsOption(val rawValue: String, val displayTitle: String, val fpsValue: Int?) {
    AUTO("auto", "自动", null),
    FPS_60("60", "60 fps", 60),
    FPS_30("30", "30 fps", 30);

    companion object {
        fun fromRawValue(raw: String?): HostFpsOption =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
    }
}

enum class HostBitrateOption(val rawValue: String, val displayTitle: String, val bps: Int?) {
    AUTO("auto", "自动", null),
    MBPS_20("20", "20 Mbps", 20_000_000),
    MBPS_12("12", "12 Mbps", 12_000_000),
    MBPS_6("6", "6 Mbps", 6_000_000),
    MBPS_3("3", "3 Mbps", 3_000_000);

    companion object {
        fun fromRawValue(raw: String?): HostBitrateOption =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
    }
}

@Immutable
data class ResolvedHostQuality(
    val maxBitrateBps: Int,
    val maxFps: Int,
    val scale: Double,
)

@Immutable
data class HostQualitySettings(
    val preset: HostQualityPreset = HostQualityPreset.AUTO,
    val customScale: HostScaleOption = HostScaleOption.AUTO,
    val customFps: HostFpsOption = HostFpsOption.AUTO,
    val customBitrate: HostBitrateOption = HostBitrateOption.AUTO,
) {
    fun resolve(adaptiveDataSaver: Boolean): ResolvedHostQuality {
        val autoBitrate = if (adaptiveDataSaver) 8_000_000 else 30_000_000
        return when (preset) {
            HostQualityPreset.AUTO -> ResolvedHostQuality(autoBitrate, 60, 1.0)
            HostQualityPreset.HIGH -> ResolvedHostQuality(30_000_000, 60, 1.0)
            HostQualityPreset.BALANCED -> ResolvedHostQuality(12_000_000, 60, 0.75)
            HostQualityPreset.DATA_SAVER -> ResolvedHostQuality(4_000_000, 30, 0.5)
            HostQualityPreset.CUSTOM -> ResolvedHostQuality(
                maxBitrateBps = customBitrate.bps ?: autoBitrate,
                maxFps = customFps.fpsValue ?: 60,
                scale = customScale.scaleValue ?: 1.0,
            )
        }
    }

    fun summaryLabel(adaptiveDataSaver: Boolean = false): String = when (preset) {
        HostQualityPreset.AUTO -> if (adaptiveDataSaver) "自动 · 省流上限 8 Mbps" else "自动（推荐）"
        HostQualityPreset.HIGH -> "高画质 · 100% · 60fps · 30 Mbps"
        HostQualityPreset.BALANCED -> "均衡 · 75% · 60fps · 12 Mbps"
        HostQualityPreset.DATA_SAVER -> "流畅省流 · 50% · 30fps · 4 Mbps"
        HostQualityPreset.CUSTOM -> {
            val scale = customScale.displayTitle
            val fps = customFps.displayTitle
            val br = customBitrate.displayTitle
            "自定义 · $scale · $fps · $br"
        }
    }

    fun toJson(): JSONObject = JSONObject()
        .put("preset", preset.rawValue)
        .put("customScale", customScale.rawValue)
        .put("customFps", customFps.rawValue)
        .put("customBitrate", customBitrate.rawValue)

    companion object {
        fun fromJson(obj: JSONObject?): HostQualitySettings {
            if (obj == null) return HostQualitySettings()
            return HostQualitySettings(
                preset = HostQualityPreset.fromRawValue(obj.optString("preset")),
                customScale = HostScaleOption.fromRawValue(obj.optString("customScale")),
                customFps = HostFpsOption.fromRawValue(obj.optString("customFps")),
                customBitrate = HostBitrateOption.fromRawValue(obj.optString("customBitrate")),
            )
        }
    }
}

@Immutable
data class TrustedHost(
    val hostKey: String,
    val name: String,
    val addresses: List<String>,
    val lastConnectedAtMs: Long,
    val isPinned: Boolean = false,
    val shortcutConfig: HostShortcutConfig = HostShortcutConfig(),
    val muteHostAudio: Boolean = true,
    val desktopModePreference: DesktopMode = DesktopMode.SINGLE_APP,
    val customName: String? = null,
    val interactionMode: InputMode? = null,
    val qualitySettings: HostQualitySettings = HostQualitySettings(),
    val macAddress: String? = null,
    val broadcastSubnet: String? = null,
    val autoReconnectAfterReboot: Boolean = true,
    val lastWakeSentAtMs: Long? = null,
) {
    val displayName: String
        get() = customName?.trim()?.takeIf { it.isNotEmpty() } ?: name

    val shortKey: String
        get() = hostKey.take(12)

    fun toJson(): JSONObject = JSONObject()
        .put("hostKey", hostKey)
        .put("name", name)
        .put("addresses", JSONArray(addresses))
        .put("lastConnectedAtMs", lastConnectedAtMs)
        .put("isPinned", isPinned)
        .put("shortcutConfig", shortcutConfig.toJson())
        .put("muteHostAudio", muteHostAudio)
        .put("desktopModePreference", desktopModePreference.rawValue)
        .apply {
            if (!customName.isNullOrBlank()) put("customName", customName.trim())
            if (interactionMode != null) put("interactionMode", interactionMode.rawValue)
            put("qualitySettings", qualitySettings.toJson())
            if (!macAddress.isNullOrBlank()) put("macAddress", macAddress.trim())
            if (!broadcastSubnet.isNullOrBlank()) put("broadcastSubnet", broadcastSubnet.trim())
            put("autoReconnectAfterReboot", autoReconnectAfterReboot)
            if (lastWakeSentAtMs != null && lastWakeSentAtMs > 0L) put("lastWakeSentAtMs", lastWakeSentAtMs)
        }

    companion object {
        fun fromJson(obj: JSONObject): TrustedHost? {
            val hostKey = obj.optString("hostKey").trim().lowercase()
            if (hostKey.isEmpty()) return null
            val addressesArr = obj.optJSONArray("addresses") ?: JSONArray()
            val addresses = buildList {
                for (i in 0 until addressesArr.length()) {
                    val addr = addressesArr.optString(i).trim()
                    if (addr.isNotEmpty()) add(addr)
                }
            }
            val desktopRaw = obj.optInt("desktopModePreference", DesktopMode.SINGLE_APP.rawValue)
            val desktopMode = if (desktopRaw == DesktopMode.FULL_DESKTOP.rawValue) {
                DesktopMode.FULL_DESKTOP
            } else {
                DesktopMode.SINGLE_APP
            }
            val customName = obj.optString("customName", "").trim().takeIf { it.isNotEmpty() }
            val interactionMode = InputMode.fromRawValueOrNull(obj.optString("interactionMode", ""))
            val qualitySettings = HostQualitySettings.fromJson(obj.optJSONObject("qualitySettings"))
            val macAddress = obj.optString("macAddress", "").trim().takeIf { it.isNotEmpty() }
            val broadcastSubnet = obj.optString("broadcastSubnet", "").trim().takeIf { it.isNotEmpty() }
            val autoReconnectAfterReboot = obj.optBoolean("autoReconnectAfterReboot", true)
            val lastWakeSentAtMs = if (obj.has("lastWakeSentAtMs")) {
                obj.optLong("lastWakeSentAtMs", 0L).takeIf { it > 0L }
            } else null

            return TrustedHost(
                hostKey = hostKey,
                name = obj.optString("name", hostKey.take(8)),
                addresses = addresses,
                lastConnectedAtMs = obj.optLong("lastConnectedAtMs", 0L),
                isPinned = obj.optBoolean("isPinned", false),
                shortcutConfig = HostShortcutConfig.fromJson(obj.optJSONObject("shortcutConfig")),
                muteHostAudio = obj.optBoolean("muteHostAudio", true),
                desktopModePreference = desktopMode,
                customName = customName,
                interactionMode = interactionMode,
                qualitySettings = qualitySettings,
                macAddress = macAddress,
                broadcastSubnet = broadcastSubnet,
                autoReconnectAfterReboot = autoReconnectAfterReboot,
                lastWakeSentAtMs = lastWakeSentAtMs,
            )
        }
    }
}

class TrustedHostStore(
    private val dataStore: DataStore<Preferences>,
    scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) {
    constructor(context: Context, scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)) :
        this(context.veilDataStore, scope)

    private val _hosts = MutableStateFlow<List<TrustedHost>>(emptyList())
    val hosts: StateFlow<List<TrustedHost>> = _hosts.asStateFlow()

    init {
        scope.launch {
            dataStore.data
                .map { prefs -> decodeHosts(prefs[KEY_HOSTS_JSON]) }
                .collect { _hosts.value = it }
        }
    }

    suspend fun upsert(host: TrustedHost) {
        updateAll { list ->
            val key = host.hostKey.trim().lowercase()
            val normalized = host.copy(hostKey = key)
            val updated = list.filterNot { it.hostKey == key } + normalized
            sortHosts(updated)
        }
    }

    suspend fun remove(hostKey: String) {
        val key = hostKey.trim().lowercase()
        updateAll { list -> list.filterNot { it.hostKey == key } }
    }

    suspend fun updateShortcutConfig(hostKey: String, config: HostShortcutConfig) {
        updateOne(hostKey) { it.copy(shortcutConfig = config) }
    }

    suspend fun updateMuteHostAudio(hostKey: String, mute: Boolean) {
        updateOne(hostKey) { it.copy(muteHostAudio = mute) }
    }

    suspend fun updateDesktopMode(hostKey: String, mode: DesktopMode) {
        updateOne(hostKey) { it.copy(desktopModePreference = mode) }
    }

    suspend fun updatePinned(hostKey: String, pinned: Boolean) {
        updateOne(hostKey) { it.copy(isPinned = pinned) }
    }

    suspend fun updateInteractionMode(hostKey: String, mode: InputMode?) {
        updateOne(hostKey) { it.copy(interactionMode = mode) }
    }

    suspend fun recordWakeSent(hostKey: String, atMs: Long = System.currentTimeMillis()) {
        updateOne(hostKey) { it.copy(lastWakeSentAtMs = atMs) }
    }

    suspend fun updateHostDetails(hostKey: String, name: String, addresses: List<String>) {
        val cleanName = name.trim()
        val cleanAddresses = addresses.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        updateOne(hostKey) { host ->
            host.copy(
                name = cleanName.ifEmpty { host.name },
                addresses = cleanAddresses.ifEmpty { host.addresses },
            )
        }
    }

    suspend fun updateHostConfig(
        hostKey: String,
        customName: String?,
        isPinned: Boolean,
        addresses: List<String>,
        qualitySettings: HostQualitySettings,
        shortcutConfig: HostShortcutConfig,
        interactionMode: InputMode?,
        macAddress: String?,
        broadcastSubnet: String?,
        autoReconnectAfterReboot: Boolean,
    ) {
        val cleanAddresses = addresses.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        val cleanCustomName = customName?.trim()?.takeIf { it.isNotEmpty() }
        val cleanMac = macAddress?.trim()?.takeIf { it.isNotEmpty() }
        val cleanBroadcast = broadcastSubnet?.trim()?.takeIf { it.isNotEmpty() }
        updateOne(hostKey) { host ->
            host.copy(
                customName = cleanCustomName,
                isPinned = isPinned,
                addresses = cleanAddresses.ifEmpty { host.addresses },
                qualitySettings = qualitySettings,
                shortcutConfig = shortcutConfig,
                interactionMode = interactionMode,
                macAddress = cleanMac,
                broadcastSubnet = cleanBroadcast,
                autoReconnectAfterReboot = autoReconnectAfterReboot,
            )
        }
    }

    suspend fun touchConnected(hostKey: String, nowMs: Long = System.currentTimeMillis()) {
        updateOne(hostKey) { it.copy(lastConnectedAtMs = nowMs) }
    }

    private suspend fun updateOne(hostKey: String, transform: (TrustedHost) -> TrustedHost) {
        val key = hostKey.trim().lowercase()
        updateAll { list ->
            sortHosts(list.map { if (it.hostKey == key) transform(it) else it })
        }
    }

    private suspend fun updateAll(transform: (List<TrustedHost>) -> List<TrustedHost>) {
        dataStore.edit { prefs ->
            val current = decodeHosts(prefs[KEY_HOSTS_JSON])
            val next = transform(current)
            prefs[KEY_HOSTS_JSON] = encodeHosts(next)
            _hosts.value = next
        }
    }

    companion object {
        private val KEY_HOSTS_JSON = stringPreferencesKey("trusted_hosts_json")

        fun encodeHosts(hosts: List<TrustedHost>): String {
            val arr = JSONArray()
            hosts.forEach { arr.put(it.toJson()) }
            return arr.toString()
        }

        fun decodeHosts(raw: String?): List<TrustedHost> {
            if (raw.isNullOrBlank()) return emptyList()
            val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()
            val result = ArrayList<TrustedHost>(arr.length())
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                TrustedHost.fromJson(obj)?.let(result::add)
            }
            return sortHosts(result)
        }

        private fun sortHosts(hosts: List<TrustedHost>): List<TrustedHost> =
            hosts.sortedWith(
                compareByDescending<TrustedHost> { it.isPinned }
                    .thenByDescending { it.lastConnectedAtMs }
                    .thenBy { it.displayName.lowercase() },
            )
    }
}
