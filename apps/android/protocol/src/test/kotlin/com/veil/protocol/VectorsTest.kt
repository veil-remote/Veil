package com.veil.protocol

import org.json.JSONObject
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

internal fun hexToBytes(hex: String): ByteArray {
    require(hex.length % 2 == 0) { "odd hex length: ${hex.length}" }
    return ByteArray(hex.length / 2) { i ->
        hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
    }
}

internal fun bytesToHex(bytes: ByteArray): String = bytes.toHexLower()

class VectorsTest {
    private fun loadVectors(): JSONObject {
        val stream = checkNotNull(javaClass.classLoader.getResourceAsStream("vectors/v1.json")) {
            "missing test resource vectors/v1.json"
        }
        return JSONObject(stream.bufferedReader(Charsets.UTF_8).readText())
    }

    @Test
    fun `all v1 golden vectors decode and re-encode byte-for-byte`() {
        val stored = loadVectors()
        assertEquals(1, stored.getInt("version"))
        assertEquals(stored.getString("preamble"), bytesToHex(Relay.PREAMBLE))

        // Frames (10)
        val frames = stored.getJSONArray("frames")
        assertEquals(10, frames.length())
        for (i in 0 until frames.length()) {
            val entry = frames.getJSONObject(i)
            val channelName = entry.getString("channel")
            val raw = hexToBytes(entry.getString("frame"))
            val peer = if (channelName == "input" || channelName == "report") RelayPeer.CLIENT else RelayPeer.HOST
            val parser = RelayFrameParser(peer)
            parser.append(Relay.PREAMBLE + raw)
            val decoded = parser.next()
            assertNotNull(decoded, "frame[$i] ($channelName) failed to parse")
            assertEquals(channelName, decoded!!.channel.wireName)
            assertArrayEquals(
                raw,
                RelayFrame(decoded.channel, decoded.payload).encode(),
                "frame[$i] ($channelName) round-trip mismatch",
            )
        }

        // Control messages (87)
        val messages = stored.getJSONArray("messages")
        assertEquals(87, messages.length())
        for (i in 0 until messages.length()) {
            val entry = messages.getJSONObject(i)
            val direction = entry.getString("direction")
            val cbor = hexToBytes(entry.getString("cbor"))
            val reencoded = when (direction) {
                "request" -> ControlRequest.decode(cbor).encode()
                "response" -> ControlResponse.decode(cbor).encode()
                else -> error("unknown direction: $direction")
            }
            assertArrayEquals(
                cbor,
                reencoded,
                "message[$i] ($direction) mismatch:\nexpected=${entry.getString("cbor")}\nactual  =${bytesToHex(reencoded)}",
            )
        }

        // Deflated frames (1) — check inflation, control decode, and Kotlin re-deflation round-trip
        val deflated = stored.getJSONArray("deflated")
        assertTrue(deflated.length() >= 1)
        for (i in 0 until deflated.length()) {
            val entry = deflated.getJSONObject(i)
            val raw = hexToBytes(entry.getString("frame"))
            val expectedPayload = hexToBytes(entry.getString("payload"))
            assertEquals(RelayChannel.CONTROL.rawValue or Relay.DEFLATE_FLAG, raw[0].toInt() and 0xFF)
            val parser = RelayFrameParser(RelayPeer.HOST)
            parser.append(Relay.PREAMBLE + raw)
            val decoded = parser.next()
            assertNotNull(decoded)
            assertEquals(RelayChannel.CONTROL, decoded!!.channel)
            assertArrayEquals(expectedPayload, decoded.payload)

            val response = ControlResponse.decode(decoded.payload)
            val reencodedFrame = RelayFrame(RelayChannel.CONTROL, response.encode()).encode()
            assertEquals(RelayChannel.CONTROL.rawValue or Relay.DEFLATE_FLAG, reencodedFrame[0].toInt() and 0xFF)
            val reParser = RelayFrameParser(RelayPeer.HOST)
            reParser.append(Relay.PREAMBLE + reencodedFrame)
            assertArrayEquals(expectedPayload, reParser.next()!!.payload)
        }

        // Input events (7)
        val inputs = stored.getJSONArray("inputs")
        assertEquals(7, inputs.length())
        for (i in 0 until inputs.length()) {
            val payload = hexToBytes(inputs.getJSONObject(i).getString("payload"))
            assertArrayEquals(payload, InputEvent.decode(payload).encode(), "input[$i] mismatch")
        }

        // Blobs (6)
        val blobs = stored.getJSONArray("blobs")
        assertEquals(6, blobs.length())
        for (i in 0 until blobs.length()) {
            val payload = hexToBytes(blobs.getJSONObject(i).getString("payload"))
            assertArrayEquals(payload, Blob.decode(payload).encode(), "blob[$i] mismatch")
        }

        // Video packets (2)
        val videoPackets = stored.getJSONArray("videoPackets")
        assertEquals(2, videoPackets.length())
        for (i in 0 until videoPackets.length()) {
            val payload = hexToBytes(videoPackets.getJSONObject(i).getString("payload"))
            assertArrayEquals(payload, VideoPacket.decode(payload).encode(), "videoPacket[$i] mismatch")
        }

        // Identities (1)
        val identities = stored.getJSONArray("identities")
        assertEquals(1, identities.length())
        for (i in 0 until identities.length()) {
            val entry = identities.getJSONObject(i)
            val point = hexToBytes(entry.getString("point"))
            assertEquals(entry.getString("key"), DeviceIdentityKey.fromUncompressedP256Point(point))
        }

        // Pairing codes (3) & commitments (2)
        val pairing = stored.getJSONObject("pairing")
        val secret = hexToBytes(pairing.getString("secret"))
        val codes = pairing.getJSONArray("codes")
        assertEquals(3, codes.length())
        for (i in 0 until codes.length()) {
            val entry = codes.getJSONObject(i)
            assertEquals(
                entry.getString("code"),
                Pairing.code(secret, entry.getLong("index").toULong()),
                "pairing code[$i] mismatch",
            )
        }

        val commitments = pairing.getJSONArray("commitments")
        assertEquals(2, commitments.length())
        for (i in 0 until commitments.length()) {
            val entry = commitments.getJSONObject(i)
            val role = checkNotNull(Passkey.Role.fromRawValue(entry.getInt("role").toUByte()))
            val ownKey = entry.getString("ownKey")
            val peerKey = entry.getString("peerKey")
            val round = entry.getInt("round")
            val bit = entry.getInt("bit").toUByte()
            val nonce = hexToBytes(entry.getString("nonce"))
            val expectedCommitment = entry.getString("commitment")
            val computed = Passkey.commitment(
                role = role,
                ownKey = ownKey,
                peerKey = peerKey,
                round = round,
                nonce = nonce,
                bit = bit,
            )
            assertEquals(expectedCommitment, bytesToHex(computed), "commitment[$i] mismatch")
            assertTrue(
                Passkey.opens(
                    commitment = computed,
                    by = role,
                    ownKey = peerKey,
                    peerKey = ownKey,
                    round = round,
                    nonce = nonce,
                    bit = bit,
                ),
            )
        }
    }
}
