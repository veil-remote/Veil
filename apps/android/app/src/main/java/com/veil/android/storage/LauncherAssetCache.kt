package com.veil.android.storage

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Log
import android.util.LruCache
import com.veil.protocol.DockApp
import com.veil.protocol.LauncherApp
import com.veil.protocol.LauncherContents
import com.veil.protocol.LauncherWindow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Two-tier (memory [LruCache] + per-`hostKey` disk cache) async cache for Mac app icons and window thumbnails.
 *
 * - Icons: 300 entries / 32 MiB memory budget, downsampled to `maxPx = 160`
 * - Thumbnails: 120 entries / 32 MiB memory budget, decoded as `RGB_565` & scaled to `maxPx = 360`
 * - Host previews: 8 entries persisted as `host_preview.jpg` for smooth host-card <-> session transitions
 * - Dedicated off-main decode gates: `Semaphore(4)` each for icons and thumbnails so icons never starve thumbnails
 * - Rejects only truly blank/solid-white/transparent thumbnails via a 48x48 full-frame luminance-variance filter.
 */
class LauncherAssetCache(
    cacheRootDir: File,
    private val coalesceMs: Long = DEFAULT_COALESCE_MS,
) {
    constructor(context: Context) : this(File(context.cacheDir, "VeilLauncherCache"))

    private val rootDir = cacheRootDir
    private val coalesceScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val iconDecodeGate = Semaphore(MAX_CONCURRENT_DECODES)
    private val thumbDecodeGate = Semaphore(MAX_CONCURRENT_DECODES)
    private val rawIconBytes = ConcurrentHashMap<String, ByteArray>()
    private val rawThumbBytes = ConcurrentHashMap<String, ByteArray>()
    private val rejectedThumbIds = ConcurrentHashMap.newKeySet<String>()
    private val inFlightIconLoads = ConcurrentHashMap.newKeySet<String>()
    private val inFlightThumbLoads = ConcurrentHashMap.newKeySet<String>()
    private val inFlightHostPreviewLoads = ConcurrentHashMap.newKeySet<String>()
    private val missingIconKeys = ConcurrentHashMap.newKeySet<String>()
    private val missingThumbKeys = ConcurrentHashMap.newKeySet<String>()
    private val versionBumpPending = AtomicBoolean(false)

    // Telemetry counters for end-to-end thumbnail verification (`VeilThumbs`)
    private val receivedThumbBlobs = AtomicInteger(0)
    private val decodedThumbOk = AtomicInteger(0)
    private val rejectedThumbDegenerate = AtomicInteger(0)
    private val decodeThumbFailed = AtomicInteger(0)

    private val _assetVersion = MutableStateFlow(0L)
    val assetVersion: StateFlow<Long> = _assetVersion.asStateFlow()

    fun resetThumbStats() {
        receivedThumbBlobs.set(0)
        decodedThumbOk.set(0)
        rejectedThumbDegenerate.set(0)
        decodeThumbFailed.set(0)
    }

    fun formatThumbStats(hostKey: String, windowIds: List<UInt>): String {
        val safeHost = sanitizeHostKey(hostKey)
        val diskDir = thumbsDir(safeHost)
        var onDiskCount = 0
        var inMemoryCount = 0
        for (id in windowIds) {
            val key = "$safeHost|$id"
            if (thumbnailBitmaps.get(key) != null) inMemoryCount++
            if (rawThumbBytes.containsKey(key) || File(diskDir, "$id.jpg").exists()) onDiskCount++
        }
        return "totalWindows=${windowIds.size} hostHasThumb=$onDiskCount " +
            "receivedBlobs=${receivedThumbBlobs.get()} decodedOk=${decodedThumbOk.get()} " +
            "rejectedDegenerate=${rejectedThumbDegenerate.get()} decodeFailed=${decodeThumbFailed.get()} " +
            "inMemory=$inMemoryCount"
    }

    fun clearMissingThumbKeys(hostKey: String) {
        val prefix = "${sanitizeHostKey(hostKey)}|"
        missingThumbKeys.removeIf { it.startsWith(prefix) }
    }

    fun isThumbnailRejected(hostKey: String, windowId: UInt): Boolean {
        if (hostKey.isBlank()) return false
        return "${sanitizeHostKey(hostKey)}|$windowId" in rejectedThumbIds
    }

    fun hasCachedThumbnail(hostKey: String, windowId: UInt): Boolean {
        if (hostKey.isBlank()) return false
        val safeHost = sanitizeHostKey(hostKey)
        val key = "$safeHost|$windowId"
        if (key in rejectedThumbIds) return false
        if (thumbnailBitmaps.get(key) != null || rawThumbBytes.containsKey(key)) return true
        return File(thumbsDir(safeHost), "$windowId.jpg").exists()
    }

    private fun bumpAssetVersion() {
        if (coalesceMs <= 0L) {
            _assetVersion.value = _assetVersion.value + 1L
            return
        }
        if (versionBumpPending.compareAndSet(false, true)) {
            coalesceScope.launch {
                delay(coalesceMs)
                versionBumpPending.set(false)
                _assetVersion.value = _assetVersion.value + 1L
            }
        }
    }

    private fun scheduleVersionBump(scope: CoroutineScope?) {
        bumpAssetVersion()
    }

    fun requestIconDecode(hostKey: String, path: String, scope: CoroutineScope) {
        if (hostKey.isBlank() || path.isEmpty()) return
        val safeHost = sanitizeHostKey(hostKey)
        val key = "$safeHost|$path"
        if (iconBitmaps.get(key) != null || key in missingIconKeys) return
        if (!inFlightIconLoads.add(key)) return
        scope.launch(Dispatchers.IO) {
            try {
                val loaded = getIconBitmap(hostKey, path)
                if (loaded == null) {
                    missingIconKeys.add(key)
                } else {
                    scheduleVersionBump(scope)
                }
            } finally {
                inFlightIconLoads.remove(key)
            }
        }
    }

    fun requestThumbnailDecode(hostKey: String, windowId: UInt, scope: CoroutineScope) {
        if (hostKey.isBlank()) return
        val safeHost = sanitizeHostKey(hostKey)
        val key = "$safeHost|$windowId"
        if (thumbnailBitmaps.get(key) != null || key in rejectedThumbIds || key in missingThumbKeys) return
        if (!inFlightThumbLoads.add(key)) return
        scope.launch(Dispatchers.IO) {
            try {
                val loaded = getThumbnailBitmap(hostKey, windowId)
                if (loaded == null) {
                    missingThumbKeys.add(key)
                } else {
                    scheduleVersionBump(scope)
                }
            } finally {
                inFlightThumbLoads.remove(key)
            }
        }
    }

    fun getMemoryIconBitmap(hostKey: String, path: String): Bitmap? {
        if (hostKey.isBlank() || path.isEmpty()) return null
        return iconBitmaps.get("${sanitizeHostKey(hostKey)}|$path")
    }

    fun getMemoryThumbnailBitmap(hostKey: String, windowId: UInt): Bitmap? {
        if (hostKey.isBlank()) return null
        val key = "${sanitizeHostKey(hostKey)}|$windowId"
        if (key in rejectedThumbIds) return null
        return thumbnailBitmaps.get(key)
    }

    fun getMemoryHostPreviewBitmap(hostKey: String): Bitmap? {
        if (hostKey.isBlank()) return null
        return hostPreviewBitmaps.get(sanitizeHostKey(hostKey))
    }

    fun requestHostPreviewDecode(hostKey: String, scope: CoroutineScope) {
        if (hostKey.isBlank()) return
        val safeHost = sanitizeHostKey(hostKey)
        if (hostPreviewBitmaps.get(safeHost) != null) return
        if (!inFlightHostPreviewLoads.add(safeHost)) return
        scope.launch(Dispatchers.IO) {
            try {
                val primaryFile = File(hostDir(safeHost), HOST_PREVIEW_FILE)
                val file = if (primaryFile.exists()) {
                    primaryFile
                } else {
                    thumbsDir(safeHost).listFiles()?.firstOrNull {
                        it.isFile && it.extension.equals("jpg", ignoreCase = true)
                    }
                } ?: return@launch
                val bytes = runCatching { file.readBytes() }.getOrNull() ?: return@launch
                val bitmap = thumbDecodeGate.withPermit {
                    decodeSampledBitmap(bytes, HOST_PREVIEW_MAX_PX, preferRgb565 = true)
                }
                if (bitmap != null) {
                    hostPreviewBitmaps.put(safeHost, bitmap)
                    bumpAssetVersion()
                }
            } finally {
                inFlightHostPreviewLoads.remove(safeHost)
            }
        }
    }

    suspend fun storeHostPreview(hostKey: String, bitmap: Bitmap) = withContext(Dispatchers.IO) {
        if (hostKey.isBlank() || bitmap.isRecycled || bitmap.width <= 0 || bitmap.height <= 0) return@withContext
        val safeHost = sanitizeHostKey(hostKey)
        hostPreviewBitmaps.put(safeHost, bitmap)
        bumpAssetVersion()
        val dir = hostDir(safeHost).apply { mkdirs() }
        val baos = ByteArrayOutputStream()
        val ok = runCatching { bitmap.compress(Bitmap.CompressFormat.JPEG, 82, baos) }.getOrDefault(false)
        if (ok && baos.size() > 0) {
            writeAtomically(File(dir, HOST_PREVIEW_FILE), baos.toByteArray())
        }
    }

    suspend fun storeHostPreviewBytes(hostKey: String, jpeg: ByteArray) = withContext(Dispatchers.IO) {
        if (hostKey.isBlank() || jpeg.isEmpty()) return@withContext
        val safeHost = sanitizeHostKey(hostKey)
        val dir = hostDir(safeHost).apply { mkdirs() }
        writeAtomically(File(dir, HOST_PREVIEW_FILE), jpeg)
        thumbDecodeGate.withPermit {
            decodeSampledBitmap(jpeg, HOST_PREVIEW_MAX_PX, preferRgb565 = true)?.let { bitmap ->
                hostPreviewBitmaps.put(safeHost, bitmap)
                bumpAssetVersion()
            }
        }
    }

    suspend fun warmWindowThumbnails(hostKey: String, windowIds: List<UInt>): Int = withContext(Dispatchers.IO) {
        if (hostKey.isBlank() || windowIds.isEmpty()) return@withContext 0
        val loadedCount = AtomicInteger(0)
        coroutineScope {
            windowIds.distinct().map { id ->
                async {
                    val safeHost = sanitizeHostKey(hostKey)
                    val key = "$safeHost|$id"
                    if (thumbnailBitmaps.get(key) != null || key in rejectedThumbIds) return@async
                    if (getThumbnailBitmap(hostKey, id) != null) {
                        loadedCount.incrementAndGet()
                    }
                }
            }.awaitAll()
        }
        val count = loadedCount.get()
        if (count > 0) {
            bumpAssetVersion()
        }
        count
    }

    suspend fun preloadHostAssets(hostKey: String) = withContext(Dispatchers.IO) {
        if (hostKey.isBlank()) return@withContext
        val safeHost = sanitizeHostKey(hostKey)
        val previewFile = File(hostDir(safeHost), HOST_PREVIEW_FILE)
        if (hostPreviewBitmaps.get(safeHost) == null && previewFile.exists()) {
            val bytes = runCatching { previewFile.readBytes() }.getOrNull()
            if (bytes != null) {
                thumbDecodeGate.withPermit {
                    decodeSampledBitmap(bytes, HOST_PREVIEW_MAX_PX, preferRgb565 = true)?.let { bmp ->
                        hostPreviewBitmaps.put(safeHost, bmp)
                        bumpAssetVersion()
                    }
                }
            }
        }
        val cachedLauncher = loadCachedLauncher(hostKey) ?: return@withContext
        val warmed = warmWindowThumbnails(hostKey, cachedLauncher.windows.map { it.id })
        Log.i(THUMBS_TAG, "preloadHostAssets ${formatThumbStats(hostKey, cachedLauncher.windows.map { it.id })} warmed=$warmed")
    }

    private val hostPreviewBitmaps = object : LruCache<String, Bitmap>(HOST_PREVIEW_COUNT_LIMIT) {}

    private val iconBitmaps = object : LruCache<String, Bitmap>(ICON_MEMORY_BYTES) {
        override fun sizeOf(key: String, value: Bitmap): Int = max(1, value.allocationByteCount)
    }

    private val iconCountGuard = object : LruCache<String, Boolean>(ICON_COUNT_LIMIT) {
        override fun entryRemoved(evicted: Boolean, key: String, oldValue: Boolean, newValue: Boolean?) {
            if (evicted) iconBitmaps.remove(key)
        }
    }

    private val thumbnailBitmaps = object : LruCache<String, Bitmap>(THUMB_MEMORY_BYTES) {
        override fun sizeOf(key: String, value: Bitmap): Int = max(1, value.allocationByteCount)
    }

    private val thumbnailCountGuard = object : LruCache<String, Boolean>(THUMB_COUNT_LIMIT) {
        override fun entryRemoved(evicted: Boolean, key: String, oldValue: Boolean, newValue: Boolean?) {
            if (evicted) thumbnailBitmaps.remove(key)
        }
    }

    fun cachedIconPaths(hostKey: String): List<String> {
        val safeHost = sanitizeHostKey(hostKey)
        val indexFile = File(hostDir(safeHost), ICON_INDEX_FILE)
        val paths = LinkedHashSet<String>()
        val prefix = "$safeHost|"
        rawIconBytes.keys.forEach { key ->
            if (key.startsWith(prefix)) paths.add(key.removePrefix(prefix))
        }
        if (indexFile.exists()) {
            val map = runCatching { JSONObject(indexFile.readText(Charsets.UTF_8)) }.getOrNull()
            if (map != null) {
                val keys = map.keys()
                while (keys.hasNext()) {
                    val path = keys.next()
                    val fileName = map.optString(path)
                    if (fileName.isNotEmpty() && File(iconsDir(safeHost), fileName).exists()) {
                        paths.add(path)
                    }
                }
            }
        }
        return paths.toList()
    }

    suspend fun storeLauncher(hostKey: String, contents: LauncherContents) = withContext(Dispatchers.IO) {
        if (hostKey.isBlank()) return@withContext
        val safeHost = sanitizeHostKey(hostKey)
        val dir = hostDir(safeHost).apply { mkdirs() }
        val file = File(dir, LAUNCHER_FILE)
        writeAtomically(file, encodeLauncher(contents).toByteArray(Charsets.UTF_8))
    }

    suspend fun loadCachedLauncher(hostKey: String): LauncherContents? = withContext(Dispatchers.IO) {
        if (hostKey.isBlank()) return@withContext null
        val file = File(hostDir(sanitizeHostKey(hostKey)), LAUNCHER_FILE)
        if (!file.exists()) return@withContext null
        runCatching { decodeLauncher(file.readText(Charsets.UTF_8)) }.getOrNull()
    }

    suspend fun storeIconPng(hostKey: String, path: String, png: ByteArray) = withContext(Dispatchers.IO) {
        if (hostKey.isBlank() || path.isEmpty() || png.isEmpty()) return@withContext
        val safeHost = sanitizeHostKey(hostKey)
        val key = "$safeHost|$path"
        if (rawIconBytes[key]?.contentEquals(png) == true && iconBitmaps.get(key) != null) {
            return@withContext
        }
        rawIconBytes[key] = png
        missingIconKeys.remove(key)
        val fileName = iconFileName(path)
        val dir = iconsDir(safeHost).apply { mkdirs() }
        writeAtomically(File(dir, fileName), png)
        updateIconIndex(safeHost, path, fileName)
        iconDecodeGate.withPermit {
            decodeSampledBitmap(png, ICON_MAX_PX, preferRgb565 = false)?.let { bitmap ->
                iconBitmaps.put(key, bitmap)
                iconCountGuard.put(key, true)
                bumpAssetVersion()
            }
        }
    }

    suspend fun getIconBitmap(hostKey: String, path: String): Bitmap? = withContext(Dispatchers.IO) {
        if (hostKey.isBlank() || path.isEmpty()) return@withContext null
        val safeHost = sanitizeHostKey(hostKey)
        val key = "$safeHost|$path"
        iconBitmaps.get(key)?.let { return@withContext it }
        val bytes = rawIconBytes[key] ?: File(iconsDir(safeHost), iconFileName(path))
            .takeIf { it.exists() }
            ?.readBytes()
            ?.also { rawIconBytes[key] = it }
            ?: return@withContext null
        iconDecodeGate.withPermit {
            decodeSampledBitmap(bytes, ICON_MAX_PX, preferRgb565 = false)?.also { bitmap ->
                iconBitmaps.put(key, bitmap)
                iconCountGuard.put(key, true)
            }
        }
    }

    suspend fun storeWindowThumbnail(hostKey: String, windowId: UInt, jpeg: ByteArray) =
        withContext(Dispatchers.IO) {
            if (hostKey.isBlank() || jpeg.isEmpty()) return@withContext
            receivedThumbBlobs.incrementAndGet()
            val safeHost = sanitizeHostKey(hostKey)
            val key = "$safeHost|$windowId"
            if (rawThumbBytes[key]?.contentEquals(jpeg) == true && thumbnailBitmaps.get(key) != null) {
                return@withContext
            }
            val existingValid = thumbnailBitmaps.get(key)
            val dir = thumbsDir(safeHost).apply { mkdirs() }
            thumbDecodeGate.withPermit {
                val bitmap = decodeSampledBitmap(jpeg, THUMB_MAX_PX, preferRgb565 = true)
                if (bitmap == null) {
                    decodeThumbFailed.incrementAndGet()
                    return@withPermit
                }
                if (isDegenerateBlankThumbnail(bitmap)) {
                    rejectedThumbDegenerate.incrementAndGet()
                    bitmap.recycle()
                    if (existingValid != null) {
                        // Preserve existing valid thumbnail instead of flashing Finder cards blank!
                        return@withPermit
                    }
                    rejectedThumbIds.add(key)
                    return@withPermit
                }
                decodedThumbOk.incrementAndGet()
                rawThumbBytes[key] = jpeg
                rejectedThumbIds.remove(key)
                missingThumbKeys.remove(key)
                writeAtomically(File(dir, "$windowId.jpg"), jpeg)
                thumbnailBitmaps.put(key, bitmap)
                thumbnailCountGuard.put(key, true)
                bumpAssetVersion()
            }
        }

    suspend fun getThumbnailBitmap(hostKey: String, windowId: UInt): Bitmap? =
        withContext(Dispatchers.IO) {
            if (hostKey.isBlank()) return@withContext null
            val safeHost = sanitizeHostKey(hostKey)
            val key = "$safeHost|$windowId"
            if (key in rejectedThumbIds) return@withContext null
            thumbnailBitmaps.get(key)?.let { return@withContext it }
            val bytes = rawThumbBytes[key] ?: File(thumbsDir(safeHost), "$windowId.jpg")
                .takeIf { it.exists() }
                ?.readBytes()
                ?.also { rawThumbBytes[key] = it }
                ?: return@withContext null
            thumbDecodeGate.withPermit {
                thumbnailBitmaps.get(key)?.let { return@withPermit it }
                val bitmap = decodeSampledBitmap(bytes, THUMB_MAX_PX, preferRgb565 = true)
                if (bitmap == null) {
                    decodeThumbFailed.incrementAndGet()
                    return@withPermit null
                }
                if (isDegenerateBlankThumbnail(bitmap)) {
                    rejectedThumbDegenerate.incrementAndGet()
                    rejectedThumbIds.add(key)
                    bitmap.recycle()
                    null
                } else {
                    decodedThumbOk.incrementAndGet()
                    missingThumbKeys.remove(key)
                    thumbnailBitmaps.put(key, bitmap)
                    thumbnailCountGuard.put(key, true)
                    bitmap
                }
            }
        }

    fun pruneThumbnails(hostKey: String, activeWindowIds: Set<UInt>) {
        val safeHost = sanitizeHostKey(hostKey)
        val prefix = "$safeHost|"
        val activeKeys = activeWindowIds.mapTo(HashSet()) { "$prefix$it" }
        var removedAny = false
        rawThumbBytes.keys.filter { it.startsWith(prefix) && it !in activeKeys }.forEach { staleKey ->
            rawThumbBytes.remove(staleKey)
            rejectedThumbIds.remove(staleKey)
            thumbnailBitmaps.remove(staleKey)
            thumbnailCountGuard.remove(staleKey)
            removedAny = true
        }
        val dir = thumbsDir(safeHost)
        if (dir.exists()) {
            dir.listFiles()?.forEach { file ->
                val id = file.nameWithoutExtension.toUIntOrNull()
                if (id == null || id !in activeWindowIds) {
                    if (file.delete()) {
                        removedAny = true
                    }
                }
            }
        }
        if (removedAny) {
            bumpAssetVersion()
        }
    }

    fun clearMemoryCache() {
        rawIconBytes.clear()
        rawThumbBytes.clear()
        rejectedThumbIds.clear()
        inFlightIconLoads.clear()
        inFlightThumbLoads.clear()
        inFlightHostPreviewLoads.clear()
        missingIconKeys.clear()
        missingThumbKeys.clear()
        iconBitmaps.evictAll()
        iconCountGuard.evictAll()
        thumbnailBitmaps.evictAll()
        thumbnailCountGuard.evictAll()
        hostPreviewBitmaps.evictAll()
    }

    private fun hostDir(safeHost: String): File = File(rootDir, safeHost)
    private fun iconsDir(safeHost: String): File = File(hostDir(safeHost), "icons")
    private fun thumbsDir(safeHost: String): File = File(hostDir(safeHost), "thumbnails")

    @Synchronized
    private fun updateIconIndex(safeHost: String, path: String, fileName: String) {
        val dir = hostDir(safeHost).apply { mkdirs() }
        val indexFile = File(dir, ICON_INDEX_FILE)
        val map = if (indexFile.exists()) {
            runCatching { JSONObject(indexFile.readText(Charsets.UTF_8)) }.getOrElse { JSONObject() }
        } else {
            JSONObject()
        }
        map.put(path, fileName)
        writeAtomically(indexFile, map.toString().toByteArray(Charsets.UTF_8))
    }

    private fun decodeSampledBitmap(
        bytes: ByteArray,
        maxPx: Int,
        preferRgb565: Boolean = false,
    ): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val largest = max(bounds.outWidth, bounds.outHeight)
        if (largest <= 0) return null
        var sample = 1
        while (largest / (sample * 2) >= maxPx) {
            sample *= 2
        }
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = if (preferRgb565) Bitmap.Config.RGB_565 else Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) ?: return null
        val decodedLargest = max(decoded.width, decoded.height)
        if (decodedLargest <= maxPx || maxPx <= 0) return decoded
        val scale = maxPx.toFloat() / decodedLargest.toFloat()
        val targetW = max(1, (decoded.width * scale).roundToInt())
        val targetH = max(1, (decoded.height * scale).roundToInt())
        val scaled = Bitmap.createScaledBitmap(decoded, targetW, targetH, true)
        if (scaled !== decoded) decoded.recycle()
        return scaled
    }

    private fun writeAtomically(target: File, bytes: ByteArray) {
        target.parentFile?.mkdirs()
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeBytes(bytes)
        if (!tmp.renameTo(target)) {
            target.writeBytes(bytes)
            tmp.delete()
        }
    }

    companion object {
        const val ICON_COUNT_LIMIT = 300
        const val ICON_MEMORY_BYTES = 32 * 1024 * 1024
        const val THUMB_COUNT_LIMIT = 120
        const val THUMB_MEMORY_BYTES = 32 * 1024 * 1024
        const val HOST_PREVIEW_COUNT_LIMIT = 8
        const val ICON_MAX_PX = 160
        const val THUMB_MAX_PX = 360
        const val HOST_PREVIEW_MAX_PX = 720
        const val MAX_CONCURRENT_DECODES = 4
        const val DEFAULT_COALESCE_MS = 80L

        private const val THUMBS_TAG = "VeilThumbs"
        private const val LAUNCHER_FILE = "launcher.json"
        private const val ICON_INDEX_FILE = "icons_index.json"
        private const val HOST_PREVIEW_FILE = "host_preview.jpg"

        fun sanitizeHostKey(hostKey: String): String =
            hostKey.trim().lowercase().replace(Regex("[^a-z0-9_-]"), "_").ifEmpty { "default" }

        private fun iconFileName(path: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(path.toByteArray(Charsets.UTF_8))
            return digest.joinToString("") { "%02x".format(it) } + ".png"
        }

        /**
         * Scales to 48x48 and checks the FULL frame's BT.709 luminance variance + dynamic span so
         * real light-mode macOS Finder windows (with subtle sidebars/toolbars) are never misclassified
         * as degenerate blank frames.
         */
        fun isDegenerateBlankThumbnail(bitmap: Bitmap): Boolean {
            val scaled = Bitmap.createScaledBitmap(bitmap, 48, 48, true)
            val pixels = IntArray(48 * 48)
            scaled.getPixels(pixels, 0, 48, 0, 0, 48, 48)
            if (scaled !== bitmap) scaled.recycle()
            return isDegenerateBlankRgba(pixels, 48, 48)
        }

        /** Pure-JVM full-frame blank detector operating on a `width x height` ARGB pixel array. */
        fun isDegenerateBlankRgba(argb: IntArray, width: Int, height: Int): Boolean {
            if (width <= 0 || height <= 0 || argb.size != width * height) return false
            var sumLum = 0.0
            var sumSqLum = 0.0
            var minLum = 255.0
            var maxLum = 0.0
            var nearWhiteCount = 0
            var opaqueCount = 0

            for (y in 0 until height) {
                for (x in 0 until width) {
                    val pixel = argb[y * width + x]
                    val alpha = (pixel ushr 24) and 0xFF
                    if (alpha < 16) continue
                    val r = ((pixel ushr 16) and 0xFF).toDouble()
                    val g = ((pixel ushr 8) and 0xFF).toDouble()
                    val b = (pixel and 0xFF).toDouble()
                    val lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    sumLum += lum
                    sumSqLum += lum * lum
                    if (lum < minLum) minLum = lum
                    if (lum > maxLum) maxLum = lum
                    opaqueCount++
                    if (r >= 242.0 && g >= 242.0 && b >= 242.0) {
                        nearWhiteCount++
                    }
                }
            }
            if (opaqueCount == 0) return true
            val n = opaqueCount.toDouble()
            val mean = sumLum / n
            val variance = max(0.0, (sumSqLum / n) - mean * mean)
            val stdDev = sqrt(variance)
            val whiteRatio = nearWhiteCount.toDouble() / n
            val lumSpan = maxLum - minLum
            return whiteRatio >= 0.992 && stdDev < 2.2 && lumSpan < 14.0
        }

        /** Pure-JVM helper operating on a 24x24 ARGB pixel array (`length == 576`). */
        fun isDegenerateBlankRgba24(argb: IntArray): Boolean {
            if (argb.size != 24 * 24) return false
            var sumLum = 0.0
            var sumSqLum = 0.0
            var nearWhiteCount = 0
            var opaqueCount = 0

            for (y in 4 until 20) {
                for (x in 4 until 20) {
                    val pixel = argb[y * 24 + x]
                    val alpha = (pixel ushr 24) and 0xFF
                    if (alpha < 16) continue
                    val r = ((pixel ushr 16) and 0xFF).toDouble()
                    val g = ((pixel ushr 8) and 0xFF).toDouble()
                    val b = (pixel and 0xFF).toDouble()
                    val lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    sumLum += lum
                    sumSqLum += lum * lum
                    opaqueCount++
                    if (r >= 242.0 && g >= 242.0 && b >= 242.0) {
                        nearWhiteCount++
                    }
                }
            }
            if (opaqueCount == 0) return true
            val n = opaqueCount.toDouble()
            val mean = sumLum / n
            val variance = max(0.0, (sumSqLum / n) - mean * mean)
            val stdDev = sqrt(variance)
            val whiteRatio = nearWhiteCount.toDouble() / n
            return (whiteRatio >= 0.99 && stdDev < 3.5) || (mean > 250.0 && stdDev < 2.5)
        }

        fun encodeLauncher(contents: LauncherContents): String {
            val windows = JSONArray().apply {
                contents.windows.forEach { w ->
                    put(
                        JSONObject()
                            .put("id", w.id.toLong())
                            .put("pid", w.pid)
                            .put("title", w.title)
                            .put("appName", w.appName)
                            .put("appPath", w.appPath ?: JSONObject.NULL)
                            .put("width", w.width)
                            .put("height", w.height),
                    )
                }
            }
            val dock = JSONArray().apply {
                contents.dock.forEach { d ->
                    put(
                        JSONObject()
                            .put("path", d.path)
                            .put("name", d.name)
                            .put("isRunning", d.isRunning)
                            .put("badge", d.badge ?: JSONObject.NULL),
                    )
                }
            }
            val apps = JSONArray().apply {
                contents.apps.forEach { a ->
                    put(
                        JSONObject()
                            .put("path", a.path)
                            .put("name", a.name)
                            .put("fileName", a.fileName),
                    )
                }
            }
            return JSONObject()
                .put("windows", windows)
                .put("dock", dock)
                .put("apps", apps)
                .put("notice", contents.notice ?: JSONObject.NULL)
                .toString()
        }

        fun decodeLauncher(raw: String): LauncherContents {
            val obj = JSONObject(raw)
            val windowsArr = obj.optJSONArray("windows") ?: JSONArray()
            val windows = buildList(windowsArr.length()) {
                for (i in 0 until windowsArr.length()) {
                    val w = windowsArr.getJSONObject(i)
                    add(
                        LauncherWindow(
                            id = w.getLong("id").toUInt(),
                            pid = w.getInt("pid"),
                            title = w.getString("title"),
                            appName = w.getString("appName"),
                            appPath = if (w.isNull("appPath")) null else w.getString("appPath"),
                            width = w.getDouble("width"),
                            height = w.getDouble("height"),
                        ),
                    )
                }
            }
            val dockArr = obj.optJSONArray("dock") ?: JSONArray()
            val dock = buildList(dockArr.length()) {
                for (i in 0 until dockArr.length()) {
                    val d = dockArr.getJSONObject(i)
                    add(
                        DockApp(
                            path = d.getString("path"),
                            name = d.getString("name"),
                            isRunning = d.getBoolean("isRunning"),
                            badge = if (d.isNull("badge")) null else d.getString("badge"),
                        ),
                    )
                }
            }
            val appsArr = obj.optJSONArray("apps") ?: JSONArray()
            val apps = buildList(appsArr.length()) {
                for (i in 0 until appsArr.length()) {
                    val a = appsArr.getJSONObject(i)
                    add(
                        LauncherApp(
                            path = a.getString("path"),
                            name = a.getString("name"),
                            fileName = a.getString("fileName"),
                        ),
                    )
                }
            }
            val notice = if (obj.isNull("notice")) null else obj.optString("notice")
            return LauncherContents(windows, dock, apps, notice)
        }
    }
}
