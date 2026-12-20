package com.veil.protocol

import java.io.ByteArrayOutputStream

/**
 * Summary returned after validating and converting length-prefixed HVCC/AVCC NAL units to Annex-B.
 */
data class AnnexBConversionResult(
    val nalCount: Int,
    val hasVps: Boolean,
    val hasSps: Boolean,
    val hasPps: Boolean,
) {
    /** True when at least one parameter set NAL unit was observed. */
    val hasParameterSets: Boolean get() = hasVps || hasSps || hasPps

    /** True when a complete HEVC parameter-set trio (VPS 32, SPS 33, PPS 34) is present. */
    val hasCompleteHevcParameterSets: Boolean get() = hasVps && hasSps && hasPps
}

/**
 * One encoded picture: `[flags: u8][sequence: u32 BE][sentAt: u64 BE][u32 BE len + NALU]...`
 * (`Protocol/v1.md` §7).
 */
class VideoPacket(
    val keyframe: Boolean,
    val sequence: UInt,
    val sentAt: ULong,
    val nalUnits: ByteArray,
) {
    fun encode(): ByteArray {
        val out = ByteArrayOutputStream(HEADER_SIZE + nalUnits.size)
        out.writeU8(if (keyframe) 1 else 0)
        out.writeU32(sequence)
        out.writeU64(sentAt)
        out.write(nalUnits)
        return out.toByteArray()
    }

    /** Returns each NAL unit without its 4-byte big-endian length prefix. */
    fun units(): List<ByteArray> {
        val result = ArrayList<ByteArray>()
        var index = 0
        while (index < nalUnits.size) {
            if (nalUnits.size - index < 4) throw WireException(RelayChannel.VIDEO)
            val len = nalUnits.readU32Be(index)
            if (len == 0u || len.toULong() > (nalUnits.size - index - 4).toULong()) {
                throw WireException(RelayChannel.VIDEO)
            }
            val start = index + 4
            val end = start + len.toInt()
            result.add(nalUnits.copyOfRange(start, end))
            index = end
        }
        if (result.isEmpty()) throw WireException(RelayChannel.VIDEO)
        return result
    }

    /** Inspects parameter-set NAL types without mutating or copying [nalUnits]. */
    fun inspectParameterSets(codec: VideoCodec = VideoCodec.HEVC): AnnexBConversionResult =
        inspectHvcc(nalUnits, 0, nalUnits.size, codec)

    /** Returns a copy of [nalUnits] converted from 4B HVCC/AVCC length prefixes to Annex-B `00 00 00 01`. */
    fun toAnnexB(codec: VideoCodec = VideoCodec.HEVC): Pair<ByteArray, AnnexBConversionResult> {
        val copy = nalUnits.copyOf()
        val info = convertHvccToAnnexBInPlace(copy, 0, copy.size, codec)
        return copy to info
    }

    override fun equals(other: Any?): Boolean =
        this === other || (
            other is VideoPacket &&
                keyframe == other.keyframe &&
                sequence == other.sequence &&
                sentAt == other.sentAt &&
                nalUnits.contentEquals(other.nalUnits)
            )

    override fun hashCode(): Int {
        var result = keyframe.hashCode()
        result = 31 * result + sequence.hashCode()
        result = 31 * result + sentAt.hashCode()
        result = 31 * result + nalUnits.contentHashCode()
        return result
    }

    companion object {
        const val HEADER_SIZE: Int = 13

        const val HEVC_NAL_VPS: Int = 32
        const val HEVC_NAL_SPS: Int = 33
        const val HEVC_NAL_PPS: Int = 34

        const val H264_NAL_SPS: Int = 7
        const val H264_NAL_PPS: Int = 8

        /** Decodes a complete video packet payload, rejecting empty or truncated NAL units. */
        fun decode(payload: ByteArray): VideoPacket {
            val reader = WireReader(payload, RelayChannel.VIDEO)
            val keyframe = (reader.readU8().toInt() and 0x01) != 0
            val sequence = reader.readU32()
            val sentAt = reader.readU64()
            var nalCount = 0
            do {
                val len = reader.readU32()
                if (len == 0u) throw WireException(RelayChannel.VIDEO)
                reader.skipULong(len.toULong())
                nalCount++
            } while (!reader.isAtEnd)
            if (nalCount == 0) throw WireException(RelayChannel.VIDEO)
            return VideoPacket(
                keyframe = keyframe,
                sequence = sequence,
                sentAt = sentAt,
                nalUnits = payload.copyOfRange(HEADER_SIZE, payload.size),
            )
        }

        /**
         * Validates and converts HVCC/AVCC 4-byte big-endian length-prefixed NAL units inside [buffer]
         * into Annex-B `00 00 00 01` start codes **in place** with zero allocation and zero payload copy.
         *
         * If any length prefix is zero or runs out of bounds, throws [WireException] without modifying [buffer].
         */
        fun convertHvccToAnnexBInPlace(
            buffer: ByteArray,
            offset: Int = 0,
            length: Int = buffer.size - offset,
            codec: VideoCodec = VideoCodec.HEVC,
        ): AnnexBConversionResult {
            val info = inspectHvcc(buffer, offset, length, codec)
            val end = offset + length
            var index = offset
            while (index < end) {
                val nalLen = buffer.readU32Be(index).toInt()
                buffer[index] = 0x00
                buffer[index + 1] = 0x00
                buffer[index + 2] = 0x00
                buffer[index + 3] = 0x01
                index += 4 + nalLen
            }
            return info
        }

        private fun inspectHvcc(
            buffer: ByteArray,
            offset: Int,
            length: Int,
            codec: VideoCodec,
        ): AnnexBConversionResult {
            if (offset < 0 || length <= 0 || offset > buffer.size - length) {
                throw WireException(RelayChannel.VIDEO)
            }
            val end = offset + length
            var index = offset
            var nalCount = 0
            var hasVps = false
            var hasSps = false
            var hasPps = false

            while (index < end) {
                if (end - index < 4) throw WireException(RelayChannel.VIDEO)
                val nalLen = buffer.readU32Be(index)
                val payloadStart = index + 4
                if (nalLen == 0u || nalLen.toULong() > (end - payloadStart).toULong()) {
                    throw WireException(RelayChannel.VIDEO)
                }
                val firstByte = buffer[payloadStart].toInt() and 0xFF
                when (codec) {
                    VideoCodec.HEVC -> when ((firstByte ushr 1) and 0x3F) {
                        HEVC_NAL_VPS -> hasVps = true
                        HEVC_NAL_SPS -> hasSps = true
                        HEVC_NAL_PPS -> hasPps = true
                    }
                    VideoCodec.H264 -> when (firstByte and 0x1F) {
                        H264_NAL_SPS -> hasSps = true
                        H264_NAL_PPS -> hasPps = true
                    }
                }
                index = payloadStart + nalLen.toInt()
                nalCount++
            }
            if (nalCount == 0) throw WireException(RelayChannel.VIDEO)
            return AnnexBConversionResult(
                nalCount = nalCount,
                hasVps = hasVps,
                hasSps = hasSps,
                hasPps = hasPps,
            )
        }
    }
}
