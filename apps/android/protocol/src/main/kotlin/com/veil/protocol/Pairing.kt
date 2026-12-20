package com.veil.protocol

import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Pairing helpers matching `Pairing.swift` and `Protocol/v1.md` §6.
 */
object Pairing {
    const val MAX_DEVICE_NAME_BYTES: Int = 48
    private val secureRandom = SecureRandom()

    fun random(count: Int = 32): ByteArray {
        val bytes = ByteArray(count)
        secureRandom.nextBytes(bytes)
        return bytes
    }

    /** `tag` as UTF-8 followed by each part prefixed with its 4-byte big-endian length. */
    fun framed(tag: String, parts: List<ByteArray>): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(tag.toByteArray(Charsets.UTF_8))
        for (part in parts) {
            out.writeU32(part.size.toUInt())
            out.write(part)
        }
        return out.toByteArray()
    }

    /** Six-digit zero-padded pairing code for `index` using HMAC-SHA256 with `"pinnace-code-v1"`. */
    fun code(secret: ByteArray, index: ULong): String {
        val counterOut = ByteArrayOutputStream(8)
        counterOut.writeU64(index)
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(secret, "HmacSHA256"))
        val digest = mac.doFinal(framed("pinnace-code-v1", listOf(counterOut.toByteArray())))
        var value = 0UL
        for (i in 0 until 8) {
            value = (value shl 8) or (digest[i].toULong() and 0xFFUL)
        }
        val codeNumber = value % 1_000_000UL
        return codeNumber.toString().padStart(6, '0')
    }

    /**
     * Strips all Unicode control characters (`Cc`) and truncates to at most [MAX_DEVICE_NAME_BYTES]
     * UTF-8 bytes without splitting surrogate pairs or extended grapheme clusters (e.g. ZWJ emoji).
     */
    fun deviceName(name: String): String {
        val filtered = StringBuilder(name.length)
        var i = 0
        while (i < name.length) {
            val cp = name.codePointAt(i)
            if (Character.getType(cp) != Character.CONTROL.toInt()) {
                filtered.appendCodePoint(cp)
            }
            i += Character.charCount(cp)
        }

        val clean = filtered.toString()
        val clusters = splitGraphemeClusters(clean)
        val out = StringBuilder(clean.length)
        var byteCount = 0
        for (cluster in clusters) {
            val clusterBytes = cluster.toByteArray(Charsets.UTF_8).size
            if (byteCount + clusterBytes > MAX_DEVICE_NAME_BYTES) break
            out.append(cluster)
            byteCount += clusterBytes
        }
        return out.toString()
    }

    /** Formats `"042917"` as `"042 917"` for display. */
    fun formatted(code: String): String =
        if (code.length == 6) "${code.substring(0, 3)} ${code.substring(3, 6)}" else code

    private fun splitGraphemeClusters(text: String): List<String> {
        if (text.isEmpty()) return emptyList()
        val codePoints = ArrayList<Int>(text.length)
        var idx = 0
        while (idx < text.length) {
            val cp = text.codePointAt(idx)
            codePoints.add(cp)
            idx += Character.charCount(cp)
        }
        val result = ArrayList<String>()
        val current = StringBuilder()
        var riCount = 0
        for (k in codePoints.indices) {
            val cp = codePoints[k]
            if (k == 0) {
                current.appendCodePoint(cp)
                riCount = if (isRegionalIndicator(cp)) 1 else 0
                continue
            }
            val prev = codePoints[k - 1]
            val joinWithPrev = when {
                prev == 0x200D -> true // ZWJ sequence continues
                cp == 0x200D -> true // ZWJ extends cluster
                isCombiningOrVariationOrModifier(cp) -> true
                isRegionalIndicator(prev) && isRegionalIndicator(cp) && (riCount % 2 == 1) -> true
                else -> false
            }
            if (joinWithPrev) {
                current.appendCodePoint(cp)
                riCount = if (isRegionalIndicator(cp)) riCount + 1 else 0
            } else {
                result.add(current.toString())
                current.setLength(0)
                current.appendCodePoint(cp)
                riCount = if (isRegionalIndicator(cp)) 1 else 0
            }
        }
        if (current.isNotEmpty()) result.add(current.toString())
        return result
    }

    private fun isCombiningOrVariationOrModifier(cp: Int): Boolean {
        val type = Character.getType(cp)
        if (type == Character.NON_SPACING_MARK.toInt() ||
            type == Character.COMBINING_SPACING_MARK.toInt() ||
            type == Character.ENCLOSING_MARK.toInt()
        ) {
            return true
        }
        return cp in 0xFE00..0xFE0F || // Variation Selectors
            cp in 0xE0100..0xE01EF || // Variation Selectors Supplement
            cp in 0x1F3FB..0x1F3FF // Emoji Skin Tone Modifiers
    }

    private fun isRegionalIndicator(cp: Int): Boolean = cp in 0x1F1E6..0x1F1FF
}

/** Device identity key derivation (`Protocol/v1.md` §1). */
object DeviceIdentityKey {
    const val UNCOMPRESSED_P256_POINT_SIZE: Int = 65

    /**
     * Computes the 64-char lowercase hex SHA-256 device key from a 65-byte uncompressed P-256 point
     * (`04 || X || Y`). Returns `null` for any other byte shape.
     */
    fun fromUncompressedP256Point(point: ByteArray): String? {
        if (point.size != UNCOMPRESSED_P256_POINT_SIZE || point[0] != 0x04.toByte()) return null
        val digest = MessageDigest.getInstance("SHA-256").digest(point)
        return digest.toHexLower()
    }
}
