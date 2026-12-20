package com.veil.android

import com.veil.android.audio.VeilAudioPlayer
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioProfile
import com.veil.protocol.AudioStreamConfig
import com.veil.protocol.AudioWireCodec
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class VeilAudioPlayerLogicTest {
    private fun config(gen: UByte = 1u, muteHost: Boolean = true) = AudioStreamConfig(
        profile = AudioProfile.PCM_LOSSLESS,
        codec = AudioWireCodec.PCM_INT16_LE,
        sampleRate = 48_000,
        channels = 2,
        frameDurationMs = 20,
        bitrate = 1_536_000,
        primingFrames = 0,
        generation = gen,
        deliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
        muteHostAudio = muteHost,
    )

    @Test
    fun `metadata-only hot toggle requires active running AudioTrack`() {
        val c1 = config(gen = 1u, muteHost = true)
        val c2 = config(gen = 1u, muteHost = false)

        // Actively playing with live track -> true (0ms hot toggle)
        assertTrue(VeilAudioPlayer.isMetadataOnlyHotToggle(c1, c2, isRunning = true, hasTrack = true))

        // Regression test for Douyin reconnect silence:
        // After disconnect/stop, even identical generation=1 MUST NOT be skipped!
        assertFalse(VeilAudioPlayer.isMetadataOnlyHotToggle(c1, c1, isRunning = false, hasTrack = false))
        assertFalse(VeilAudioPlayer.isMetadataOnlyHotToggle(c1, c1, isRunning = true, hasTrack = false))
        assertFalse(VeilAudioPlayer.isMetadataOnlyHotToggle(null, c1, isRunning = true, hasTrack = true))

        // Different sampleRate / channels / generation -> full reconfigure
        assertFalse(VeilAudioPlayer.isMetadataOnlyHotToggle(c1, c1.copy(sampleRate = 44_100), isRunning = true, hasTrack = true))
        assertFalse(VeilAudioPlayer.isMetadataOnlyHotToggle(c1, c1.copy(channels = 1), isRunning = true, hasTrack = true))
        assertFalse(VeilAudioPlayer.isMetadataOnlyHotToggle(c1, config(gen = 2u), isRunning = true, hasTrack = true))
    }

    @Test
    fun `measurePcm16Amplitude accurately distinguishes silence from tone`() {
        val silence = ByteArray(1920)
        val (sRms, sPeak) = VeilAudioPlayer.measurePcm16Amplitude(silence)
        assertEquals(0.0, sRms, 1e-9)
        assertEquals(0, sPeak)

        val tone = ByteArray(8)
        // Samples: 1000, -1000, 1000, -1000
        val samples = shortArrayOf(1000, -1000, 1000, -1000)
        samples.forEachIndexed { idx, s ->
            tone[idx * 2] = (s.toInt() and 0xFF).toByte()
            tone[idx * 2 + 1] = ((s.toInt() ushr 8) and 0xFF).toByte()
        }
        val (tRms, tPeak) = VeilAudioPlayer.measurePcm16Amplitude(tone)
        assertEquals(1000.0, tRms, 1e-6)
        assertEquals(1000, tPeak)
    }

    @Test
    fun `upmixMonoPcm16ToStereo duplicates each sample to L and R`() {
        val mono = byteArrayOf(0x34, 0x12, 0x78, 0x56)
        val stereo = VeilAudioPlayer.upmixMonoPcm16ToStereo(mono)
        assertEquals(8, stereo.size)
        assertTrue(stereo.contentEquals(byteArrayOf(0x34, 0x12, 0x34, 0x12, 0x78, 0x56, 0x78, 0x56)))
    }
}
