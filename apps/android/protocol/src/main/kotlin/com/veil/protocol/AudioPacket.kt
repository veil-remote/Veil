package com.veil.protocol

import java.io.ByteArrayOutputStream

/**
 * Framed high-fidelity audio packet carried on [RelayChannel.AUDIO] (`Protocol/v1.md` §7).
 *
 * Big-endian 24-byte header followed by codec payload:
 * `[magic: u16 = 0x5041 ("PA")][flags: u8][codec: u8][generation: u8][channels: u8]`
 * `[sampleFrames: u16][sequence: u32][sentAtUs: u64][captureDelayUs: u32][payload...]`
 */
class AudioPacket(
    val flags: Int,
    val codec: AudioWireCodec,
    val generation: UByte,
    val channels: UByte,
    val sampleFrames: UShort,
    val sequence: UInt,
    val sentAtUs: ULong,
    val captureDelayUs: UInt,
    val payload: ByteArray,
) {
    val isSilence: Boolean get() = (flags and FLAG_SILENCE) != 0
    val isDiscontinuity: Boolean get() = (flags and FLAG_DISCONTINUITY) != 0

    fun encode(): ByteArray {
        val out = ByteArrayOutputStream(HEADER_SIZE + payload.size)
        out.writeU16(MAGIC.toInt())
        out.writeU8(flags)
        out.writeU8(codec.rawValue)
        out.writeU8(generation.toInt())
        out.writeU8(channels.toInt())
        out.writeU16(sampleFrames.toInt())
        out.writeU32(sequence)
        out.writeU64(sentAtUs)
        out.writeU32(captureDelayUs)
        out.write(payload)
        return out.toByteArray()
    }

    override fun equals(other: Any?): Boolean =
        this === other || (
            other is AudioPacket &&
                flags == other.flags &&
                codec == other.codec &&
                generation == other.generation &&
                channels == other.channels &&
                sampleFrames == other.sampleFrames &&
                sequence == other.sequence &&
                sentAtUs == other.sentAtUs &&
                captureDelayUs == other.captureDelayUs &&
                payload.contentEquals(other.payload)
            )

    override fun hashCode(): Int {
        var result = flags
        result = 31 * result + codec.hashCode()
        result = 31 * result + generation.hashCode()
        result = 31 * result + channels.hashCode()
        result = 31 * result + sampleFrames.hashCode()
        result = 31 * result + sequence.hashCode()
        result = 31 * result + sentAtUs.hashCode()
        result = 31 * result + captureDelayUs.hashCode()
        result = 31 * result + payload.contentHashCode()
        return result
    }

    companion object {
        const val MAGIC: UShort = 0x5041u // "PA"
        const val HEADER_SIZE: Int = 24
        const val MAX_DATAGRAM_PAYLOAD_BYTES: Int = 1150
        const val MAX_RELIABLE_PAYLOAD_BYTES: Int = 64 shl 10

        const val FLAG_SILENCE: Int = 1 shl 0
        const val FLAG_DISCONTINUITY: Int = 1 shl 1
        private const val KNOWN_FLAGS_MASK: Int = 0x03

        /** Fast check distinguishing framed `"PA"` audio packets from legacy raw AAC-ELD frames. */
        fun hasMagicHeader(data: ByteArray): Boolean =
            data.size >= 2 && data[0] == 0x50.toByte() && data[1] == 0x41.toByte()

        /** True for legacy unframed v0.1.4 silence markers (empty payload). */
        fun isLegacySilenceMarker(data: ByteArray): Boolean = data.isEmpty()

        /** True when [data] should be handled as legacy unframed raw AAC-ELD (non-empty and lacks `"PA"` magic). */
        fun isLegacyRawFallback(data: ByteArray): Boolean =
            data.isNotEmpty() && !hasMagicHeader(data)

        fun decode(raw: ByteArray): AudioPacket {
            if (raw.size < HEADER_SIZE) throw WireException(RelayChannel.AUDIO)
            val reader = WireReader(raw, RelayChannel.AUDIO)
            val magic = reader.readU16()
            if (magic != MAGIC) throw WireException(RelayChannel.AUDIO)

            val rawFlags = reader.readU8().toInt()
            if ((rawFlags and KNOWN_FLAGS_MASK.inv()) != 0) throw WireException(RelayChannel.AUDIO)

            val rawCodec = reader.readU8().toInt()
            val codec = try {
                AudioWireCodec.fromRawValue(rawCodec)
            } catch (e: CborException) {
                throw WireException(RelayChannel.AUDIO, cause = e)
            }

            val generation = reader.readU8()
            val channels = reader.readU8()
            if (channels.toInt() !in 1..2) throw WireException(RelayChannel.AUDIO)

            val sampleFrames = reader.readU16()
            val sequence = reader.readU32()
            val sentAtUs = reader.readU64()
            val captureDelayUs = reader.readU32()
            val payload = reader.readRest()

            if ((rawFlags and FLAG_SILENCE) != 0) {
                if (sampleFrames != 0.toUShort() || payload.isNotEmpty()) {
                    throw WireException(RelayChannel.AUDIO)
                }
            } else {
                if (sampleFrames == 0.toUShort() || payload.isEmpty()) {
                    throw WireException(RelayChannel.AUDIO)
                }
                if (codec == AudioWireCodec.PCM_INT16_LE) {
                    val expectedBytes = sampleFrames.toInt() * channels.toInt() * 2
                    if (payload.size != expectedBytes) throw WireException(RelayChannel.AUDIO)
                }
            }

            return AudioPacket(
                flags = rawFlags,
                codec = codec,
                generation = generation,
                channels = channels,
                sampleFrames = sampleFrames,
                sequence = sequence,
                sentAtUs = sentAtUs,
                captureDelayUs = captureDelayUs,
                payload = payload,
            )
        }
    }
}
