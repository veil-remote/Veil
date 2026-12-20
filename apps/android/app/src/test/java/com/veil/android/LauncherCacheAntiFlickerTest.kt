package com.veil.android

import com.veil.android.storage.LauncherAssetCache
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.File
import java.nio.file.Files

class LauncherCacheAntiFlickerTest {
    @Test
    fun `bright light-mode Finder thumbnail passes blank filter while pure white fails`() {
        val pureWhite = IntArray(24 * 24) { 0xFFFFFFFF.toInt() }
        assertTrue(LauncherAssetCache.isDegenerateBlankRgba24(pureWhite))

        // Mostly white Finder window with light toolbar / subtle sidebar & icon rows (~88% white, stdDev > 6)
        val finderLight = IntArray(24 * 24) { idx ->
            val y = idx / 24
            val x = idx % 24
            when {
                x < 6 -> 0xFFECEEF1.toInt()
                y < 6 -> 0xFFF2F2F4.toInt()
                y == 10 && x in 8..16 -> 0xFF0A84FF.toInt()
                y == 14 && x in 8..15 -> 0xFFD0D4DA.toInt()
                else -> 0xFFFFFFFF.toInt()
            }
        }
        assertFalse(LauncherAssetCache.isDegenerateBlankRgba24(finderLight))
    }

    @Test
    fun `pruneThumbnails does not bump assetVersion when nothing is pruned`() {
        val tmpDir: File = Files.createTempDirectory("veil-cache-test").toFile()
        try {
            val cache = LauncherAssetCache(tmpDir, coalesceMs = 0L)
            val before = cache.assetVersion.value
            cache.pruneThumbnails("host1", setOf(1u, 2u))
            assertEquals(before, cache.assetVersion.value)

            // Create a stale thumbnail file -> prune deletes it and bumps version once
            val thumbDir = File(tmpDir, "host1/thumbnails").apply { mkdirs() }
            File(thumbDir, "99.jpg").writeBytes(byteArrayOf(1, 2, 3))
            cache.pruneThumbnails("host1", setOf(1u, 2u))
            assertEquals(before + 1L, cache.assetVersion.value)

        // Second identical prune removes nothing -> version stays constant
        cache.pruneThumbnails("host1", setOf(1u, 2u))
        assertEquals(before + 1L, cache.assetVersion.value)
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    @Test
    fun `48x48 full-frame blank detector keeps light Finder window with white center and rejects pure white or transparent`() {
        val pureWhite = IntArray(48 * 48) { 0xFFFFFFFF.toInt() }
        assertTrue(LauncherAssetCache.isDegenerateBlankRgba(pureWhite, 48, 48))

        val fullyTransparent = IntArray(48 * 48) { 0x00FFFFFF }
        assertTrue(LauncherAssetCache.isDegenerateBlankRgba(fullyTransparent, 48, 48))

        // Simulate real K80 Finder window 85.jpg: bright white center body with subtle gray sidebar & toolbar edges
        val lightFinder = IntArray(48 * 48) { idx ->
            val y = idx / 48
            val x = idx % 48
            when {
                x < 9 -> 0xFFECEEF1.toInt() // subtle light-gray sidebar
                y < 4 -> 0xFFF2F2F4.toInt() // light toolbar
                y == 6 && x in 12..18 -> 0xFF1F6FEB.toInt() // small blue network icon
                y == 8 && x in 12..14 -> 0xFF555555.toInt() // small HDD icon
                y % 4 == 0 && x >= 10 -> 0xFFF5F5F7.toInt() // zebra stripe rows
                else -> 0xFFFFFFFF.toInt()
            }
        }
        assertFalse(LauncherAssetCache.isDegenerateBlankRgba(lightFinder, 48, 48))
    }

    @Test
    fun `hasCachedThumbnail detects on-disk thumbnail and clearMissingThumbKeys resets retry cache`() {
        val tmpDir: File = Files.createTempDirectory("veil-cache-has").toFile()
        try {
            val cache = LauncherAssetCache(tmpDir, coalesceMs = 0L)
            assertFalse(cache.hasCachedThumbnail("hostA", 85u))
            val thumbDir = File(tmpDir, "hosta/thumbnails").apply { mkdirs() }
            File(thumbDir, "85.jpg").writeBytes(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte()))
            assertTrue(cache.hasCachedThumbnail("hostA", 85u))
            cache.clearMissingThumbKeys("hostA")
            assertTrue(cache.formatThumbStats("hostA", listOf(85u, 104u)).contains("totalWindows=2 hostHasThumb=1"))
        } finally {
            tmpDir.deleteRecursively()
        }
    }
}
