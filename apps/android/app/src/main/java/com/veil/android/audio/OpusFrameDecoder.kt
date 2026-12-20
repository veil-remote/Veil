package com.veil.android.audio

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.util.Log
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Decodes raw 10 ms 48 kHz stereo Opus frames to interleaved PCM16 LE via Android API 29+
 * system `MediaCodec("audio/opus")` using canonical RFC 7845 `OpusHead` + pre-skip + pre-roll CSD buffers.
 * Gracefully degrades (`isSupported == false`) on API < 29 or devices lacking an Opus decoder.
 */
class OpusFrameDecoder(
    private val sampleRate: Int = AdaptiveAudioJitterBuffer.SAMPLE_RATE,
    private val channels: Int = AdaptiveAudioJitterBuffer.CHANNELS,
    private val preSkipSamples: Int = DEFAULT_PRE_SKIP_SAMPLES,
) {
    private var codec: MediaCodec? = null
    private val bufferInfo = MediaCodec.BufferInfo()
    var isSupported: Boolean = false
        private set

    init {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            codec = runCatching {
                val (csd0, csd1, csd2) = buildOpusCsdBuffers(sampleRate, channels, preSkipSamples)
                val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, sampleRate, channels).apply {
                    setByteBuffer("csd-0", csd0)
                    setByteBuffer("csd-1", csd1)
                    setByteBuffer("csd-2", csd2)
                }
                val decoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
                decoder.configure(format, null, null, 0)
                decoder.start()
                isSupported = true
                decoder
            }.onFailure {
                Log.w(TAG, "System Opus MediaCodec unavailable: ${it.message}")
                isSupported = false
            }.getOrNull()
        }
    }

    fun decode(opusPacket: ByteArray, presentationTimeUs: Long): ByteArray? {
        val active = codec ?: return null
        if (opusPacket.isEmpty()) return null
        return runCatching {
            val inIdx = active.dequeueInputBuffer(TIMEOUT_US)
            if (inIdx >= 0) {
                val inBuf = active.getInputBuffer(inIdx) ?: return null
                inBuf.clear()
                if (opusPacket.size > inBuf.remaining()) {
                    active.queueInputBuffer(inIdx, 0, 0, presentationTimeUs, 0)
                    return null
                }
                inBuf.put(opusPacket)
                active.queueInputBuffer(inIdx, 0, opusPacket.size, presentationTimeUs, 0)
            }

            val out = ByteArrayOutputStream(1920)
            var first = true
            while (true) {
                val timeout = if (first) OUTPUT_FIRST_TIMEOUT_US else 0L
                first = false
                val outIdx = active.dequeueOutputBuffer(bufferInfo, timeout)
                when {
                    outIdx >= 0 -> {
                        val outBuf = active.getOutputBuffer(outIdx)
                        if (outBuf != null && bufferInfo.size > 0) {
                            outBuf.position(bufferInfo.offset)
                            outBuf.limit(bufferInfo.offset + bufferInfo.size)
                            val chunk = ByteArray(bufferInfo.size)
                            outBuf.get(chunk)
                            out.write(chunk)
                        }
                        active.releaseOutputBuffer(outIdx, false)
                    }
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        Log.i(TAG, "Opus output format changed: ${active.outputFormat}")
                        continue
                    }
                    else -> break
                }
            }
            if (out.size() == 0) null else out.toByteArray()
        }.onFailure {
            Log.w(TAG, "Opus decode error: ${it.message}")
        }.getOrNull()
    }

    fun flush() {
        runCatching { codec?.flush() }
    }

    fun release() {
        codec?.let { active ->
            runCatching { active.stop() }
            runCatching { active.release() }
        }
        codec = null
        isSupported = false
    }

    companion object {
        private const val TAG = "OpusFrameDecoder"
        private const val TIMEOUT_US = 5_000L
        private const val OUTPUT_FIRST_TIMEOUT_US = 2_000L
        const val DEFAULT_PRE_SKIP_SAMPLES = 312
        const val SEEK_PRE_ROLL_NS = 80_000_000L

        /** Builds Android MediaCodec Opus CSD-0 (19B `OpusHead`), CSD-1 (pre-skip ns), CSD-2 (seek pre-roll ns). */
        fun buildOpusCsdBuffers(
            sampleRate: Int = 48_000,
            channels: Int = 2,
            preSkipSamples: Int = DEFAULT_PRE_SKIP_SAMPLES,
        ): Triple<ByteBuffer, ByteBuffer, ByteBuffer> {
            val csd0 = ByteBuffer.allocate(19).order(ByteOrder.LITTLE_ENDIAN).apply {
                put("OpusHead".toByteArray(Charsets.US_ASCII))
                put(1.toByte()) // version
                put(channels.toByte()) // channel count
                putShort(preSkipSamples.toShort()) // pre-skip
                putInt(sampleRate) // input sample rate
                putShort(0.toShort()) // output gain
                put(0.toByte()) // mapping family 0
                flip()
            }
            val preSkipNs = preSkipSamples.toLong() * 1_000_000_000L / 48_000L
            val csd1 = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).apply {
                putLong(preSkipNs)
                flip()
            }
            val csd2 = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).apply {
                putLong(SEEK_PRE_ROLL_NS)
                flip()
            }
            return Triple(csd0, csd1, csd2)
        }
    }
}
