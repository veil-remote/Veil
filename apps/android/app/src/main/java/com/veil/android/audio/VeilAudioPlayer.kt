package com.veil.android.audio

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Process
import android.util.Log
import androidx.compose.runtime.Immutable
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioPacket
import com.veil.protocol.AudioStreamConfig
import com.veil.protocol.AudioWireCodec
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.abs
import kotlin.math.sqrt

@Immutable
data class AudioTelemetry(
    val codec: AudioWireCodec? = null,
    val deliveryMode: AudioDeliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
    val bufferMs: Double = 0.0,
    val underruns: Long = 0L,
    val hostMuted: Boolean = true,
    val activeGeneration: UByte = 0u,
    val isPlaying: Boolean = false,
)

/**
 * Dedicated high-priority `AudioTrack` consumer fed by [AdaptiveAudioJitterBuffer].
 * Handles 24B `"PA"` framed LAN PCM16 LE (zero-codec) and WAN Opus (via [OpusFrameDecoder]),
 * plus 0ms metadata-only hot-toggles when only `muteHostAudio` changes while actively playing.
 */
class VeilAudioPlayer(
    private val appContext: Context? = null,
) {
    private val jitterBuffer = AdaptiveAudioJitterBuffer(AudioDeliveryMode.QUALITY_PRIORITY)
    private var opusDecoder: OpusFrameDecoder? = null
    private var activeConfig: AudioStreamConfig? = null
    private val running = AtomicBoolean(false)
    private var playbackThread: Thread? = null
    private var audioTrack: AudioTrack? = null
    private var focusRequest: AudioFocusRequest? = null
    @Volatile private var focusGranted: Boolean = false
    @Volatile private var allowMixWithOthers: Boolean = false

    private val _telemetry = MutableStateFlow(AudioTelemetry())
    val telemetry: StateFlow<AudioTelemetry> = _telemetry.asStateFlow()

    // Layer 2: network receive stats
    private val loggedFirstPacket = AtomicBoolean(false)
    private val rxPacketCount = AtomicLong(0L)
    private val rxPayloadBytes = AtomicLong(0L)
    private val decodeErrors = AtomicLong(0L)
    @Volatile private var lastRxCodec: AudioWireCodec? = null
    @Volatile private var lastRxSampleRate: Int = AdaptiveAudioJitterBuffer.SAMPLE_RATE
    @Volatile private var lastRxChannels: Int = AdaptiveAudioJitterBuffer.CHANNELS
    @Volatile private var lastRxSeq: UInt = 0u

    // Layer 3: decode/buffer -> pre-write PCM amplitude stats
    private val loggedFirstNonZeroPcm = AtomicBoolean(false)
    private val pcmChunksWritten = AtomicLong(0L)
    private val nonZeroPcmChunks = AtomicLong(0L)
    private val windowPeak = AtomicInteger(0)
    private val windowRmsSumBits = AtomicLong(java.lang.Double.doubleToRawLongBits(0.0))
    private val windowRmsSamples = AtomicLong(0L)
    private val windowRmsLock = Any()

    // Layer 4: AudioTrack write stats
    private val writtenBytesTotal = AtomicLong(0L)

    private fun resetPipelineStats() {
        loggedFirstPacket.set(false)
        rxPacketCount.set(0L)
        rxPayloadBytes.set(0L)
        decodeErrors.set(0L)
        lastRxCodec = null
        lastRxSampleRate = AdaptiveAudioJitterBuffer.SAMPLE_RATE
        lastRxChannels = AdaptiveAudioJitterBuffer.CHANNELS
        lastRxSeq = 0u
        loggedFirstNonZeroPcm.set(false)
        pcmChunksWritten.set(0L)
        nonZeroPcmChunks.set(0L)
        windowPeak.set(0)
        synchronized(windowRmsLock) {
            windowRmsSumBits.set(java.lang.Double.doubleToRawLongBits(0.0))
            windowRmsSamples.set(0L)
        }
        writtenBytesTotal.set(0L)
    }

    @Synchronized
    fun applyConfig(config: AudioStreamConfig) {
        val prev = activeConfig
        val metadataOnlyChange = isMetadataOnlyHotToggle(
            prev = prev,
            next = config,
            isRunning = running.get(),
            hasTrack = audioTrack != null,
        )

        activeConfig = config
        val mode = config.deliveryMode ?: AudioDeliveryMode.QUALITY_PRIORITY
        val muted = config.muteHostAudio ?: _telemetry.value.hostMuted

        if (metadataOnlyChange) {
            // 0ms hot-toggle for muteHostAudio: preserve decoder & jitter buffer only while actively playing.
            Log.i(TAG, "metadataOnlyChange hostMuted=$muted (0ms hot toggle)")
            _telemetry.value = _telemetry.value.copy(hostMuted = muted)
            return
        }

        val sampleRate = if (config.sampleRate >= 8_000) config.sampleRate else AdaptiveAudioJitterBuffer.SAMPLE_RATE
        Log.i(
            TAG,
            "applyConfig codec=${config.codec} mode=$mode rate=$sampleRate ch=${config.channels} frameMs=${config.frameDurationMs} gen=${config.generation} hostMuted=$muted prevRunning=${running.get()} prevTrack=${audioTrack != null}",
        )
        resetPipelineStats()

        jitterBuffer.configure(mode, config.generation)
        if (config.codec == AudioWireCodec.OPUS) {
            if (opusDecoder == null) {
                opusDecoder = OpusFrameDecoder(
                    sampleRate = sampleRate,
                    channels = config.channels.coerceAtLeast(1),
                    preSkipSamples = if (config.primingFrames > 0) config.primingFrames else OpusFrameDecoder.DEFAULT_PRE_SKIP_SAMPLES,
                )
            } else {
                opusDecoder?.flush()
            }
        }
        _telemetry.value = _telemetry.value.copy(
            codec = config.codec,
            deliveryMode = mode,
            hostMuted = muted,
            activeGeneration = config.generation,
        )
        start()
    }

    @Synchronized
    fun ensureStartedIfConfigured() {
        val cfg = activeConfig ?: return
        if (!running.get()) {
            applyConfig(cfg)
        }
    }

    /** Ingests one raw `Channel.AUDIO` frame from `VeilSessionClient`. */
    fun pushRawAudioFrame(raw: ByteArray) {
        if (AudioPacket.isLegacySilenceMarker(raw)) {
            return
        }
        if (!AudioPacket.hasMagicHeader(raw)) {
            if (decodeErrors.incrementAndGet() <= 5L) {
                Log.w(TAG, "Audio frame missing PA magic header len=${raw.size}")
            }
            return
        }
        val packet = runCatching { AudioPacket.decode(raw) }
            .onFailure {
                val errs = decodeErrors.incrementAndGet()
                if (errs <= 10L || errs % 100L == 0L) {
                    Log.w(TAG, "AudioPacket.decode failed errCount=$errs len=${raw.size}: ${it.message}")
                }
            }
            .getOrNull() ?: return

        val rxCount = rxPacketCount.incrementAndGet()
        rxPayloadBytes.addAndGet(packet.payload.size.toLong())
        lastRxCodec = packet.codec
        val rate = activeConfig?.sampleRate?.takeIf { it >= 8_000 } ?: AdaptiveAudioJitterBuffer.SAMPLE_RATE
        val packetChannels = packet.channels.toInt()
        lastRxSampleRate = rate
        lastRxChannels = packetChannels
        lastRxSeq = packet.sequence

        if (loggedFirstPacket.compareAndSet(false, true)) {
            Log.i(
                TAG,
                "first PA packet rxPackets=$rxCount codec=${packet.codec} gen=${packet.generation} rate=$rate ch=$packetChannels frames=${packet.sampleFrames} seq=${packet.sequence} bytes=${packet.payload.size} flags=${packet.flags}",
            )
        }
        if (packet.isSilence) {
            jitterBuffer.pushPacket(packet.generation, packet.sequence, packet.flags, ByteArray(0))
            return
        }
        when (packet.codec) {
            AudioWireCodec.PCM_INT16_LE -> {
                val pcm = if (packetChannels == 1) upmixMonoPcm16ToStereo(packet.payload) else packet.payload
                jitterBuffer.pushPacket(packet.generation, packet.sequence, packet.flags, pcm)
            }
            AudioWireCodec.OPUS -> {
                val decoded = opusDecoder?.decode(packet.payload, packet.sentAtUs.toLong()) ?: return
                val pcm = if (packetChannels == 1) upmixMonoPcm16ToStereo(decoded) else decoded
                jitterBuffer.pushPacket(packet.generation, packet.sequence, packet.flags, pcm)
            }
            AudioWireCodec.AAC_ELD -> Unit
        }
    }

    @Synchronized
    fun start() {
        if (running.getAndSet(true)) return
        val threadSampleRate = activeConfig?.sampleRate?.takeIf { it >= 8_000 } ?: AdaptiveAudioJitterBuffer.SAMPLE_RATE
        val thread = Thread({ runPlaybackLoop(threadSampleRate) }, "veil-audio-play").apply {
            isDaemon = true
        }
        playbackThread = thread
        thread.start()
    }

    @Synchronized
    fun stop() {
        running.set(false)
        playbackThread?.interrupt()
        playbackThread = null
        releaseTrack(expectedTrack = null)
        abandonAudioFocus()
        activeConfig = null
        jitterBuffer.reset(clearGeneration = true)
        resetPipelineStats()
        _telemetry.value = _telemetry.value.copy(isPlaying = false, bufferMs = 0.0)
        Log.i(TAG, "stopped and cleared activeConfig")
    }

    @Synchronized
    fun release() {
        stop()
        opusDecoder?.release()
        opusDecoder = null
    }

    private fun runPlaybackLoop(sampleRate: Int) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
        requestAudioFocus()
        val track = createAudioTrack(sampleRate) ?: run {
            Log.w(TAG, "createAudioTrack returned null rate=$sampleRate")
            abandonAudioFocus()
            running.set(false)
            return
        }
        synchronized(this) {
            if (!running.get()) {
                runCatching { track.release() }
                abandonAudioFocus()
                return
            }
            audioTrack = track
        }
        runCatching {
            track.setVolume(AudioTrack.getMaxVolume())
            track.play()
            Log.i(
                TAG,
                "AudioTrack.play() ok playState=${track.playState} sessionId=${track.audioSessionId} rate=$sampleRate focusGranted=$focusGranted",
            )
        }.onFailure {
            Log.w(TAG, "AudioTrack.play() failed: ${it.message}")
            releaseTrack(expectedTrack = track)
            abandonAudioFocus()
            running.set(false)
            return
        }
        _telemetry.value = _telemetry.value.copy(isPlaying = true)

        val chunk = ByteArray(CHUNK_BYTES_10MS)
        var telemetryCounter = 0
        var logCounter = 0
        try {
            while (running.get() && !Thread.currentThread().isInterrupted) {
                val read = jitterBuffer.readPcm16(chunk, 0, chunk.size)
                if (read > 0) {
                    val (rms, peak) = measurePcm16Amplitude(chunk, read)
                    pcmChunksWritten.incrementAndGet()
                    if (peak > 0) {
                        nonZeroPcmChunks.incrementAndGet()
                        if (loggedFirstNonZeroPcm.compareAndSet(false, true)) {
                            Log.i(
                                TAG,
                                "firstNonZeroPcm rms=${"%.1f".format(rms)} peak=$peak rxPackets=${rxPacketCount.get()} codec=$lastRxCodec rate=$lastRxSampleRate ch=$lastRxChannels playState=${track.playState} sessionId=${track.audioSessionId}",
                            )
                        }
                    }
                    updatePeakAndRms(rms, peak)

                    val written = track.write(chunk, 0, read, AudioTrack.WRITE_BLOCKING)
                    if (written < 0) {
                        Log.w(TAG, "AudioTrack.write error=$written playState=${track.playState}")
                        break
                    }
                    writtenBytesTotal.addAndGet(written.toLong())
                }
                telemetryCounter++
                if (telemetryCounter >= 10) { // ~100ms telemetry cadence
                    telemetryCounter = 0
                    val s = jitterBuffer.stats()
                    _telemetry.value = _telemetry.value.copy(
                        bufferMs = s.bufferedMs,
                        underruns = s.underruns,
                        activeGeneration = s.activeGeneration ?: _telemetry.value.activeGeneration,
                    )
                    logCounter++
                    if (logCounter >= 10) { // ~1s pipeline snapshot
                        logCounter = 0
                        val (winRms, winPeak) = drainWindowAmplitude()
                        Log.i(
                            TAG,
                            "audioPipeline rxPackets=${rxPacketCount.get()} rxBytes=${rxPayloadBytes.get()} rxErrs=${decodeErrors.get()} codec=${lastRxCodec ?: _telemetry.value.codec} rate=$lastRxSampleRate ch=$lastRxChannels seq=$lastRxSeq bufMs=${"%.1f".format(s.bufferedMs)} pcmChunks=${pcmChunksWritten.get()} pcmNonZeroChunks=${nonZeroPcmChunks.get()} windowRms=${"%.1f".format(winRms)} windowPeak=$winPeak writtenBytes=${writtenBytesTotal.get()} playState=${track.playState} sessionId=${track.audioSessionId} underruns=${s.underruns} dropOldGen=${s.droppedOldGeneration} dropOvfl=${s.droppedOverflow} focus=$focusGranted hostMuted=${_telemetry.value.hostMuted}",
                        )
                    }
                }
            }
        } finally {
            releaseTrack(expectedTrack = track)
            if (!running.get()) {
                _telemetry.value = _telemetry.value.copy(isPlaying = false)
            }
        }
    }

    private fun updatePeakAndRms(rms: Double, peak: Int) {
        while (true) {
            val prev = windowPeak.get()
            if (peak <= prev || windowPeak.compareAndSet(prev, peak)) break
        }
        synchronized(windowRmsLock) {
            val prevSum = java.lang.Double.longBitsToDouble(windowRmsSumBits.get())
            windowRmsSumBits.set(java.lang.Double.doubleToRawLongBits(prevSum + rms))
            windowRmsSamples.incrementAndGet()
        }
    }

    private fun drainWindowAmplitude(): Pair<Double, Int> {
        val peak = windowPeak.getAndSet(0)
        val avgRms = synchronized(windowRmsLock) {
            val count = windowRmsSamples.getAndSet(0L)
            val sum = java.lang.Double.longBitsToDouble(windowRmsSumBits.getAndSet(java.lang.Double.doubleToRawLongBits(0.0)))
            if (count > 0L) sum / count.toDouble() else 0.0
        }
        return avgRms to peak
    }

    @Synchronized
    fun setAllowMixWithOthers(allow: Boolean) {
        if (allowMixWithOthers == allow) return
        allowMixWithOthers = allow
        if (allow) {
            abandonAudioFocus()
        } else if (running.get()) {
            requestAudioFocus()
        }
        Log.i(TAG, "allowMixWithOthers=$allow focusGranted=$focusGranted")
    }

    private fun requestAudioFocus() {
        if (allowMixWithOthers) {
            focusGranted = false
            Log.i(TAG, "requestAudioFocus skipped (allowMixWithOthers=true)")
            return
        }
        val ctx = appContext ?: return
        val audioManager = ctx.getSystemService(AudioManager::class.java) ?: return
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
            .build()
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attrs)
            .setWillPauseWhenDucked(false)
            .setOnAudioFocusChangeListener { change ->
                Log.i(TAG, "onAudioFocusChange change=$change")
            }
            .build()
        val result = runCatching { audioManager.requestAudioFocus(req) }.getOrElse {
            Log.w(TAG, "requestAudioFocus failed: ${it.message}")
            AudioManager.AUDIOFOCUS_REQUEST_FAILED
        }
        focusRequest = req
        focusGranted = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        Log.i(TAG, "requestAudioFocus result=$result granted=$focusGranted")
    }

    private fun abandonAudioFocus() {
        val req = focusRequest ?: return
        focusRequest = null
        focusGranted = false
        val ctx = appContext ?: return
        val audioManager = ctx.getSystemService(AudioManager::class.java) ?: return
        runCatching { audioManager.abandonAudioFocusRequest(req) }
    }

    private fun createAudioTrack(sampleRate: Int): AudioTrack? {
        val channelMask = AudioFormat.CHANNEL_OUT_STEREO
        val encoding = AudioFormat.ENCODING_PCM_16BIT
        val minBuf = AudioTrack.getMinBufferSize(sampleRate, channelMask, encoding)
        if (minBuf <= 0) return null
        val bufferSize = maxOf(minBuf, CHUNK_BYTES_10MS * 4)

        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
            .build()
        val format = AudioFormat.Builder()
            .setSampleRate(sampleRate)
            .setChannelMask(channelMask)
            .setEncoding(encoding)
            .build()

        return runCatching {
            AudioTrack.Builder()
                .setAudioAttributes(attrs)
                .setAudioFormat(format)
                .setBufferSizeInBytes(bufferSize)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                .build()
                .also { Log.i(TAG, "AudioTrack created low-latency rate=$sampleRate bufBytes=$bufferSize minBuf=$minBuf") }
        }.getOrElse {
            runCatching {
                AudioTrack.Builder()
                    .setAudioAttributes(attrs)
                    .setAudioFormat(format)
                    .setBufferSizeInBytes(bufferSize)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_NONE)
                    .build()
                    .also { Log.i(TAG, "AudioTrack created fallback rate=$sampleRate bufBytes=$bufferSize minBuf=$minBuf") }
            }.getOrNull()
        }
    }

    @Synchronized
    private fun releaseTrack(expectedTrack: AudioTrack?) {
        val target = audioTrack ?: return
        if (expectedTrack != null && target !== expectedTrack) {
            return
        }
        audioTrack = null
        runCatching { target.pause() }
        runCatching { target.flush() }
        runCatching { target.release() }
    }

    companion object {
        private const val TAG = "VeilAudioPlayer"
        private const val CHUNK_BYTES_10MS = AdaptiveAudioJitterBuffer.BYTES_PER_MS * 10 // 1920 bytes

        /**
         * Pure JVM-testable rule: a 0ms metadata-only hot toggle is valid ONLY while playback is
         * actively running with a live `AudioTrack`. After `stop()` / disconnect, any incoming
         * config (even with the same `generation=1`) MUST restart the track.
         */
        fun isMetadataOnlyHotToggle(
            prev: AudioStreamConfig?,
            next: AudioStreamConfig,
            isRunning: Boolean,
            hasTrack: Boolean,
        ): Boolean =
            isRunning &&
                hasTrack &&
                prev != null &&
                prev.generation == next.generation &&
                prev.codec == next.codec &&
                prev.profile == next.profile &&
                prev.deliveryMode == next.deliveryMode &&
                prev.frameDurationMs == next.frameDurationMs &&
                prev.sampleRate == next.sampleRate &&
                prev.channels == next.channels

        /** Computes `(rms, peak)` over signed 16-bit little-endian PCM samples. */
        fun measurePcm16Amplitude(pcm: ByteArray, length: Int = pcm.size): Pair<Double, Int> {
            val safeLen = length.coerceIn(0, pcm.size)
            val sampleCount = safeLen / 2
            if (sampleCount == 0) return 0.0 to 0
            var sumSq = 0.0
            var peak = 0
            for (i in 0 until sampleCount) {
                val base = i * 2
                val lo = pcm[base].toInt() and 0xFF
                val hi = pcm[base + 1].toInt()
                val sample = ((hi shl 8) or lo).toShort().toInt()
                val mag = abs(sample)
                if (mag > peak) peak = mag
                sumSq += sample.toDouble() * sample.toDouble()
            }
            return sqrt(sumSq / sampleCount.toDouble()) to peak
        }

        /** Duplicates mono signed 16-bit LE frames into stereo interleaved L/R PCM16 LE. */
        fun upmixMonoPcm16ToStereo(mono: ByteArray): ByteArray {
            val sampleCount = mono.size / 2
            val out = ByteArray(sampleCount * 4)
            for (i in 0 until sampleCount) {
                val lo = mono[i * 2]
                val hi = mono[i * 2 + 1]
                val base = i * 4
                out[base] = lo
                out[base + 1] = hi
                out[base + 2] = lo
                out[base + 3] = hi
            }
            return out
        }
    }
}
