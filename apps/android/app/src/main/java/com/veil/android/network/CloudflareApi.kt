package com.veil.android.network

import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder

/**
 * Cloudflare REST + D1 + GraphQL Analytics API client aligned 1:1 with iOS `CloudflareAPI`,
 * `Mailbox`, and `CloudflareUsage`.
 */
class CloudflareApi(
    token: String,
    private val httpClient: CloudflareHttpClient = DefaultCloudflareHttpClient,
) {
    private val bearerToken = token.trim()

    suspend fun accounts(): List<CloudflareAccount> {
        val data = perform("GET", "accounts")
        val arr = extractResultArray(data) ?: throw CloudflareException.Denied("Cloudflare 的回复里没有结果")
        return buildList {
            for (i in 0 until arr.length()) {
                CloudflareAccount.fromJsonOrNull(arr.optJSONObject(i))?.let(::add)
            }
        }
    }

    suspend fun database(name: String = CloudflareMailbox.DATABASE_NAME, account: CloudflareAccount): CloudflareDatabase? {
        val data = perform("GET", "accounts/${account.id}/d1/database", query = mapOf("name" to name))
        val arr = extractResultArray(data) ?: throw CloudflareException.Denied("Cloudflare 的回复里没有结果")
        for (i in 0 until arr.length()) {
            val db = CloudflareDatabase.fromJsonOrNull(arr.optJSONObject(i))
            if (db != null && db.name == name) return db
        }
        return null
    }

    suspend fun findMailbox(account: CloudflareAccount): CloudflareMailbox? =
        database(CloudflareMailbox.DATABASE_NAME, account)?.let { CloudflareMailbox(account, it) }

    suspend fun queryRows(
        sql: String,
        params: List<String> = emptyList(),
        mailbox: CloudflareMailbox,
    ): List<JSONObject> {
        val body = JSONObject()
            .put("sql", sql)
            .put("params", JSONArray(params))
            .toString()
            .toByteArray(Charsets.UTF_8)
        val data = perform(
            method = "POST",
            path = "accounts/${mailbox.account.id}/d1/database/${mailbox.database.uuid}/query",
            body = body,
        )
        return parseQueryRows(data)
    }

    suspend fun fetchHosts(mailbox: CloudflareMailbox): List<CloudflareDiscoveredHost> {
        val rows = queryRows("SELECT key, name, addresses FROM host", mailbox = mailbox)
        return parseHostRows(rows)
    }

    suspend fun fetchIceServers(mailbox: CloudflareMailbox, hostKey: String): List<IceServerEntry> {
        val rows = queryRows(
            sql = "SELECT iceServers FROM host WHERE key = ?1",
            params = listOf(hostKey),
            mailbox = mailbox,
        )
        val raw = rows.firstOrNull()?.optString("iceServers", "")?.takeIf { it.isNotBlank() }
            ?: return emptyList()
        return IceServerEntry.decodeList(raw)
    }

    suspend fun sendSignal(
        mailbox: CloudflareMailbox,
        body: SignalBody,
        sender: String,
        recipient: String,
    ) {
        queryRows(
            sql = "INSERT INTO signal (recipient, sender, body, created) VALUES (?1, ?2, ?3, unixepoch())",
            params = listOf(recipient, sender, body.encodeJson()),
            mailbox = mailbox,
        )
    }

    suspend fun takeSignals(mailbox: CloudflareMailbox, recipient: String): List<CloudflareSignal> {
        val rows = queryRows(
            sql = "DELETE FROM signal WHERE recipient = ?1 OR created < unixepoch() - ${SignalBody.LIFETIME_SECONDS} " +
                "RETURNING id, sender, recipient, body",
            params = listOf(recipient),
            mailbox = mailbox,
        )
        return parseSignalRows(rows, recipient)
    }

    suspend fun fetchUsage(
        account: CloudflareAccount,
        nowEpochMs: Long = System.currentTimeMillis(),
    ): CloudflareUsage {
        val (today, monthStart) = CloudflareUsage.utcDatePair(nowEpochMs)
        val req = JSONObject()
            .put("query", CloudflareUsage.GRAPHQL_QUERY)
            .put(
                "variables",
                JSONObject()
                    .put("account", account.id)
                    .put("today", today)
                    .put("monthStart", monthStart),
            )
            .toString()
            .toByteArray(Charsets.UTF_8)
        val data = perform(method = "POST", path = "graphql", body = req)
        return parseUsageReply(data)
    }

    private suspend fun perform(
        method: String,
        path: String,
        query: Map<String, String> = emptyMap(),
        body: ByteArray? = null,
    ): ByteArray {
        val queryString = if (query.isEmpty()) {
            ""
        } else {
            "?" + query.entries.joinToString("&") { (k, v) ->
                "${URLEncoder.encode(k, "UTF-8")}=${URLEncoder.encode(v, "UTF-8")}"
            }
        }
        val headers = LinkedHashMap<String, String>()
        headers["Authorization"] = "Bearer $bearerToken"
        if (body != null) {
            headers["Content-Type"] = "application/json"
        }
        return httpClient.request(method, "$API_BASE$path$queryString", headers, body).body
    }

    companion object {
        const val API_BASE = "https://api.cloudflare.com/client/v4/"

        internal fun extractResultArray(data: ByteArray): JSONArray? {
            val env = parseEnvelope(data)
            if (env.isNull("result")) return null
            return env.optJSONArray("result")
        }

        internal fun parseEnvelope(data: ByteArray): JSONObject {
            val text = String(data, Charsets.UTF_8)
            val env = runCatching { JSONObject(text) }.getOrNull()
                ?: throw CloudflareException.Denied(text.take(500))
            if (!env.optBoolean("success", false)) {
                val errs = env.optJSONArray("errors")
                val msg = if (errs != null && errs.length() > 0) {
                    buildList {
                        for (i in 0 until errs.length()) {
                            val e = errs.optJSONObject(i) ?: continue
                            add("${e.optString("message", "Unknown error")}（${e.optInt("code", 0)}）")
                        }
                    }.joinToString("；")
                } else {
                    text.take(500)
                }
                throw CloudflareException.Denied(msg)
            }
            return env
        }

        internal fun parseQueryRows(data: ByteArray): List<JSONObject> {
            val statements = extractResultArray(data)
                ?: throw CloudflareException.Denied("Cloudflare 的回复里没有结果")
            return buildList {
                for (i in 0 until statements.length()) {
                    val stmt = statements.optJSONObject(i) ?: continue
                    val rows = stmt.optJSONArray("results") ?: continue
                    for (j in 0 until rows.length()) {
                        rows.optJSONObject(j)?.let(::add)
                    }
                }
            }
        }

        internal fun parseHostRows(rows: List<JSONObject>): List<CloudflareDiscoveredHost> =
            rows.mapNotNull { row ->
                val key = row.optString("key", "").takeIf { it.isNotBlank() } ?: return@mapNotNull null
                val name = row.optString("name", "").takeIf { it.isNotBlank() } ?: return@mapNotNull null
                val rawAddresses = row.optString("addresses", "")
                val arr = runCatching { JSONArray(rawAddresses) }.getOrNull() ?: return@mapNotNull null
                val addrs = buildList {
                    for (i in 0 until arr.length()) {
                        val s = arr.opt(i)
                        if (s !is String) return@mapNotNull null
                        add(s)
                    }
                }
                CloudflareDiscoveredHost(key = key, name = name, addresses = addrs.take(3))
            }

        internal fun parseSignalRows(rows: List<JSONObject>, recipient: String): List<CloudflareSignal> =
            rows.mapNotNull { row ->
                val rowRecipient = row.optString("recipient", "")
                if (rowRecipient != recipient) return@mapNotNull null
                CloudflareSignal(
                    id = row.optLong("id", 0L),
                    sender = row.optString("sender", ""),
                    recipient = rowRecipient,
                    body = row.optString("body", ""),
                )
            }.sortedBy { it.id }

        internal fun parseUsageReply(data: ByteArray): CloudflareUsage {
            val text = String(data, Charsets.UTF_8)
            val root = runCatching { JSONObject(text) }.getOrNull()
                ?: throw CloudflareException.Denied(text.take(500))
            val errors = root.optJSONArray("errors")
            if (errors != null && errors.length() > 0) {
                val msg = buildList {
                    for (i in 0 until errors.length()) {
                        val e = errors.optJSONObject(i) ?: continue
                        val m = e.optString("message", "").takeIf { it.isNotBlank() }
                        if (m != null) add(m)
                    }
                }.joinToString("；")
                throw CloudflareException.Denied(msg.ifEmpty { text.take(500) })
            }
            val dataObj = root.optJSONObject("data")
                ?: throw CloudflareException.Denied(text.take(500))
            val accounts = dataObj.optJSONObject("viewer")?.optJSONArray("accounts")
                ?: throw CloudflareException.NoAccount
            val groups = accounts.optJSONObject(0) ?: throw CloudflareException.NoAccount

            fun sumField(arrayKey: String, field: String): Long {
                val arr = groups.optJSONArray(arrayKey) ?: return 0L
                var total = 0L
                for (i in 0 until arr.length()) {
                    total += arr.optJSONObject(i)?.optJSONObject("sum")?.optLong(field, 0L) ?: 0L
                }
                return total
            }

            return CloudflareUsage(
                rowsReadToday = sumField("today", "rowsRead"),
                rowsWrittenToday = sumField("today", "rowsWritten"),
                rowsReadThisMonth = sumField("month", "rowsRead"),
                rowsWrittenThisMonth = sumField("month", "rowsWritten"),
                turnEgressThisMonth = sumField("turn", "egressBytes"),
            )
        }
    }
}
