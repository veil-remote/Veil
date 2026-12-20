package com.veil.protocol

import java.io.ByteArrayOutputStream
import java.util.zip.DataFormatException
import java.util.zip.Deflater
import java.util.zip.Inflater

/** Constants for the Pinnace v1 wire protocol (`Protocol/v1.md`). */
object Relay {
    const val DEFAULT_PORT: Int = 5988
    const val PROTOCOL_VERSION: Int = 1
    const val ALPN: String = "pinnace/1"
    val PREAMBLE: ByteArray = byteArrayOf(0x42, 0x4E, PROTOCOL_VERSION.toByte(), 0x00)
    const val BOTTLE_TEXT: String = "BN · fair winds — Bitnil"
    const val EXTENSION_PROBE_TEXT: String = "veil-ext/1"
    const val MAX_FRAME_SIZE: Int = 16 shl 20
    const val CLIENT_BLOB_LIMIT: Int = 8 shl 20
    const val MAX_FILE_CHUNK_SIZE: Int = 1 shl 20
    const val DEFAULT_FILE_CHUNK_SIZE: Int = 256 shl 10
    val MAX_FILE_TRANSFER_SIZE: ULong = 512UL shl 20
    const val VIDEO_PART_SIZE: Int = 16 shl 10
    const val ADMISSION_CONTROL_LIMIT: Int = 4 shl 10
    const val CLIENT_CONTROL_LIMIT: Int = 256 shl 10
    const val HOST_CONTROL_LIMIT: Int = 1 shl 20
    const val HEADER_SIZE: Int = 5
    const val DEFLATE_FLAG: Int = 0x80
    const val DEFLATE_THRESHOLD: Int = 256
    const val BONJOUR_TYPE: String = "_pinnace._tcp"
    const val TXT_KEY: String = "key"
    const val TXT_HOST: String = "host"
}

enum class RelayChannel(val rawValue: Int, val wireName: String) {
    CONTROL(0x01, "control"),
    VIDEO(0x02, "video"),
    AUDIO(0x03, "audio"),
    INPUT(0x04, "input"),
    BLOB(0x05, "blob"),
    PING(0x06, "ping"),
    PONG(0x07, "pong"),
    REPORT(0x08, "report"),
    VIDEO_PART(0x09, "videoPart"),
    BOTTLE(0x42, "bottle");

    internal fun limitFrom(peer: RelayPeer): Int? = when (this) {
        CONTROL -> if (peer == RelayPeer.HOST) Relay.HOST_CONTROL_LIMIT else Relay.CLIENT_CONTROL_LIMIT
        VIDEO -> Relay.MAX_FRAME_SIZE
        BLOB -> if (peer == RelayPeer.HOST) Relay.MAX_FRAME_SIZE else Relay.CLIENT_BLOB_LIMIT
        VIDEO_PART -> 64 shl 10
        AUDIO -> if (peer == RelayPeer.HOST) 64 shl 10 else null
        INPUT -> if (peer == RelayPeer.CLIENT) 23 else null
        REPORT -> if (peer == RelayPeer.CLIENT) 24 else null
        PING, PONG -> 8
        BOTTLE -> 256
    }

    internal val hasFixedLength: Boolean
        get() = this == PING || this == PONG || this == REPORT

    companion object {
        fun fromRawValue(raw: Int): RelayChannel? = entries.firstOrNull { it.rawValue == raw }
    }
}

enum class RelayPeer {
    CLIENT,
    HOST,
}

sealed class RelayFrameException(message: String) : Exception(message) {
    data object BadPreamble : RelayFrameException("bad preamble") {
        private fun readResolve(): Any = BadPreamble
    }

    data class UnsupportedVersion(val version: Int) : RelayFrameException("unsupported protocol version: $version")
    data class UnknownChannel(val rawChannel: Int) : RelayFrameException("unknown relay channel: $rawChannel")
    data class FrameTooLarge(val size: Int) : RelayFrameException("relay frame too large: $size")
    data class WrongLength(val size: Int) : RelayFrameException("relay frame wrong length: $size")
    data object MalformedDeflate : RelayFrameException("malformed raw deflate payload") {
        private fun readResolve(): Any = MalformedDeflate
    }
}

/**
 * Raw RFC 1951 DEFLATE (no zlib header, no shared dictionary) for control payloads.
 */
object RawDeflate {
    fun compress(payload: ByteArray): ByteArray? {
        if (payload.isEmpty()) return null
        val deflater = Deflater(Deflater.DEFAULT_COMPRESSION, true)
        return try {
            deflater.setInput(payload)
            deflater.finish()
            val out = ByteArrayOutputStream(payload.size)
            val buffer = ByteArray(4096)
            while (!deflater.finished()) {
                val count = deflater.deflate(buffer)
                if (count == 0 && deflater.needsInput()) break
                out.write(buffer, 0, count)
            }
            if (out.size() == 0) null else out.toByteArray()
        } finally {
            deflater.end()
        }
    }

    fun inflate(wire: ByteArray, limit: Int): ByteArray {
        if (wire.isEmpty()) throw RelayFrameException.MalformedDeflate
        val inflater = Inflater(true)
        return try {
            inflater.setInput(wire)
            val out = ByteArrayOutputStream(minOf(wire.size * 2, limit))
            val buffer = ByteArray(4096)
            var total = 0
            while (!inflater.finished()) {
                val count = try {
                    inflater.inflate(buffer)
                } catch (_: DataFormatException) {
                    throw RelayFrameException.MalformedDeflate
                }
                if (count > 0) {
                    total += count
                    if (total > limit) {
                        throw RelayFrameException.FrameTooLarge(limit + 1)
                    }
                    out.write(buffer, 0, count)
                } else {
                    if (inflater.needsInput() || inflater.needsDictionary()) {
                        throw RelayFrameException.MalformedDeflate
                    }
                }
            }
            if (total == 0 || inflater.remaining != 0) {
                throw RelayFrameException.MalformedDeflate
            }
            out.toByteArray()
        } finally {
            inflater.end()
        }
    }
}

/** Wire format: `[channel: u8 (0x80 = deflated)][length: u32 BE][payload]`. */
class RelayFrame(
    val channel: RelayChannel,
    val payload: ByteArray,
) {
    fun encode(): ByteArray {
        val out = ByteArrayOutputStream(Relay.HEADER_SIZE + payload.size)
        append(channel, payload, out)
        return out.toByteArray()
    }

    override fun equals(other: Any?): Boolean =
        this === other || (other is RelayFrame && channel == other.channel && payload.contentEquals(other.payload))

    override fun hashCode(): Int = 31 * channel.hashCode() + payload.contentHashCode()

    override fun toString(): String = "RelayFrame(channel=${channel.wireName}, size=${payload.size})"

    companion object {
        fun append(channel: RelayChannel, payload: ByteArray, out: ByteArrayOutputStream) {
            if (channel == RelayChannel.CONTROL && payload.size >= Relay.DEFLATE_THRESHOLD) {
                val deflated = RawDeflate.compress(payload)
                if (deflated != null && deflated.size < payload.size) {
                    appendHeader(channel.rawValue or Relay.DEFLATE_FLAG, deflated.size, out)
                    out.write(deflated)
                    return
                }
            }
            appendHeader(channel.rawValue, payload.size, out)
            out.write(payload)
        }

        private fun appendHeader(rawChannel: Int, length: Int, out: ByteArrayOutputStream) {
            require(length in 0..Relay.MAX_FRAME_SIZE) { "Relay frame payload exceeds maxFrameSize" }
            out.writeU8(rawChannel)
            out.writeU32(length.toUInt())
        }

        fun control(request: ControlRequest): ByteArray = RelayFrame(RelayChannel.CONTROL, request.encode()).encode()
        fun control(response: ControlResponse): ByteArray = RelayFrame(RelayChannel.CONTROL, response.encode()).encode()

        /**
         * Splits an encoded `VideoPacket` into 16 KiB [RelayChannel.VIDEO_PART] frames followed by a final
         * [RelayChannel.VIDEO] frame so control/audio frames can interleave on stream carriers.
         */
        fun video(packet: ByteArray): List<ByteArray> {
            if (packet.isEmpty()) return listOf(RelayFrame(RelayChannel.VIDEO, packet).encode())
            val frames = ArrayList<ByteArray>((packet.size + Relay.VIDEO_PART_SIZE - 1) / Relay.VIDEO_PART_SIZE)
            var start = 0
            while (start < packet.size) {
                val end = minOf(start + Relay.VIDEO_PART_SIZE, packet.size)
                val channel = if (end == packet.size) RelayChannel.VIDEO else RelayChannel.VIDEO_PART
                frames.add(RelayFrame(channel, packet.copyOfRange(start, end)).encode())
                start = end
            }
            return frames
        }
    }
}

/**
 * Incremental parser for [RelayFrame] streams enforcing preamble, directionality, admission limits,
 * fixed lengths, and inflated control payload caps right at header arrival.
 */
class RelayFrameParser(private val peer: RelayPeer) {
    var controlLimit: Int = if (peer == RelayPeer.CLIENT) Relay.ADMISSION_CONTROL_LIMIT else Relay.HOST_CONTROL_LIMIT

    private var buffer = ByteArray(0)
    private var offset = 0
    private var greeted = false

    val pendingBytes: Int get() = buffer.size - offset

    fun append(data: ByteArray) {
        if (data.isEmpty()) return
        if (offset >= buffer.size) {
            buffer = data.copyOf()
            offset = 0
        } else {
            val combined = ByteArray(pendingBytes + data.size)
            System.arraycopy(buffer, offset, combined, 0, pendingBytes)
            System.arraycopy(data, 0, combined, pendingBytes, data.size)
            buffer = combined
            offset = 0
        }
    }

    fun next(): RelayFrame? {
        if (!greeted) {
            if (!readPreamble()) return null
        }
        val available = pendingBytes
        if (available < Relay.HEADER_SIZE) return null

        val rawChannel = buffer[offset].toInt() and 0xFF
        val deflated = (rawChannel and Relay.DEFLATE_FLAG) != 0
        val channel = RelayChannel.fromRawValue(rawChannel and Relay.DEFLATE_FLAG.inv())
            ?: throw RelayFrameException.UnknownChannel(rawChannel)
        if (deflated && channel != RelayChannel.CONTROL) {
            throw RelayFrameException.UnknownChannel(rawChannel)
        }
        val channelLimit = channel.limitFrom(peer) ?: throw RelayFrameException.UnknownChannel(rawChannel)
        if (peer == RelayPeer.CLIENT && channel == RelayChannel.BLOB && controlLimit <= Relay.ADMISSION_CONTROL_LIMIT) {
            throw RelayFrameException.UnknownChannel(rawChannel)
        }

        val limit = if (channel == RelayChannel.CONTROL) controlLimit else channelLimit
        val rawLength = buffer.readU32Be(offset + 1).toULong()
        if (rawLength > limit.toULong()) {
            val reported = if (rawLength > Int.MAX_VALUE.toULong()) Int.MAX_VALUE else rawLength.toInt()
            throw RelayFrameException.FrameTooLarge(reported)
        }
        val length = rawLength.toInt()
        if (channel.hasFixedLength && length != limit) {
            throw RelayFrameException.WrongLength(length)
        }

        val frameSize = Relay.HEADER_SIZE + length
        if (available < frameSize) return null

        val wire = buffer.copyOfRange(offset + Relay.HEADER_SIZE, offset + frameSize)
        val payload = if (deflated) RawDeflate.inflate(wire, limit) else wire
        offset += frameSize
        compact()
        return RelayFrame(channel, payload)
    }

    private fun readPreamble(): Boolean {
        val preambleSize = Relay.PREAMBLE.size
        if (pendingBytes < preambleSize) return false
        val b0 = buffer[offset]
        val b1 = buffer[offset + 1]
        val version = buffer[offset + 2].toInt() and 0xFF
        val flags = buffer[offset + 3]
        if (b0 != Relay.PREAMBLE[0] || b1 != Relay.PREAMBLE[1] || flags != Relay.PREAMBLE[3]) {
            throw RelayFrameException.BadPreamble
        }
        if (version != Relay.PROTOCOL_VERSION) {
            throw RelayFrameException.UnsupportedVersion(version)
        }
        offset += preambleSize
        greeted = true
        compact()
        return true
    }

    private fun compact() {
        if (offset == buffer.size) {
            buffer = ByteArray(0)
            offset = 0
        } else if (offset >= 65_536 && offset * 2 >= buffer.size) {
            buffer = buffer.copyOfRange(offset, buffer.size)
            offset = 0
        }
    }
}
