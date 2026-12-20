package com.veil.android.network

import androidx.compose.runtime.Immutable
import org.json.JSONArray
import org.json.JSONObject
import uniffi.pinnace_ffi.Mapping
import java.security.SecureRandom
import java.time.Instant
import java.time.YearMonth
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit

/**
 * STUN/TURN server descriptor matching iOS `IceServerEntry` (`SignalBody.swift`).
 * Empty/null `username` and `credential` are omitted when serialized to JSON.
 */
@Immutable
data class IceServerEntry(
    val urls: List<String>,
    val username: String? = null,
    val credential: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("urls", JSONArray(urls))
        if (!username.isNullOrEmpty()) put("username", username)
        if (!credential.isNullOrEmpty()) put("credential", credential)
    }

    companion object {
        fun fromJson(obj: JSONObject): IceServerEntry? {
            val urlsArr = obj.optJSONArray("urls") ?: return null
            val urls = buildList {
                for (i in 0 until urlsArr.length()) {
                    val value = urlsArr.optString(i, "").trim()
                    if (value.isNotEmpty()) add(value)
                }
            }
            if (urls.isEmpty()) return null
            val user = if (obj.isNull("username")) null else obj.optString("username", "").takeIf { it.isNotEmpty() }
            val cred = if (obj.isNull("credential")) null else obj.optString("credential", "").takeIf { it.isNotEmpty() }
            return IceServerEntry(urls = urls, username = user, credential = cred)
        }

        fun decodeList(raw: String): List<IceServerEntry> {
            val arr = JSONArray(raw)
            return buildList {
                for (i in 0 until arr.length()) {
                    val item = arr.optJSONObject(i) ?: continue
                    fromJson(item)?.let(::add)
                }
            }
        }

        fun encodeList(entries: List<IceServerEntry>): String =
            JSONArray(entries.map(IceServerEntry::toJson)).toString()
    }
}

/** Public STUN servers shared with iOS `StunServers` (`SignalBody.swift`). */
object StunServers {
    val DEFAULTS: List<String> = listOf(
        "stun:stun.hitv.com:3478",
        "stun:stun.chat.bilibili.com:3478",
        "stun:stun.cloudflare.com:3478",
    )

    val ENTRY: IceServerEntry = IceServerEntry(urls = DEFAULTS)
}

/** NAT mapping classification exchanged inside `SignalBody` (`SignalBody.swift`). */
enum class SignalMapping(val wireValue: String) {
    INDEPENDENT("independent"),
    DEPENDENT("dependent"),
    UNKNOWN("unknown");

    fun toFfi(): Mapping = when (this) {
        INDEPENDENT -> Mapping.INDEPENDENT
        DEPENDENT -> Mapping.DEPENDENT
        UNKNOWN -> Mapping.UNKNOWN
    }

    companion object {
        fun fromWireOrNull(raw: String?): SignalMapping? =
            entries.firstOrNull { it.wireValue == raw }

        fun fromFfi(mapping: Mapping): SignalMapping = when (mapping) {
            Mapping.INDEPENDENT -> INDEPENDENT
            Mapping.DEPENDENT -> DEPENDENT
            Mapping.UNKNOWN -> UNKNOWN
        }
    }
}

@Immutable
data class SignalIce(
    val attempt: String,
    val ufrag: String,
    val pwd: String,
    val candidates: List<String>,
    val nat: SignalMapping,
)

/**
 * Signaling payload exchanged through the Cloudflare D1 `"pinnace"` mailbox.
 * Flat 6-key JSON object matching iOS `SignalBody` (`SignalBody.swift`) 1:1.
 */
sealed interface SignalBody {
    val ice: SignalIce

    data class Offer(override val ice: SignalIce) : SignalBody
    data class Answer(override val ice: SignalIce) : SignalBody

    fun encodeJson(): String {
        val kind = when (this) {
            is Offer -> "offer"
            is Answer -> "answer"
        }
        return JSONObject()
            .put("type", kind)
            .put("attempt", ice.attempt)
            .put("ufrag", ice.ufrag)
            .put("pwd", ice.pwd)
            .put("candidates", JSONArray(ice.candidates))
            .put("nat", ice.nat.wireValue)
            .toString()
    }

    companion object {
        const val LIFETIME_SECONDS: Int = 300
        private val secureRandom = SecureRandom()

        /** 16 random bytes formatted as 32 lowercase hex characters. */
        fun newAttempt(): String {
            val bytes = ByteArray(16)
            secureRandom.nextBytes(bytes)
            val hex = CharArray(32)
            val digits = "0123456789abcdef"
            for (i in bytes.indices) {
                val v = bytes[i].toInt() and 0xFF
                hex[i * 2] = digits[v ushr 4]
                hex[i * 2 + 1] = digits[v and 0x0F]
            }
            return String(hex)
        }

        /**
         * Strictly parses a signal JSON body; ignores unknown extra fields and returns `null`
         * for malformed JSON, unknown `type`, missing/non-string required fields, or unknown `nat`.
         */
        fun decodeJsonOrNull(raw: String): SignalBody? {
            val obj = runCatching { JSONObject(raw) }.getOrNull() ?: return null
            val type = requireStringField(obj, "type") ?: return null
            if (type != "offer" && type != "answer") return null
            val attempt = requireStringField(obj, "attempt") ?: return null
            val ufrag = requireStringField(obj, "ufrag") ?: return null
            val pwd = requireStringField(obj, "pwd") ?: return null
            val natRaw = requireStringField(obj, "nat") ?: return null
            val nat = SignalMapping.fromWireOrNull(natRaw) ?: return null
            val candidatesArr = obj.opt("candidates") as? JSONArray ?: return null
            val candidates = ArrayList<String>(candidatesArr.length())
            for (i in 0 until candidatesArr.length()) {
                val value = candidatesArr.opt(i)
                if (value !is String) return null
                candidates.add(value)
            }
            val ice = SignalIce(
                attempt = attempt,
                ufrag = ufrag,
                pwd = pwd,
                candidates = candidates,
                nat = nat,
            )
            return if (type == "offer") Offer(ice) else Answer(ice)
        }

        private fun requireStringField(obj: JSONObject, key: String): String? {
            if (!obj.has(key) || obj.isNull(key)) return null
            val value = obj.opt(key)
            return value as? String
        }
    }
}

@Immutable
data class CloudflareSignal(
    val id: Long,
    val sender: String,
    val recipient: String,
    val body: String,
) {
    val content: SignalBody? get() = SignalBody.decodeJsonOrNull(body)
}

@Immutable
data class CloudflareAccount(
    val id: String,
    val name: String,
) {
    fun toJson(): JSONObject = JSONObject().put("id", id).put("name", name)

    companion object {
        fun fromJsonOrNull(obj: JSONObject?): CloudflareAccount? {
            if (obj == null) return null
            val id = obj.optString("id", "").takeIf { it.isNotBlank() } ?: return null
            val name = obj.optString("name", "").takeIf { it.isNotBlank() } ?: id
            return CloudflareAccount(id = id, name = name)
        }
    }
}

@Immutable
data class CloudflareDatabase(
    val uuid: String,
    val name: String,
) {
    fun toJson(): JSONObject = JSONObject().put("uuid", uuid).put("name", name)

    companion object {
        fun fromJsonOrNull(obj: JSONObject?): CloudflareDatabase? {
            if (obj == null) return null
            val uuid = obj.optString("uuid", "").takeIf { it.isNotBlank() } ?: return null
            val name = obj.optString("name", "").takeIf { it.isNotBlank() } ?: return null
            return CloudflareDatabase(uuid = uuid, name = name)
        }
    }
}

@Immutable
data class CloudflareMailbox(
    val account: CloudflareAccount,
    val database: CloudflareDatabase,
) {
    fun toJsonString(): String = JSONObject()
        .put("account", account.toJson())
        .put("database", database.toJson())
        .toString()

    companion object {
        const val DATABASE_NAME = "pinnace"

        fun fromJsonOrNull(raw: String): CloudflareMailbox? {
            val obj = runCatching { JSONObject(raw) }.getOrNull() ?: return null
            val account = CloudflareAccount.fromJsonOrNull(obj.optJSONObject("account")) ?: return null
            val db = CloudflareDatabase.fromJsonOrNull(obj.optJSONObject("database")) ?: return null
            return CloudflareMailbox(account = account, database = db)
        }
    }
}

/** A Mac host discovered in the shared D1 `"pinnace"` mailbox (max 3 local addresses). */
@Immutable
data class CloudflareDiscoveredHost(
    val key: String,
    val name: String,
    val addresses: List<String>,
) {
    val cappedAddresses: List<String> = addresses.take(3)
}

@Immutable
data class CloudflareTokens(
    val accessToken: String,
    val refreshToken: String,
    val expiryEpochMs: Long,
) {
    fun toJsonString(): String = JSONObject()
        .put("accessToken", accessToken)
        .put("refreshToken", refreshToken)
        .put("expiryEpochMs", expiryEpochMs)
        .toString()

    companion object {
        fun fromJsonOrNull(raw: String): CloudflareTokens? {
            val obj = runCatching { JSONObject(raw) }.getOrNull() ?: return null
            val access = obj.optString("accessToken", "").takeIf { it.isNotBlank() } ?: return null
            val refresh = obj.optString("refreshToken", "").takeIf { it.isNotBlank() } ?: return null
            if (!obj.has("expiryEpochMs")) return null
            val expiry = obj.optLong("expiryEpochMs", 0L)
            return CloudflareTokens(accessToken = access, refreshToken = refresh, expiryEpochMs = expiry)
        }
    }
}

@Immutable
data class CloudflarePendingOAuth(
    val state: String,
    val verifier: String,
    val redirectUrl: String,
    val createdAtMs: Long,
) {
    fun isExpired(nowMs: Long = System.currentTimeMillis()): Boolean =
        nowMs - createdAtMs > VALIDITY_MS

    fun toJsonString(): String = JSONObject()
        .put("state", state)
        .put("verifier", verifier)
        .put("redirectUrl", redirectUrl)
        .put("createdAtMs", createdAtMs)
        .toString()

    companion object {
        const val VALIDITY_MS: Long = 10 * 60 * 1_000L

        fun fromJsonOrNull(raw: String): CloudflarePendingOAuth? {
            val obj = runCatching { JSONObject(raw) }.getOrNull() ?: return null
            val state = obj.optString("state", "").takeIf { it.isNotBlank() } ?: return null
            val verifier = obj.optString("verifier", "").takeIf { it.isNotBlank() } ?: return null
            val redirectUrl = obj.optString("redirectUrl", "").takeIf { it.isNotBlank() } ?: return null
            val created = obj.optLong("createdAtMs", 0L)
            return CloudflarePendingOAuth(state, verifier, redirectUrl, created)
        }
    }
}

@Immutable
data class CloudflareUsageMeter(
    val title: String,
    val used: Long,
    val limit: Long,
    val isRows: Boolean,
    val resetsEpochMs: Long,
) {
    val fraction: Float
        get() = if (limit <= 0L) 0f else (used.toDouble() / limit.toDouble()).toFloat().coerceIn(0f, 1f)

    fun summaryText(nowMs: Long = System.currentTimeMillis()): String {
        val pctText = when {
            used > 0L && fraction < 0.01f -> "<1%"
            else -> "${(fraction * 100f).toInt()}%"
        }
        val remainingMs = resetsEpochMs - nowMs
        val resetInstant = Instant.ofEpochMilli(resetsEpochMs).atZone(ZoneOffset.UTC)
        val resetText = if (remainingMs < 86_400_000L) {
            DateTimeFormatter.ofPattern("HH:mm 'UTC'").format(resetInstant)
        } else {
            DateTimeFormatter.ofPattern("M/d").format(resetInstant)
        }
        return "已使用 $pctText · $resetText 重置"
    }

    val detailText: String
        get() = "${formatValue(used)} / ${formatValue(limit)}"

    private fun formatValue(value: Long): String = if (isRows) {
        when {
            value >= 1_000_000_000L -> String.format(java.util.Locale.US, "%.1fB", value / 1_000_000_000.0)
            value >= 1_000_000L -> String.format(java.util.Locale.US, "%.1fM", value / 1_000_000.0)
            value >= 1_000L -> String.format(java.util.Locale.US, "%.1fK", value / 1_000.0)
            else -> value.toString()
        }
    } else {
        when {
            value >= 1_000_000_000_000L -> String.format(java.util.Locale.US, "%.2f TB", value / 1_000_000_000_000.0)
            value >= 1_000_000_000L -> String.format(java.util.Locale.US, "%.2f GB", value / 1_000_000_000.0)
            value >= 1_000_000L -> String.format(java.util.Locale.US, "%.1f MB", value / 1_000_000.0)
            value >= 1_000L -> String.format(java.util.Locale.US, "%.1f KB", value / 1_000.0)
            else -> "$value B"
        }
    }
}

@Immutable
data class CloudflareUsage(
    val rowsReadToday: Long,
    val rowsWrittenToday: Long,
    val rowsReadThisMonth: Long,
    val rowsWrittenThisMonth: Long,
    val turnEgressThisMonth: Long,
) {
    fun meters(paysForWorkers: Boolean, nowEpochMs: Long = System.currentTimeMillis()): List<CloudflareUsageMeter> {
        val nowDate = Instant.ofEpochMilli(nowEpochMs).atZone(ZoneOffset.UTC).toLocalDate()
        val nextDayMs = nowDate.plusDays(1).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        val nextMonthMs = YearMonth.from(nowDate).plusMonths(1).atDay(1)
            .atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        val readLimit = if (paysForWorkers) WORKERS_PAID_READ_LIMIT else FREE_READ_LIMIT
        val writeLimit = if (paysForWorkers) WORKERS_PAID_WRITE_LIMIT else FREE_WRITE_LIMIT
        val d1ResetMs = if (paysForWorkers) nextMonthMs else nextDayMs

        return listOf(
            CloudflareUsageMeter(
                title = "D1 读取",
                used = if (paysForWorkers) rowsReadThisMonth else rowsReadToday,
                limit = readLimit,
                isRows = true,
                resetsEpochMs = d1ResetMs,
            ),
            CloudflareUsageMeter(
                title = "D1 写入",
                used = if (paysForWorkers) rowsWrittenThisMonth else rowsWrittenToday,
                limit = writeLimit,
                isRows = true,
                resetsEpochMs = d1ResetMs,
            ),
            CloudflareUsageMeter(
                title = "TURN 流量",
                used = turnEgressThisMonth,
                limit = TURN_FREE_BYTES,
                isRows = false,
                resetsEpochMs = nextMonthMs,
            ),
        )
    }

    companion object {
        const val FREE_READ_LIMIT: Long = 5_000_000L
        const val FREE_WRITE_LIMIT: Long = 100_000L
        const val WORKERS_PAID_READ_LIMIT: Long = 25_000_000_000L
        const val WORKERS_PAID_WRITE_LIMIT: Long = 50_000_000L
        const val TURN_FREE_BYTES: Long = 1_000_000_000_000L

        const val GRAPHQL_QUERY: String =
            """
            query (${'$'}account: string!, ${'$'}today: Date!, ${'$'}monthStart: Date!) {
              viewer {
                accounts(filter: { accountTag: ${'$'}account }) {
                  today: d1AnalyticsAdaptiveGroups(limit: 1, filter: { date_geq: ${'$'}today, date_leq: ${'$'}today }) {
                    sum { rowsRead rowsWritten }
                  }
                  month: d1AnalyticsAdaptiveGroups(limit: 1, filter: { date_geq: ${'$'}monthStart, date_leq: ${'$'}today }) {
                    sum { rowsRead rowsWritten }
                  }
                  turn: callsTurnUsageAdaptiveGroups(limit: 1, filter: { date_geq: ${'$'}monthStart, date_leq: ${'$'}today }) {
                    sum { egressBytes }
                  }
                }
              }
            }
            """

        fun utcDatePair(nowEpochMs: Long = System.currentTimeMillis()): Pair<String, String> {
            val today = Instant.ofEpochMilli(nowEpochMs).atZone(ZoneOffset.UTC).toLocalDate()
            val monthStart = YearMonth.from(today).atDay(1)
            return today.format(DateTimeFormatter.ISO_LOCAL_DATE) to
                monthStart.format(DateTimeFormatter.ISO_LOCAL_DATE)
        }
    }
}

sealed class CloudflareException(message: String) : Exception(message) {
    class Denied(val reason: String) : CloudflareException(reason)

    object NoRefreshToken : CloudflareException(
        "Cloudflare 没有给刷新令牌：OAuth 客户端需要允许 refresh_token 授权方式和 offline_access 权限",
    )

    class SignInExpired(val reason: String) : CloudflareException(
        "Cloudflare 登录已失效，需要重新开启远程连接（$reason）",
    )

    object NoAccount : CloudflareException("这个 Cloudflare 登录看不到任何账号")
}

internal fun Int.toSecondsMillis(): Long =
    ChronoUnit.SECONDS.duration.toMillis() * this.coerceAtLeast(0)
