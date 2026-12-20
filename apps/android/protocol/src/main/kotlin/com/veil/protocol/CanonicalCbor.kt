package com.veil.protocol

import java.io.ByteArrayOutputStream

/**
 * Thrown when CBOR bytes violate the strict canonical profile in `Protocol/v1.md` section 5.
 */
class CborException(message: String) : Exception(message)

/**
 * In-memory representation of a canonical RFC 8949 CBOR value used by control messages.
 * No tags, indefinite lengths, text map keys, half-precision floats, or `null` are allowed.
 */
sealed interface CborValue {
    data class Unsigned(val value: ULong) : CborValue

    /** Represents the negative integer `-1 - raw`. */
    data class Negative(val raw: ULong) : CborValue

    class Bytes(val value: ByteArray) : CborValue {
        override fun equals(other: Any?): Boolean =
            this === other || (other is Bytes && value.contentEquals(other.value))

        override fun hashCode(): Int = value.contentHashCode()
        override fun toString(): String = "Bytes(${value.size})"
    }

    data class Text(val value: String) : CborValue
    data class Bool(val value: Boolean) : CborValue
    data class FloatValue(val value: Double) : CborValue
    data class Array(val items: List<CborValue>) : CborValue
    data class Map(val entries: LinkedHashMap<Int, CborValue>) : CborValue
}

/**
 * Strict canonical CBOR encoder matching Swift `CBOR.swift` byte-for-byte.
 */
object CborEncoder {
    private const val QUIET_NAN_F32_BITS: UInt = 0x7FC0_0000u

    fun encode(value: CborValue): ByteArray {
        val out = ByteArrayOutputStream()
        writeValue(value, out)
        return out.toByteArray()
    }

    fun encodeMessage(caseKey: Int, buildFields: CborMapBuilder.() -> Unit = {}): ByteArray {
        val inner = CborMapBuilder().apply(buildFields).build()
        val outer = CborMapBuilder().put(caseKey, inner).build()
        return encode(outer)
    }

    private fun writeValue(value: CborValue, out: ByteArrayOutputStream) {
        when (value) {
            is CborValue.Unsigned -> writeHeader(0, value.value, out)
            is CborValue.Negative -> writeHeader(1, value.raw, out)
            is CborValue.Bytes -> {
                writeHeader(2, value.value.size.toULong(), out)
                out.write(value.value)
            }
            is CborValue.Text -> {
                val utf8 = value.value.toByteArray(Charsets.UTF_8)
                writeHeader(3, utf8.size.toULong(), out)
                out.write(utf8)
            }
            is CborValue.Bool -> out.write(if (value.value) 0xF5 else 0xF4)
            is CborValue.FloatValue -> writeFloat(value.value, out)
            is CborValue.Array -> {
                writeHeader(4, value.items.size.toULong(), out)
                for (item in value.items) {
                    writeValue(item, out)
                }
            }
            is CborValue.Map -> {
                writeHeader(5, value.entries.size.toULong(), out)
                val sortedKeys = value.entries.keys.sorted()
                for (key in sortedKeys) {
                    if (key < 0) throw CborException("map key must be non-negative: $key")
                    writeHeader(0, key.toULong(), out)
                    writeValue(value.entries.getValue(key), out)
                }
            }
        }
    }

    private fun writeFloat(value: Double, out: ByteArrayOutputStream) {
        if (value.isNaN()) {
            out.write(0xFA)
            out.writeU32(QUIET_NAN_F32_BITS)
            return
        }
        val single = value.toFloat()
        if (single.toDouble().toRawBits() == value.toRawBits()) {
            out.write(0xFA)
            out.writeU32(single.toRawBits().toUInt())
        } else {
            out.write(0xFB)
            out.writeU64(value.toRawBits().toULong())
        }
    }

    private fun writeHeader(major: Int, argument: ULong, out: ByteArrayOutputStream) {
        val bits = major shl 5
        when {
            argument < 24UL -> out.write(bits or argument.toInt())
            argument < 0x100UL -> {
                out.write(bits or 24)
                out.write(argument.toInt())
            }
            argument < 0x1_0000UL -> {
                out.write(bits or 25)
                out.writeU16(argument.toInt())
            }
            argument < 0x1_0000_0000UL -> {
                out.write(bits or 26)
                out.writeU32(argument.toUInt())
            }
            else -> {
                out.write(bits or 27)
                out.writeU64(argument)
            }
        }
    }
}

/**
 * Strict canonical CBOR decoder enforcing:
 * - shortest integer & length encoding
 * - strictly ascending non-negative integer map keys
 * - definite lengths only, no tags, no `null`, no half-precision floats
 * - exact f32-when-exact float encoding and single quiet NaN (`FA 7F C0 00 00`)
 * - maximum nesting depth of 64 (root map is level 1 / `depth = 0`)
 * - bounds validation before allocating arrays/maps/strings/bytes
 * - no trailing bytes
 */
object CborDecoder {
    const val MAX_DEPTH = 64
    private const val QUIET_NAN_F32_BITS: UInt = 0x7FC0_0000u

    fun decode(bytes: ByteArray): CborValue {
        val parser = Parser(bytes)
        val value = parser.readItem(depth = 0)
        if (!parser.isAtEnd) throw CborException("bytes after the value")
        return value
    }

    /**
     * Decodes a top-level single-entry control message map `{caseKey: {fieldKey: value, ...}}`.
     */
    fun <T> decodeMessage(bytes: ByteArray, dispatch: (caseKey: Int, fields: CborMapReader) -> T): T {
        val root = decode(bytes)
        val outer = root as? CborValue.Map ?: throw CborException("control message must be a map")
        if (outer.entries.size != 1) throw CborException("control message must have exactly one entry")
        val (caseKey, bodyValue) = outer.entries.entries.first()
        val inner = bodyValue as? CborValue.Map ?: throw CborException("control message body must be a map")
        val reader = CborMapReader(inner)
        val result = dispatch(caseKey, reader)
        reader.finish()
        return result
    }

    private class Parser(private val bytes: ByteArray) {
        private var offset = 0

        val isAtEnd: Boolean get() = offset == bytes.size
        private val remaining: Int get() = bytes.size - offset

        fun readItem(depth: Int): CborValue {
            if (depth >= MAX_DEPTH) throw CborException("nested too deeply")
            val head = readUint(1).toInt()
            val major = head ushr 5
            val info = head and 0x1F
            return when (major) {
                0 -> CborValue.Unsigned(readArgument(info))
                1 -> CborValue.Negative(readArgument(info))
                2 -> {
                    val len = readLength(info)
                    CborValue.Bytes(takeCopy(len))
                }
                3 -> {
                    val len = readLength(info)
                    val text = decodeStrictUtf8(bytes, offset, len)
                        ?: throw CborException("text isn't UTF-8")
                    offset += len
                    CborValue.Text(text)
                }
                4 -> {
                    val count = readLength(info)
                    // Append incrementally so hostile headers can't pre-allocate huge lists.
                    val items = ArrayList<CborValue>()
                    repeat(count) {
                        items.add(readItem(depth + 1))
                    }
                    CborValue.Array(items)
                }
                5 -> {
                    val count = readLength(info)
                    val entries = LinkedHashMap<Int, CborValue>()
                    var previous = -1
                    repeat(count) {
                        val keyItem = readItem(depth + 1)
                        val rawKey = (keyItem as? CborValue.Unsigned)?.value
                            ?: throw CborException("map keys aren't ascending integers")
                        if (rawKey > Int.MAX_VALUE.toULong()) {
                            throw CborException("map key out of range")
                        }
                        val key = rawKey.toInt()
                        if (key <= previous) {
                            throw CborException("map keys aren't ascending integers")
                        }
                        previous = key
                        entries[key] = readItem(depth + 1)
                    }
                    CborValue.Map(entries)
                }
                7 -> readSimple(info)
                else -> throw CborException("CBOR major type $major isn't used")
            }
        }

        private fun readSimple(info: Int): CborValue = when (info) {
            20 -> CborValue.Bool(false)
            21 -> CborValue.Bool(true)
            26 -> {
                val bits = readUint(4).toUInt()
                val single = Float.fromBits(bits.toInt())
                if (single.isNaN() && bits != QUIET_NAN_F32_BITS) {
                    throw CborException("another NaN than the one")
                }
                CborValue.FloatValue(single.toDouble())
            }
            27 -> {
                val bits = readUint(8).toLong()
                val dbl = Double.fromBits(bits)
                if (dbl.isNaN() || dbl.toFloat().toDouble().toRawBits() == bits) {
                    throw CborException("an f64 that fits an f32")
                }
                CborValue.FloatValue(dbl)
            }
            else -> throw CborException("CBOR simple value $info isn't used")
        }

        private fun readArgument(info: Int): ULong {
            val value: ULong
            val least: ULong
            when {
                info < 24 -> {
                    value = info.toULong()
                    least = 0UL
                }
                info == 24 -> {
                    value = readUint(1)
                    least = 24UL
                }
                info == 25 -> {
                    value = readUint(2)
                    least = 0x100UL
                }
                info == 26 -> {
                    value = readUint(4)
                    least = 0x1_0000UL
                }
                info == 27 -> {
                    value = readUint(8)
                    least = 0x1_0000_0000UL
                }
                else -> throw CborException("CBOR length $info isn't allowed")
            }
            if (value < least) throw CborException("an integer longer than it needs to be")
            return value
        }

        private fun readLength(info: Int): Int {
            val count = readArgument(info)
            if (count > remaining.toULong()) throw CborException("length runs past the end")
            return count.toInt()
        }

        private fun readUint(count: Int): ULong {
            if (remaining < count) throw CborException("truncated")
            var value = 0UL
            for (i in 0 until count) {
                value = (value shl 8) or (bytes[offset + i].toULong() and 0xFFUL)
            }
            offset += count
            return value
        }

        private fun takeCopy(count: Int): ByteArray {
            if (remaining < count) throw CborException("truncated")
            val copy = bytes.copyOfRange(offset, offset + count)
            offset += count
            return copy
        }
    }
}

/**
 * Helper for building canonical CBOR maps with non-negative integer field keys.
 * Absent optional values are omitted (never encoded as `null`).
 */
class CborMapBuilder {
    private val entries = LinkedHashMap<Int, CborValue>()

    fun put(key: Int, value: CborValue): CborMapBuilder = apply {
        if (key < 0) throw CborException("map key must be non-negative: $key")
        if (entries.put(key, value) != null) throw CborException("duplicate map key: $key")
    }

    fun put(key: Int, value: Int): CborMapBuilder = put(key, value.toCborInt())
    fun put(key: Int, value: UInt): CborMapBuilder = put(key, CborValue.Unsigned(value.toULong()))
    fun put(key: Int, value: UByte): CborMapBuilder = put(key, CborValue.Unsigned(value.toULong()))
    fun put(key: Int, value: Long): CborMapBuilder = put(key, value.toCborInt())
    fun put(key: Int, value: ULong): CborMapBuilder = put(key, CborValue.Unsigned(value))
    fun put(key: Int, value: Double): CborMapBuilder = put(key, CborValue.FloatValue(value))
    fun put(key: Int, value: Boolean): CborMapBuilder = put(key, CborValue.Bool(value))
    fun put(key: Int, value: String): CborMapBuilder = put(key, CborValue.Text(value))
    fun put(key: Int, value: ByteArray): CborMapBuilder = put(key, CborValue.Bytes(value))
    fun put(key: Int, value: List<CborValue>): CborMapBuilder = put(key, CborValue.Array(value))

    fun putIfPresent(key: Int, value: Int?): CborMapBuilder = apply { if (value != null) put(key, value) }
    fun putIfPresent(key: Int, value: UInt?): CborMapBuilder = apply { if (value != null) put(key, value) }
    fun putIfPresent(key: Int, value: ULong?): CborMapBuilder = apply { if (value != null) put(key, value) }
    fun putIfPresent(key: Int, value: Double?): CborMapBuilder = apply { if (value != null) put(key, value) }
    fun putIfPresent(key: Int, value: Boolean?): CborMapBuilder = apply { if (value != null) put(key, value) }
    fun putIfPresent(key: Int, value: String?): CborMapBuilder = apply { if (value != null) put(key, value) }
    fun putIfPresent(key: Int, value: ByteArray?): CborMapBuilder = apply { if (value != null) put(key, value) }
    fun putIfPresent(key: Int, value: CborValue?): CborMapBuilder = apply { if (value != null) put(key, value) }

    fun <T> putListIfPresent(key: Int, items: List<T>?, encodeItem: (T) -> CborValue): CborMapBuilder = apply {
        if (items != null) put(key, CborValue.Array(items.map(encodeItem)))
    }

    fun build(): CborValue.Map = CborValue.Map(entries)
}

/**
 * Helper for decoding canonical CBOR maps while strictly rejecting any unknown field key.
 */
class CborMapReader(private val map: CborValue.Map) {
    private val usedKeys = HashSet<Int>()

    private fun readOptionalRaw(key: Int): CborValue? {
        usedKeys.add(key)
        return map.entries[key]
    }

    private fun readRequiredRaw(key: Int): CborValue =
        readOptionalRaw(key) ?: throw CborException("missing required field $key")

    fun requireInt(key: Int): Int = readRequiredRaw(key).asInt()
    fun optionalInt(key: Int): Int? = readOptionalRaw(key)?.asInt()
    fun requireUInt(key: Int): UInt = readRequiredRaw(key).asUInt()
    fun optionalUInt(key: Int): UInt? = readOptionalRaw(key)?.asUInt()
    fun requireUByte(key: Int): UByte = readRequiredRaw(key).asUByte()
    fun requireLong(key: Int): Long = readRequiredRaw(key).asLong()
    fun requireULong(key: Int): ULong = readRequiredRaw(key).asULong()
    fun optionalULong(key: Int): ULong? = readOptionalRaw(key)?.asULong()
    fun requireDouble(key: Int): Double = readRequiredRaw(key).asDouble()
    fun requireBoolean(key: Int): Boolean = readRequiredRaw(key).asBoolean()
    fun optionalBoolean(key: Int): Boolean? = readOptionalRaw(key)?.asBoolean()
    fun requireString(key: Int): String = readRequiredRaw(key).asString()
    fun optionalString(key: Int): String? = readOptionalRaw(key)?.asString()
    fun requireBytes(key: Int): ByteArray = readRequiredRaw(key).asBytes()
    fun optionalBytes(key: Int): ByteArray? = readOptionalRaw(key)?.asBytes()

    fun <T> requireObject(key: Int, decode: (CborValue) -> T): T = decode(readRequiredRaw(key))
    fun <T> optionalObject(key: Int, decode: (CborValue) -> T): T? = readOptionalRaw(key)?.let(decode)

    fun <T> requireList(key: Int, decodeItem: (CborValue) -> T): List<T> =
        readRequiredRaw(key).asArray().map(decodeItem)

    fun <T> optionalList(key: Int, decodeItem: (CborValue) -> T): List<T>? =
        readOptionalRaw(key)?.asArray()?.map(decodeItem)

    fun finish() {
        if (map.entries.keys.any { it !in usedKeys }) {
            throw CborException("a field the type doesn't have")
        }
    }
}

internal fun Int.toCborInt(): CborValue = this.toLong().toCborInt()

internal fun Long.toCborInt(): CborValue =
    if (this >= 0L) CborValue.Unsigned(this.toULong())
    else CborValue.Negative((-1L - this).toULong())

internal fun CborValue.asInt(): Int {
    val long = asLong()
    if (long < Int.MIN_VALUE || long > Int.MAX_VALUE) throw CborException("integer out of Int range")
    return long.toInt()
}

internal fun CborValue.asLong(): Long = when (this) {
    is CborValue.Unsigned -> {
        if (value > Long.MAX_VALUE.toULong()) throw CborException("integer out of Long range")
        value.toLong()
    }
    is CborValue.Negative -> {
        if (raw > Long.MAX_VALUE.toULong()) throw CborException("integer out of Long range")
        -1L - raw.toLong()
    }
    else -> throw CborException("expected integer")
}

internal fun CborValue.asUInt(): UInt {
    val unsigned = (this as? CborValue.Unsigned)?.value ?: throw CborException("expected unsigned integer")
    if (unsigned > UInt.MAX_VALUE.toULong()) throw CborException("integer out of UInt range")
    return unsigned.toUInt()
}

internal fun CborValue.asUByte(): UByte {
    val unsigned = (this as? CborValue.Unsigned)?.value ?: throw CborException("expected unsigned integer")
    if (unsigned > UByte.MAX_VALUE.toULong()) throw CborException("integer out of UByte range")
    return unsigned.toUByte()
}

internal fun CborValue.asULong(): ULong =
    (this as? CborValue.Unsigned)?.value ?: throw CborException("expected unsigned integer")

internal fun CborValue.asDouble(): Double =
    (this as? CborValue.FloatValue)?.value ?: throw CborException("expected float")

internal fun CborValue.asBoolean(): Boolean =
    (this as? CborValue.Bool)?.value ?: throw CborException("expected bool")

internal fun CborValue.asString(): String =
    (this as? CborValue.Text)?.value ?: throw CborException("expected text")

internal fun CborValue.asBytes(): ByteArray =
    (this as? CborValue.Bytes)?.value ?: throw CborException("expected bytes")

internal fun CborValue.asArray(): List<CborValue> =
    (this as? CborValue.Array)?.items ?: throw CborException("expected array")

internal inline fun <T> CborValue.decodeMap(block: (CborMapReader) -> T): T {
    val map = this as? CborValue.Map ?: throw CborException("expected map")
    val reader = CborMapReader(map)
    val result = block(reader)
    reader.finish()
    return result
}

internal inline fun <T> CborValue.decodeTaggedEnum(dispatch: (caseKey: Int, fields: CborMapReader) -> T): T {
    val outer = this as? CborValue.Map ?: throw CborException("expected tagged enum map")
    if (outer.entries.size != 1) throw CborException("tagged enum must have exactly one entry")
    val (caseKey, bodyValue) = outer.entries.entries.first()
    val inner = bodyValue as? CborValue.Map ?: throw CborException("tagged enum body must be a map")
    val reader = CborMapReader(inner)
    val result = dispatch(caseKey, reader)
    reader.finish()
    return result
}

internal fun encodeTaggedEnum(caseKey: Int, buildFields: CborMapBuilder.() -> Unit = {}): CborValue.Map {
    val inner = CborMapBuilder().apply(buildFields).build()
    return CborMapBuilder().put(caseKey, inner).build()
}
