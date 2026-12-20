package com.veil.protocol

import java.security.MessageDigest

/**
 * 20-round SHA-256 passkey commitment scheme matching `Passkey.swift` and `Protocol/v1.md` §6.
 */
object Passkey {
    const val ROUNDS: Int = 20
    const val NONCE_LENGTH: Int = 16
    const val COMMITMENT_LENGTH: Int = 32

    enum class Role(val rawValue: UByte) {
        PHONE(1u),
        HOST(2u);

        companion object {
            fun fromRawValue(raw: UByte): Role? = entries.firstOrNull { it.rawValue == raw }
        }
    }

    /** Extracts bit [round] (LSB first) from a 6-digit ASCII code, or `null` on invalid input. */
    fun bit(round: Int, code: String): UByte? {
        if (round !in 0 until ROUNDS) return null
        val bytes = code.toByteArray(Charsets.UTF_8)
        if (bytes.size != 6 || !bytes.all { it in 0x30..0x39 }) return null
        val value = code.toUIntOrNull() ?: return null
        return ((value shr round) and 1u).toUByte()
    }

    /** Computes `SHA-256(framed("pinnace-passkey-v1", [role, ownKey, peerKey, round || bit, nonce]))`. */
    fun commitment(
        role: Role,
        ownKey: String,
        peerKey: String,
        round: Int,
        nonce: ByteArray,
        bit: UByte,
    ): ByteArray {
        val input = Pairing.framed(
            "pinnace-passkey-v1",
            listOf(
                byteArrayOf(role.rawValue.toByte()),
                ownKey.toByteArray(Charsets.UTF_8),
                peerKey.toByteArray(Charsets.UTF_8),
                byteArrayOf(round.toByte(), bit.toByte()),
                nonce,
            ),
        )
        return MessageDigest.getInstance("SHA-256").digest(input)
    }

    /**
     * Constant-time verification that [nonce] opens the peer's [commitment] to [bit].
     * Commitments or nonces of unexpected length always return `false`.
     */
    fun opens(
        commitment: ByteArray,
        by: Role,
        ownKey: String,
        peerKey: String,
        round: Int,
        nonce: ByteArray,
        bit: UByte,
    ): Boolean {
        if (commitment.size != COMMITMENT_LENGTH || nonce.size != NONCE_LENGTH) return false
        val expected = commitment(
            role = by,
            ownKey = peerKey,
            peerKey = ownKey,
            round = round,
            nonce = nonce,
            bit = bit,
        )
        var diff = 0
        for (i in 0 until COMMITMENT_LENGTH) {
            diff = diff or ((expected[i].toInt() and 0xFF) xor (commitment[i].toInt() and 0xFF))
        }
        return diff == 0
    }
}
