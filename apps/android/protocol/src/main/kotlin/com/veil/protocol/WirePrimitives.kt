package com.veil.protocol

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/**
 * Raised when a binary payload on a channel does not conform to `Protocol/v1.md`.
 */
class WireException(
    val channel: RelayChannel,
    message: String = "malformed ${channel.wireName}",
    cause: Throwable? = null,
) : Exception(message, cause)

internal fun ByteArrayOutputStream.writeU8(value: Int) {
    write(value and 0xFF)
}

internal fun ByteArrayOutputStream.writeU16(value: Int) {
    write((value ushr 8) and 0xFF)
    write(value and 0xFF)
}

internal fun ByteArrayOutputStream.writeU32(value: UInt) {
    val raw = value.toInt()
    write((raw ushr 24) and 0xFF)
    write((raw ushr 16) and 0xFF)
    write((raw ushr 8) and 0xFF)
    write(raw and 0xFF)
}

internal fun ByteArrayOutputStream.writeU64(value: ULong) {
    val raw = value.toLong()
    write(((raw ushr 56) and 0xFFL).toInt())
    write(((raw ushr 48) and 0xFFL).toInt())
    write(((raw ushr 40) and 0xFFL).toInt())
    write(((raw ushr 32) and 0xFFL).toInt())
    write(((raw ushr 24) and 0xFFL).toInt())
    write(((raw ushr 16) and 0xFFL).toInt())
    write(((raw ushr 8) and 0xFFL).toInt())
    write((raw and 0xFFL).toInt())
}

internal fun ByteArrayOutputStream.writeF32(value: Float) {
    writeU32(value.toRawBits().toUInt())
}

/**
 * Strictly validates UTF-8 without stripping a leading BOM (`\uFEFF`) so text has one wire form.
 */
internal fun decodeStrictUtf8(bytes: ByteArray, offset: Int = 0, length: Int = bytes.size - offset): String? {
    if (offset < 0 || length < 0 || offset > bytes.size - length) return null
    val decoder = Charsets.UTF_8.newDecoder()
        .onMalformedInput(CodingErrorAction.REPORT)
        .onUnmappableCharacter(CodingErrorAction.REPORT)
    return try {
        decoder.decode(ByteBuffer.wrap(bytes, offset, length)).toString()
    } catch (_: CharacterCodingException) {
        null
    }
}

/**
 * Big-endian binary reader for channel payloads (`InputEvent`, `Blob`, `VideoPacket`, `AudioPacket`, `ReceiverReport`).
 */
internal class WireReader(
    private val bytes: ByteArray,
    private val channel: RelayChannel,
) {
    private var offset = 0

    val remaining: Int get() = bytes.size - offset
    val isAtEnd: Boolean get() = offset == bytes.size

    fun readU8(): UByte {
        requireRemaining(1)
        return bytes[offset++].toUByte()
    }

    fun readU16(): UShort {
        requireRemaining(2)
        val value = ((bytes[offset].toInt() and 0xFF) shl 8) or
            (bytes[offset + 1].toInt() and 0xFF)
        offset += 2
        return value.toUShort()
    }

    fun readU32(): UInt {
        requireRemaining(4)
        val value = ((bytes[offset].toInt() and 0xFF) shl 24) or
            ((bytes[offset + 1].toInt() and 0xFF) shl 16) or
            ((bytes[offset + 2].toInt() and 0xFF) shl 8) or
            (bytes[offset + 3].toInt() and 0xFF)
        offset += 4
        return value.toUInt()
    }

    fun readU64(): ULong {
        requireRemaining(8)
        var value = 0UL
        for (i in 0 until 8) {
            value = (value shl 8) or (bytes[offset + i].toULong() and 0xFFUL)
        }
        offset += 8
        return value
    }

    fun readF32(): Float = Float.fromBits(readU32().toInt())

    fun readF32AsDouble(): Double = readF32().toDouble()

    fun readUtf8(count: Int): String {
        if (count < 0) throw WireException(channel)
        requireRemaining(count)
        val text = decodeStrictUtf8(bytes, offset, count) ?: throw WireException(channel)
        offset += count
        return text
    }

    fun skip(count: Int) {
        if (count < 0) throw WireException(channel)
        requireRemaining(count)
        offset += count
    }

    fun skipULong(count: ULong) {
        if (count > remaining.toULong()) throw WireException(channel)
        offset += count.toInt()
    }

    fun readRest(): ByteArray {
        val rest = bytes.copyOfRange(offset, bytes.size)
        offset = bytes.size
        return rest
    }

    fun finish() {
        if (!isAtEnd) throw WireException(channel)
    }

    private fun requireRemaining(count: Int) {
        if (remaining < count) throw WireException(channel)
    }
}

internal fun ByteArray.readU32Be(offset: Int): UInt =
    (((this[offset].toInt() and 0xFF) shl 24) or
        ((this[offset + 1].toInt() and 0xFF) shl 16) or
        ((this[offset + 2].toInt() and 0xFF) shl 8) or
        (this[offset + 3].toInt() and 0xFF)).toUInt()

internal fun ByteArray.toHexLower(): String {
    val chars = CharArray(size * 2)
    for (i in indices) {
        val v = this[i].toInt() and 0xFF
        chars[i * 2] = HEX_DIGITS[v ushr 4]
        chars[i * 2 + 1] = HEX_DIGITS[v and 0x0F]
    }
    return String(chars)
}

private val HEX_DIGITS = "0123456789abcdef".toCharArray()
