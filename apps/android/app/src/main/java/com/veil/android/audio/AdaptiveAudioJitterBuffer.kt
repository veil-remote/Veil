package com.veil.android.audio

import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioPacket

/**
 * Pure Kotlin 48 kHz stereo PCM16 LE adaptive jitter buffer with:
 * - `QUALITY_PRIORITY`: target `160ms`, deadband `±25ms`, hard cap `360ms`, resume `40ms`
 * - `LOW_LATENCY`: target `35ms`, deadband `±8ms`, hard cap `160ms`, resume `15ms`
 * - Monotonic `generation` filtering & `pendingGenerationDiscontinuity` barrier (TLA+ Invariant #6)
 * - Smooth linear micro-fade-out (120 frames = 2.5 ms) on silence/discontinuity/underrun resets.
 */
class AdaptiveAudioJitterBuffer(
    initialMode: AudioDeliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
) {
    data class ProfileParams(
        val targetMs: Int,
        val deadbandMs: Int,
        val minMs: Int,
        val maxMs: Int,
        val hardMaxMs: Int,
        val plcMinResumeMs: Int,
    )

    data class Stats(
        val bufferedMs: Double,
        val targetMs: Int,
        val deadbandMs: Int,
        val underruns: Long,
        val droppedOldGeneration: Long,
        val droppedOverflow: Long,
        val isPriming: Boolean,
        val activeGeneration: UByte?,
    )

    private var params = paramsFor(initialMode)
    private var expectedGeneration: UByte? = null
    private var pendingGenerationDiscontinuity = false
    private var lastSequence: UInt? = null
    private var isPriming = true
    private var hasHadUnderrun = false
    private var pendingFadeOut = false
    private var lastOutputLeft: Short = 0
    private var lastOutputRight: Short = 0

    private var underruns = 0L
    private var droppedOldGeneration = 0L
    private var droppedOverflow = 0L

    // Interleaved PCM16 LE circular ring buffer in frames (4 bytes/frame = L16 + R16).
    private val capacityBytes = MAX_CAPACITY_FRAMES * BYTES_PER_FRAME
    private val ring = ByteArray(capacityBytes)
    private var readPos = 0
    private var writePos = 0
    private var bufferedBytes = 0

    @Synchronized
    fun configure(deliveryMode: AudioDeliveryMode, generation: UByte) {
        params = paramsFor(deliveryMode)
        if (expectedGeneration != generation) {
            expectedGeneration = generation
            pendingGenerationDiscontinuity = true
        }
    }

    @Synchronized
    fun pushPacket(
        generation: UByte,
        sequence: UInt,
        flags: Int,
        pcm16Le: ByteArray,
    ): Boolean {
        val expected = expectedGeneration
        if (expected != null && generation != expected) {
            droppedOldGeneration++
            return false
        }

        if ((flags and AudioPacket.FLAG_SILENCE) != 0) {
            armFadeAndClearLocked(resetGenerationFlag = false)
            lastSequence = sequence
            hasHadUnderrun = false
            return true
        }

        val isDiscontinuity = (flags and AudioPacket.FLAG_DISCONTINUITY) != 0 || pendingGenerationDiscontinuity
        if (isDiscontinuity) {
            armFadeAndClearLocked(resetGenerationFlag = true)
            lastSequence = sequence
            hasHadUnderrun = false
        } else {
            lastSequence = sequence
        }

        if (pcm16Le.isEmpty() || pcm16Le.size % BYTES_PER_FRAME != 0) {
            return false
        }

        appendBytesLocked(pcm16Le)

        val hardCapBytes = params.hardMaxMs * BYTES_PER_MS
        if (bufferedBytes > hardCapBytes) {
            val excess = alignToFrame(bufferedBytes - params.targetMs * BYTES_PER_MS)
            dropOldestLocked(excess)
            droppedOverflow++
        } else if (bufferedBytes > params.maxMs * BYTES_PER_MS) {
            // Trim only when outside [minMs, maxMs] so steady-state inside ±deadbandMs stays untouched.
            val targetCeiling = (params.targetMs + params.deadbandMs) * BYTES_PER_MS
            if (bufferedBytes > targetCeiling) {
                val excess = alignToFrame(bufferedBytes - targetCeiling)
                dropOldestLocked(excess)
                droppedOverflow++
            }
        }
        return true
    }

    @Synchronized
    fun readPcm16(dest: ByteArray, offset: Int = 0, byteLength: Int = dest.size - offset): Int {
        val alignedLen = alignToFrame(byteLength.coerceAtMost(dest.size - offset).coerceAtLeast(0))
        if (alignedLen == 0) return 0

        if (isPriming) {
            val thresholdMs = if (hasHadUnderrun) params.plcMinResumeMs else params.targetMs
            if (bufferedBytes < thresholdMs * BYTES_PER_MS) {
                writeSilenceWithFadeLocked(dest, offset, alignedLen)
                return alignedLen
            }
            isPriming = false
        }

        if (bufferedBytes < alignedLen) {
            // Underrun: play whatever remains if fade needed, otherwise emit silence + micro-fade-out.
            val copied = if (bufferedBytes > 0) {
                val take = alignToFrame(bufferedBytes)
                copyOutLocked(dest, offset, take)
                take
            } else {
                0
            }
            if (copied < alignedLen) {
                pendingFadeOut = pendingFadeOut || copied > 0 || lastOutputLeft != 0.toShort() || lastOutputRight != 0.toShort()
                writeSilenceWithFadeLocked(dest, offset + copied, alignedLen - copied)
            }
            underruns++
            hasHadUnderrun = true
            isPriming = true
            return alignedLen
        }

        copyOutLocked(dest, offset, alignedLen)
        updateLastSampleLocked(dest, offset + alignedLen - BYTES_PER_FRAME)
        return alignedLen
    }

    @Synchronized
    fun reset(clearGeneration: Boolean = false) {
        armFadeAndClearLocked(resetGenerationFlag = true)
        lastSequence = null
        hasHadUnderrun = false
        if (clearGeneration) {
            expectedGeneration = null
            pendingGenerationDiscontinuity = false
        }
    }

    @Synchronized
    fun stats(): Stats = Stats(
        bufferedMs = bufferedBytes.toDouble() / BYTES_PER_MS.toDouble(),
        targetMs = params.targetMs,
        deadbandMs = params.deadbandMs,
        underruns = underruns,
        droppedOldGeneration = droppedOldGeneration,
        droppedOverflow = droppedOverflow,
        isPriming = isPriming,
        activeGeneration = expectedGeneration,
    )

    private fun armFadeAndClearLocked(resetGenerationFlag: Boolean) {
        if (bufferedBytes > 0 || lastOutputLeft != 0.toShort() || lastOutputRight != 0.toShort()) {
            pendingFadeOut = true
        }
        readPos = 0
        writePos = 0
        bufferedBytes = 0
        isPriming = true
        if (resetGenerationFlag) {
            pendingGenerationDiscontinuity = false
        }
    }

    private fun appendBytesLocked(src: ByteArray) {
        if (src.size >= capacityBytes) {
            // Keep only the newest tail fitting the ring buffer.
            val start = src.size - capacityBytes
            System.arraycopy(src, start, ring, 0, capacityBytes)
            readPos = 0
            writePos = 0
            bufferedBytes = capacityBytes
            droppedOverflow++
            return
        }
        val freeSpace = capacityBytes - bufferedBytes
        if (src.size > freeSpace) {
            val needDrop = alignToFrame(src.size - freeSpace)
            dropOldestLocked(needDrop)
            droppedOverflow++
        }
        val firstChunk = minOf(src.size, capacityBytes - writePos)
        System.arraycopy(src, 0, ring, writePos, firstChunk)
        val remaining = src.size - firstChunk
        if (remaining > 0) {
            System.arraycopy(src, firstChunk, ring, 0, remaining)
        }
        writePos = (writePos + src.size) % capacityBytes
        bufferedBytes += src.size
    }

    private fun dropOldestLocked(bytes: Int) {
        val toDrop = minOf(bytes, bufferedBytes)
        readPos = (readPos + toDrop) % capacityBytes
        bufferedBytes -= toDrop
    }

    private fun copyOutLocked(dest: ByteArray, offset: Int, byteLen: Int) {
        val firstChunk = minOf(byteLen, capacityBytes - readPos)
        System.arraycopy(ring, readPos, dest, offset, firstChunk)
        val remaining = byteLen - firstChunk
        if (remaining > 0) {
            System.arraycopy(ring, 0, dest, offset + firstChunk, remaining)
        }
        readPos = (readPos + byteLen) % capacityBytes
        bufferedBytes -= byteLen
    }

    private fun writeSilenceWithFadeLocked(dest: ByteArray, offset: Int, byteLen: Int) {
        dest.fill(0, offset, offset + byteLen)
        if (!pendingFadeOut) return
        val totalFrames = byteLen / BYTES_PER_FRAME
        val fadeFrames = minOf(FADE_OUT_FRAMES, totalFrames)
        for (i in 0 until fadeFrames) {
            val gain = 1.0 - (i + 1).toDouble() / fadeFrames.toDouble()
            val l = (lastOutputLeft * gain).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
            val r = (lastOutputRight * gain).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
            val pos = offset + i * BYTES_PER_FRAME
            dest[pos] = (l.toInt() and 0xFF).toByte()
            dest[pos + 1] = ((l.toInt() ushr 8) and 0xFF).toByte()
            dest[pos + 2] = (r.toInt() and 0xFF).toByte()
            dest[pos + 3] = ((r.toInt() ushr 8) and 0xFF).toByte()
        }
        lastOutputLeft = 0
        lastOutputRight = 0
        pendingFadeOut = false
    }

    private fun updateLastSampleLocked(src: ByteArray, frameOffset: Int) {
        if (frameOffset < 0 || frameOffset + 3 >= src.size) return
        val l = (src[frameOffset].toInt() and 0xFF) or (src[frameOffset + 1].toInt() shl 8)
        val r = (src[frameOffset + 2].toInt() and 0xFF) or (src[frameOffset + 3].toInt() shl 8)
        lastOutputLeft = l.toShort()
        lastOutputRight = r.toShort()
    }

    private fun alignToFrame(bytes: Int): Int = bytes - (bytes % BYTES_PER_FRAME)

    companion object {
        const val SAMPLE_RATE = 48_000
        const val CHANNELS = 2
        const val BYTES_PER_SAMPLE = 2
        const val BYTES_PER_FRAME = CHANNELS * BYTES_PER_SAMPLE // 4 bytes
        const val FRAMES_PER_MS = SAMPLE_RATE / 1000 // 48
        const val BYTES_PER_MS = FRAMES_PER_MS * BYTES_PER_FRAME // 192 bytes/ms
        private const val FADE_OUT_FRAMES = 120 // 2.5 ms linear ramp
        private const val MAX_CAPACITY_FRAMES = SAMPLE_RATE // 1 second hard ring ceiling

        fun paramsFor(mode: AudioDeliveryMode): ProfileParams = when (mode) {
            AudioDeliveryMode.QUALITY_PRIORITY -> ProfileParams(
                targetMs = 160,
                deadbandMs = 25,
                minMs = 140,
                maxMs = 220,
                hardMaxMs = 360,
                plcMinResumeMs = 40,
            )
            AudioDeliveryMode.LOW_LATENCY -> ProfileParams(
                targetMs = 35,
                deadbandMs = 8,
                minMs = 20,
                maxMs = 90,
                hardMaxMs = 160,
                plcMinResumeMs = 15,
            )
        }
    }
}
