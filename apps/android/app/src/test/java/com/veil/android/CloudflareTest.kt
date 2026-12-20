package com.veil.android

import com.veil.android.network.AesGcmBlobCodec
import com.veil.android.network.CloudflareApi
import com.veil.android.network.CloudflareException
import com.veil.android.network.CloudflareHttpClient
import com.veil.android.network.CloudflareHttpResponse
import com.veil.android.network.CloudflareOAuth
import com.veil.android.network.CloudflareTokens
import com.veil.android.network.IceServerEntry
import com.veil.android.network.SignalBody
import com.veil.android.network.SignalIce
import com.veil.android.network.SignalMapping
import com.veil.android.network.StunServers
import com.veil.android.network.TailscaleAddressDetector
import com.veil.android.session.ActiveRouteSource
import com.veil.android.session.ForcedRouteMode
import kotlinx.coroutines.test.runTest
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.net.URI
import javax.crypto.KeyGenerator

class CloudflareTest {

    @Test
    fun `pkce s256 challenge matches RFC 7636 test vector and randomString is url-safe`() {
        // RFC 7636 Appendix B test vector
        val verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        val expectedChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        assertEquals(expectedChallenge, CloudflareOAuth.challenge(verifier))

        val r1 = CloudflareOAuth.randomString()
        val r2 = CloudflareOAuth.randomString()
        assertEquals(43, r1.length)
        assertNotEquals(r1, r2)
        assertFalse(r1.contains('=') || r1.contains('+') || r1.contains('/'))
    }

    @Test
    fun `authorize url includes required PKCE S256 parameters and scopes`() {
        val oauth = CloudflareOAuth(clientId = "test-client-id")
        val url = oauth.buildAuthorizeUrl(
            redirectUrl = "https://veil-remote.github.io/auth/cloudflare/callback",
            challenge = "abc123",
            state = "state-xyz",
        )
        val uri = URI(url)
        assertEquals("dash.cloudflare.com", uri.host)
        assertEquals("/oauth2/auth", uri.path)
        assertTrue(uri.rawQuery.contains("client_id=test-client-id"))
        assertTrue(uri.rawQuery.contains("code_challenge=abc123"))
        assertTrue(uri.rawQuery.contains("code_challenge_method=S256"))
        assertTrue(uri.rawQuery.contains("state=state-xyz"))
        assertTrue(uri.rawQuery.contains("response_type=code"))
        assertTrue(uri.rawQuery.contains("offline_access"))
    }

    @Test
    fun `deep link validation enforces scheme host path and checks state before error`() {
        assertTrue(CloudflareOAuth.isExpectedCallbackUri("veil://cloudflare/callback?code=abc&state=123"))
        assertTrue(CloudflareOAuth.isExpectedCallbackUri("veil://cloudflare/callback/?code=abc&state=123"))
        assertFalse(CloudflareOAuth.isExpectedCallbackUri("veil://oauth/callback?code=abc&state=123"))
        assertFalse(CloudflareOAuth.isExpectedCallbackUri("https://veil-remote.github.io/auth/cloudflare/callback"))
        assertFalse(CloudflareOAuth.isExpectedCallbackUri("veil://cloudflare/other?code=abc&state=123"))

        val code = CloudflareOAuth.parseAndValidateCallback(
            "veil://cloudflare/callback?code=auth_code_99&state=expected_state",
            expectedState = "expected_state",
        )
        assertEquals("auth_code_99", code)

        // Forged error with wrong state must fail with state mismatch (NOT attacker error_description)
        val stateErr = assertThrows(CloudflareException.Denied::class.java) {
            CloudflareOAuth.parseAndValidateCallback(
                "veil://cloudflare/callback?error=access_denied&error_description=forged&state=wrong",
                expectedState = "expected_state",
            )
        }
        assertTrue(stateErr.message.orEmpty().contains("不属于这次登录"))

        // Matching state with real OAuth error propagates description
        val realErr = assertThrows(CloudflareException.Denied::class.java) {
            CloudflareOAuth.parseAndValidateCallback(
                "veil://cloudflare/callback?error=access_denied&error_description=user_cancelled&state=expected_state",
                expectedState = "expected_state",
            )
        }
        assertEquals("user_cancelled", realErr.message)
    }

    @Test
    fun `oauth token exchange and refresh support rotating refresh tokens`() = runTest {
        var capturedBody = ""
        val fakeClient = object : CloudflareHttpClient {
            override suspend fun request(
                method: String,
                url: String,
                headers: Map<String, String>,
                body: ByteArray?,
            ): CloudflareHttpResponse {
                capturedBody = body?.toString(Charsets.UTF_8).orEmpty()
                return CloudflareHttpResponse(
                    statusCode = 200,
                    body = """{"access_token":"at_1","refresh_token":"rt_2","expires_in":3600}""".toByteArray(),
                )
            }
        }
        val oauth = CloudflareOAuth(clientId = "cid", httpClient = fakeClient, clockMs = { 10_000L })
        val tokens = oauth.exchangeCode("code1", "https://veil-remote.github.io/auth/cloudflare/callback", "ver1")
        assertEquals("at_1", tokens.accessToken)
        assertEquals("rt_2", tokens.refreshToken)
        assertEquals(3_610_000L, tokens.expiryEpochMs)
        assertTrue(capturedBody.contains("grant_type=authorization_code"))
        assertTrue(capturedBody.contains("code_verifier=ver1"))

        val refreshed = oauth.refresh(CloudflareTokens("old_at", "rt_keep", 0L))
        assertEquals("rt_2", refreshed.refreshToken)
        assertTrue(capturedBody.contains("grant_type=refresh_token"))
    }

    @Test
    fun `signal body JSON round trip and strict validation match iOS wire format`() {
        val ice = SignalIce(
            attempt = SignalBody.newAttempt(),
            ufrag = "ufrag123",
            pwd = "pwd456",
            candidates = listOf("candidate:1 1 udp 2130706431 198.51.100.1 54321 typ srflx"),
            nat = SignalMapping.INDEPENDENT,
        )
        assertEquals(32, ice.attempt.length)
        val encodedOffer = SignalBody.Offer(ice).encodeJson()
        val decodedOffer = SignalBody.decodeJsonOrNull(encodedOffer)
        assertEquals(SignalBody.Offer(ice), decodedOffer)

        val encodedAnswer = SignalBody.Answer(ice.copy(nat = SignalMapping.DEPENDENT)).encodeJson()
        assertEquals(SignalBody.Answer(ice.copy(nat = SignalMapping.DEPENDENT)), SignalBody.decodeJsonOrNull(encodedAnswer))

        // Unknown extra keys are ignored
        val withExtra = encodedOffer.dropLast(1) + ""","extraField":123}"""
        assertEquals(SignalBody.Offer(ice), SignalBody.decodeJsonOrNull(withExtra))

        // Malformed / bad type / non-string candidate / bad nat return null
        assertNull(SignalBody.decodeJsonOrNull("not-json"))
        assertNull(SignalBody.decodeJsonOrNull(encodedOffer.replace("\"offer\"", "\"bye\"")))
        assertNull(SignalBody.decodeJsonOrNull(encodedOffer.replace("\"independent\"", "\"symmetric\"")))
        assertNull(SignalBody.decodeJsonOrNull("""{"type":"offer","attempt":"a","ufrag":"u","pwd":"p","candidates":[123],"nat":"unknown"}"""))
    }

    @Test
    fun `ice server list decoding handles optional credentials and default stun servers`() {
        val encoded = IceServerEntry.encodeList(
            listOf(
                StunServers.ENTRY,
                IceServerEntry(
                    urls = listOf("turn:turn.cloudflare.com:443?transport=tcp"),
                    username = "u1",
                    credential = "c1",
                ),
            ),
        )
        val decoded = IceServerEntry.decodeList(encoded)
        assertEquals(2, decoded.size)
        assertNull(decoded[0].username)
        assertNull(decoded[0].credential)
        assertEquals("u1", decoded[1].username)
        assertEquals("c1", decoded[1].credential)
        assertFalse(decoded[0].toJson().has("username"))
    }

    @Test
    fun `D1 host rows and GraphQL usage analytics parse accurately`() {
        val d1Bytes = """
            {"success":true,"result":[{"results":[
              {"key":"aabbcc","name":"Studio Mac","addresses":"[\"192.168.1.10:5988\",\"100.64.0.2:5988\",\"10.0.0.5:5988\",\"ignored\"]"}
            ]}]}
        """.trimIndent().toByteArray()
        val rows = CloudflareApi.parseQueryRows(d1Bytes)
        val hosts = CloudflareApi.parseHostRows(rows)
        assertEquals(1, hosts.size)
        assertEquals("Studio Mac", hosts[0].name)
        assertEquals(listOf("192.168.1.10:5988", "100.64.0.2:5988", "10.0.0.5:5988"), hosts[0].addresses)

        val usageBytes = """
            {"data":{"viewer":{"accounts":[{
              "today":[{"sum":{"rowsRead":120,"rowsWritten":34}}],
              "month":[{"sum":{"rowsRead":5600,"rowsWritten":789}}],
              "turn":[{"sum":{"egressBytes":2147483648}}]
            }]}}}
        """.trimIndent().toByteArray()
        val usage = CloudflareApi.parseUsageReply(usageBytes)
        assertEquals(120L, usage.rowsReadToday)
        assertEquals(34L, usage.rowsWrittenToday)
        assertEquals(5600L, usage.rowsReadThisMonth)
        assertEquals(789L, usage.rowsWrittenThisMonth)
        assertEquals(2_147_483_648L, usage.turnEgressThisMonth)
    }

    @Test
    fun `AES-256-GCM credential codec round trips and detects tampering`() {
        val kg = KeyGenerator.getInstance("AES").apply { init(256) }
        val key = kg.generateKey()
        val plaintext = """{"accessToken":"secret_tok","refreshToken":"secret_ref"}""".toByteArray()
        val enc = AesGcmBlobCodec.encrypt(plaintext, key)
        assertNotNull(enc)
        assertArrayEquals(plaintext, AesGcmBlobCodec.decrypt(enc, key))

        // Flip a byte in ciphertext -> must fail GCM tag verification
        enc[enc.lastIndex] = (enc[enc.lastIndex].toInt() xor 0xFF).toByte()
        assertThrows(Exception::class.java) {
            AesGcmBlobCodec.decrypt(enc, key)
        }
    }

    @Test
    fun `route classification distinguishes LAN Tailscale and Cloudflare relay modes`() {
        assertTrue(TailscaleAddressDetector.isLanHostString("192.168.1.20:5988"))
        assertTrue(TailscaleAddressDetector.isLanHostString("10.0.0.5"))
        assertTrue(TailscaleAddressDetector.isLanHostString("Studio-Mac.local:5988"))
        assertFalse(TailscaleAddressDetector.isLanHostString("100.88.1.2:5988"))

        assertTrue(TailscaleAddressDetector.isTailscaleHostString("100.88.1.2:5988"))
        assertTrue(TailscaleAddressDetector.isTailscaleHostString("studio.ts.net:5988"))
        assertFalse(TailscaleAddressDetector.isTailscaleHostString("192.168.1.20:5988"))

        assertEquals("Cloudflare 中继", ActiveRouteSource.CLOUDFLARE_RELAY.displayName)
        assertEquals("Cloudflare P2P", ActiveRouteSource.CLOUDFLARE_P2P.displayName)
        assertEquals(3, ForcedRouteMode.entries.size)
    }

    @Test
    fun `missing client id gracefully disables OAuth URL generation without crashing`() {
        val unconfigured = CloudflareOAuth(clientId = "")
        val url = unconfigured.buildAuthorizeUrl(
            redirectUrl = "https://veil-remote.github.io/auth/cloudflare/callback",
            challenge = "c",
            state = "s",
        )
        assertTrue(url.contains("client_id=&"))
        assertTrue(CloudflareOAuth.CLIENT_SCOPES.contains("d1.write"))
    }
}
