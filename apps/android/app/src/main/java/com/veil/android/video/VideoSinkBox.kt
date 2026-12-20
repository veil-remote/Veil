package com.veil.android.video

/**
 * Thread-safe pre-attach GOP cache holding the latest HEVC keyframe plus up to [MAX_DELTA_FRAMES]
 * subsequent P-frames so mounting/recovering a `Surface` renders instantly without waiting for an RTT IDR.
 */
class VideoSinkBox(private val maxDeltaFrames: Int = MAX_DELTA_FRAMES) {
    data class CachedAccessUnit(
        val annexB: ByteArray,
        val isKeyframe: Boolean,
        val sentAtUs: ULong,
        val hasParameterSets: Boolean,
    )

    private var cachedGop = ArrayDeque<CachedAccessUnit>()
    private var lastRecordedAtMs: Long = 0L

    @Synchronized
    fun record(unit: CachedAccessUnit, nowMs: Long = System.nanoTime() / 1_000_000L) {
        if (unit.isKeyframe) {
            cachedGop.clear()
            cachedGop.addLast(unit)
            lastRecordedAtMs = nowMs
        } else if (cachedGop.isNotEmpty() && cachedGop.size <= maxDeltaFrames) {
            cachedGop.addLast(unit)
            lastRecordedAtMs = nowMs
        }
    }

    @Synchronized
    fun isStale(maxAgeMs: Long = 500L, nowMs: Long = System.nanoTime() / 1_000_000L): Boolean =
        cachedGop.isEmpty() || (nowMs - lastRecordedAtMs > maxAgeMs)

    @Synchronized
    fun drainForAttach(): List<CachedAccessUnit> = cachedGop.toList()

    @Synchronized
    fun clear() {
        cachedGop.clear()
        lastRecordedAtMs = 0L
    }

    companion object {
        const val MAX_DELTA_FRAMES = 60
    }
}
