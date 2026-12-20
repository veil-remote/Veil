package com.veil.android.network

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

data class CloudflareHttpResponse(
    val statusCode: Int,
    val body: ByteArray,
)

interface CloudflareHttpClient {
    suspend fun request(
        method: String,
        url: String,
        headers: Map<String, String>,
        body: ByteArray? = null,
    ): CloudflareHttpResponse
}

/** Zero-dependency `HttpURLConnection` client executed strictly on `Dispatchers.IO`. */
object DefaultCloudflareHttpClient : CloudflareHttpClient {
    private const val CONNECT_TIMEOUT_MS = 12_000
    private const val READ_TIMEOUT_MS = 20_000

    override suspend fun request(
        method: String,
        url: String,
        headers: Map<String, String>,
        body: ByteArray?,
    ): CloudflareHttpResponse = withContext(Dispatchers.IO) {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = CONNECT_TIMEOUT_MS
            readTimeout = READ_TIMEOUT_MS
            useCaches = false
            headers.forEach { (k, v) -> setRequestProperty(k, v) }
            if (body != null) {
                doOutput = true
                setFixedLengthStreamingMode(body.size)
                outputStream.use { it.write(body) }
            }
        }
        try {
            val code = conn.responseCode
            val stream = if (code in 200..399) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val bytes = stream?.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(4096)
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    out.write(buf, 0, n)
                }
                out.toByteArray()
            } ?: ByteArray(0)
            CloudflareHttpResponse(statusCode = code, body = bytes)
        } finally {
            conn.disconnect()
        }
    }
}

/**
 * Cloudflare OAuth 2.0 Authorization Code + PKCE S256 client aligned 1:1 with iOS `CloudflareOAuth`.
 * Uses `java.util.Base64` and `java.net.URI` so every path is JVM unit-testable.
 */
class CloudflareOAuth(
    val clientId: String,
    val scopes: List<String> = CLIENT_SCOPES,
    private val httpClient: CloudflareHttpClient = DefaultCloudflareHttpClient,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    fun buildAuthorizeUrl(redirectUrl: String, challenge: String, state: String): String {
        val params = listOf(
            "client_id" to clientId,
            "response_type" to "code",
            "redirect_uri" to redirectUrl,
            "scope" to scopes.joinToString(" "),
            "state" to state,
            "code_challenge" to challenge,
            "code_challenge_method" to "S256",
        )
        return "$AUTHORIZE_ENDPOINT?${encodeForm(params)}"
    }

    suspend fun exchangeCode(
        code: String,
        redirectUrl: String,
        verifier: String,
    ): CloudflareTokens = requestTokens(
        listOf(
            "grant_type" to "authorization_code",
            "code" to code,
            "redirect_uri" to redirectUrl,
            "code_verifier" to verifier,
            "client_id" to clientId,
        ),
        fallbackRefreshToken = null,
    )

    suspend fun refresh(tokens: CloudflareTokens): CloudflareTokens = requestTokens(
        listOf(
            "grant_type" to "refresh_token",
            "refresh_token" to tokens.refreshToken,
            "client_id" to clientId,
        ),
        fallbackRefreshToken = tokens.refreshToken,
    )

    suspend fun revoke(tokens: CloudflareTokens) {
        val body = encodeForm(
            listOf(
                "token" to tokens.refreshToken,
                "token_type_hint" to "refresh_token",
                "client_id" to clientId,
            ),
        ).toByteArray(Charsets.UTF_8)
        runCatching {
            httpClient.request(
                method = "POST",
                url = REVOKE_ENDPOINT,
                headers = mapOf("Content-Type" to "application/x-www-form-urlencoded"),
                body = body,
            )
        }
    }

    private suspend fun requestTokens(
        form: List<Pair<String, String>>,
        fallbackRefreshToken: String?,
    ): CloudflareTokens {
        val response = httpClient.request(
            method = "POST",
            url = TOKEN_ENDPOINT,
            headers = mapOf("Content-Type" to "application/x-www-form-urlencoded"),
            body = encodeForm(form).toByteArray(Charsets.UTF_8),
        )
        val rawText = String(response.body, Charsets.UTF_8)
        val json = runCatching { JSONObject(rawText) }.getOrNull()
        val accessToken = json?.optString("access_token", "")?.takeIf { it.isNotBlank() }
        if (response.statusCode != 200 || accessToken == null) {
            val errDesc = json?.optString("error_description", "")?.takeIf { it.isNotBlank() }
            val err = json?.optString("error", "")?.takeIf { it.isNotBlank() }
            throw CloudflareException.Denied(errDesc ?: err ?: rawText.take(500))
        }
        val refreshToken = json.optString("refresh_token", "").takeIf { it.isNotBlank() }
            ?: fallbackRefreshToken
            ?: throw CloudflareException.NoRefreshToken
        val expiresIn = json.optInt("expires_in", 0).coerceAtLeast(0)
        return CloudflareTokens(
            accessToken = accessToken,
            refreshToken = refreshToken,
            expiryEpochMs = clockMs() + expiresIn.toSecondsMillis(),
        )
    }

    companion object {
        const val CALLBACK_SCHEME = "veil"
        const val CALLBACK_HOST = "cloudflare"
        const val CALLBACK_PATH = "/callback"

        const val AUTHORIZE_ENDPOINT = "https://dash.cloudflare.com/oauth2/auth"
        const val TOKEN_ENDPOINT = "https://dash.cloudflare.com/oauth2/token"
        const val REVOKE_ENDPOINT = "https://dash.cloudflare.com/oauth2/revoke"

        /** Minimal scopes matching iOS `CloudflareRemoteService.oauthClientScopes`. */
        val CLIENT_SCOPES: List<String> = listOf(
            "account-settings.read",
            "d1.read",
            "d1.write",
            "offline_access",
        )

        const val FREE_TIER_SUMMARY: String =
            "Cloudflare 提供了充足的免费额度：D1 数据库每天享 500 万次读 / 10 万次写免费额度；TURN 中转服务每月前 1000 GB 流量免费，超额按 \$0.05/GB 计费。您无需绑卡即可使用。"

        private val secureRandom = SecureRandom()

        /** RFC 7636 §4.2 S256 PKCE challenge. */
        fun challenge(verifier: String): String {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(verifier.toByteArray(Charsets.UTF_8))
            return base64Url(digest)
        }

        /** 32 random bytes as unpadded base64url (43 URL-safe characters). */
        fun randomString(): String {
            val bytes = ByteArray(32)
            secureRandom.nextBytes(bytes)
            return base64Url(bytes)
        }

        fun isExpectedCallbackUri(rawUri: String): Boolean {
            val uri = runCatching { URI(rawUri) }.getOrNull() ?: return false
            val schemeOk = uri.scheme?.equals(CALLBACK_SCHEME, ignoreCase = true) == true
            val hostOk = uri.host?.equals(CALLBACK_HOST, ignoreCase = true) == true
            val path = uri.rawPath.orEmpty()
            val pathOk = path == CALLBACK_PATH || path.startsWith("$CALLBACK_PATH/")
            return schemeOk && hostOk && pathOk
        }

        /**
         * Validates `veil://cloudflare/callback?...`, checks `state` BEFORE `error` (exact iOS order),
         * and returns the authorization `code`.
         */
        fun parseAndValidateCallback(callbackUri: String, expectedState: String): String {
            if (!isExpectedCallbackUri(callbackUri)) {
                throw CloudflareException.Denied(
                    "收到非预期的 OAuth 回调地址（期望 $CALLBACK_SCHEME://$CALLBACK_HOST$CALLBACK_PATH）。",
                )
            }
            val query = parseQuery(URI(callbackUri).rawQuery)
            // Check state BEFORE error so forged error redirects are rejected as CSRF.
            if (query["state"] != expectedState) {
                throw CloudflareException.Denied("Cloudflare 的回应不属于这次登录")
            }
            query["error"]?.takeIf { it.isNotEmpty() }?.let { err ->
                val desc = query["error_description"]?.takeIf { it.isNotEmpty() }
                throw CloudflareException.Denied(desc ?: err)
            }
            return query["code"]?.takeIf { it.isNotEmpty() }
                ?: throw CloudflareException.Denied("Cloudflare 没有给授权码")
        }

        internal fun encodeForm(fields: List<Pair<String, String>>): String =
            fields.joinToString("&") { (k, v) ->
                "${URLEncoder.encode(k, "UTF-8").replace("+", "%20")}=${URLEncoder.encode(v, "UTF-8").replace("+", "%20")}"
            }

        private fun parseQuery(rawQuery: String?): Map<String, String> {
            if (rawQuery.isNullOrEmpty()) return emptyMap()
            val out = LinkedHashMap<String, String>()
            rawQuery.split('&').forEach { pair ->
                if (pair.isEmpty()) return@forEach
                val idx = pair.indexOf('=')
                val key = if (idx >= 0) pair.substring(0, idx) else pair
                val value = if (idx >= 0) pair.substring(idx + 1) else ""
                val decodedKey = URLDecoder.decode(key, "UTF-8")
                if (!out.containsKey(decodedKey)) {
                    out[decodedKey] = URLDecoder.decode(value, "UTF-8")
                }
            }
            return out
        }

        private fun base64Url(data: ByteArray): String =
            Base64.getUrlEncoder().withoutPadding().encodeToString(data)
    }
}
