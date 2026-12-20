package com.veil.protocol

import java.io.ByteArrayOutputStream

/**
 * 24-byte big-endian network quality report sent on [RelayChannel.REPORT] (`Protocol/v1.md` §5.3):
 * `[bytes: u64][milliseconds: u32][queueDelay: u32][capacity: u64 (0 when null)]`.
 */
data class ReceiverReport(
    val bytes: ULong,
    val milliseconds: UInt,
    val queueDelay: UInt,
    val capacity: ULong?,
) {
    fun encode(): ByteArray {
        val out = ByteArrayOutputStream(SIZE)
        out.writeU64(bytes)
        out.writeU32(milliseconds)
        out.writeU32(queueDelay)
        out.writeU64(capacity ?: 0UL)
        return out.toByteArray()
    }

    companion object {
        const val SIZE: Int = 24

        fun decode(payload: ByteArray): ReceiverReport {
            val reader = WireReader(payload, RelayChannel.REPORT)
            val bytes = reader.readU64()
            val milliseconds = reader.readU32()
            val queueDelay = reader.readU32()
            val rawCapacity = reader.readU64()
            reader.finish()
            return ReceiverReport(
                bytes = bytes,
                milliseconds = milliseconds,
                queueDelay = queueDelay,
                capacity = if (rawCapacity == 0UL) null else rawCapacity,
            )
        }
    }
}
