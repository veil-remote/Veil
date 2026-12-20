package com.veil.android.ui.session

import androidx.compose.runtime.Immutable
import com.veil.android.storage.DisplayPreset
import com.veil.android.storage.VideoScaleMode
import com.veil.protocol.DisplaySize
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Pure geometry helpers mapping device screen bounds, system bars, display cutout, and control
 * rail into the exact usable video canvas viewport and normalized `[0, 1]` pointer coordinates.
 *
 * Mirrors iOS `ViewportInputCoordinateMapper` and `SessionContainerView` safe-area rules so the
 * Host virtual display matches the phone's usable canvas aspect ratio with zero letterboxing.
 */
@Immutable
data class UsableViewport(
    val leftPx: Float,
    val topPx: Float,
    val widthPx: Float,
    val heightPx: Float,
) {
    val rightPx: Float get() = leftPx + widthPx
    val bottomPx: Float get() = topPx + heightPx
    val aspectRatio: Float get() = if (heightPx > 0f) widthPx / heightPx else 16f / 9f
}

@Immutable
data class VideoRectPx(
    val left: Float,
    val top: Float,
    val width: Float,
    val height: Float,
) {
    val right: Float get() = left + width
    val bottom: Float get() = top + height
}

object SessionViewportGeometry {
    /** Portrait bottom dock chrome height matching `SessionChromeBars` (52dp bar + 20dp grabber + 6dp breathing room). */
    const val PORTRAIT_BOTTOM_CHROME_DP = 78f

    /** Landscape phone symmetric side clearance matching iOS rail/cutout safe zone (`44dp` rail + breathing room). */
    const val LANDSCAPE_SIDE_CLEARANCE_DP = 64f

    /** Minimum logical short-side dimension requested from the Mac virtual display for crisp text. */
    const val MIN_LOGICAL_SHORT_SIDE = 720

    /** Target virtual-display pixel scale matching iOS `DisplayPreset.matchScreen` (3x phone, 2x tablet). */
    const val PHONE_TARGET_RETINA_SCALE = 3.0f
    const val TABLET_TARGET_RETINA_SCALE = 2.0f
    const val MAX_PHONE_SHORT_SIDE = 1440
    const val MAX_TABLET_SHORT_SIDE = 1600
    const val MAX_LONG_SIDE = 2560

    /** Computes the usable video canvas rectangle inside [rootWidthPx] x [rootHeightPx]. */
    fun computeUsableViewport(
        rootWidthPx: Float,
        rootHeightPx: Float,
        isLandscape: Boolean,
        isTablet: Boolean,
        density: Float,
        statusBarTopPx: Float = 0f,
        navBarBottomPx: Float = 0f,
        cutoutLeftPx: Float = 0f,
        cutoutRightPx: Float = 0f,
        cutoutTopPx: Float = 0f,
        cutoutBottomPx: Float = 0f,
    ): UsableViewport {
        val safeW = max(1f, rootWidthPx)
        val safeH = max(1f, rootHeightPx)
        val d = max(1f, density)

        if (isLandscape) {
            if (isTablet) {
                val left = cutoutLeftPx
                val right = cutoutRightPx
                val top = cutoutTopPx
                val bottom = cutoutBottomPx
                return UsableViewport(
                    leftPx = left,
                    topPx = top,
                    widthPx = max(1f, safeW - left - right),
                    heightPx = max(1f, safeH - top - bottom),
                )
            }
            // Phone landscape: symmetric side clearance avoids both the punch-hole shortcut column and
            // the trailing action rail while keeping the rendered frame balanced and full-height.
            val minSidePx = LANDSCAPE_SIDE_CLEARANCE_DP * d
            val left = max(minSidePx, cutoutLeftPx + 12f * d)
            val right = max(minSidePx, cutoutRightPx + 12f * d)
            val top = cutoutTopPx
            val bottom = cutoutBottomPx
            return UsableViewport(
                leftPx = left.coerceAtMost(safeW * 0.25f),
                topPx = top.coerceAtMost(safeH * 0.1f),
                widthPx = max(1f, safeW - left.coerceAtMost(safeW * 0.25f) - right.coerceAtMost(safeW * 0.25f)),
                heightPx = max(1f, safeH - top.coerceAtMost(safeH * 0.1f) - bottom.coerceAtMost(safeH * 0.1f)),
            )
        }

        // Portrait: avoid status bar + cutout on top, and navigation bar + floating bottom dock chrome below.
        val top = max(statusBarTopPx, cutoutTopPx)
        val bottom = navBarBottomPx + PORTRAIT_BOTTOM_CHROME_DP * d
        val left = cutoutLeftPx
        val right = cutoutRightPx
        return UsableViewport(
            leftPx = left,
            topPx = top.coerceAtMost(safeH * 0.2f),
            widthPx = max(1f, safeW - left - right),
            heightPx = max(1f, safeH - top.coerceAtMost(safeH * 0.2f) - bottom.coerceAtMost(safeH * 0.3f)),
        )
    }

    /**
     * Converts a usable viewport size in pixels into an even-dimension [DisplaySize] preserving
     * the exact aspect ratio (`>= minShortSide` logical pixels on the shorter edge, clamped to 4K max).
     */
    fun evenProportionalDisplaySize(
        viewportWidthPx: Float,
        viewportHeightPx: Float,
        density: Float = 1f,
        isTablet: Boolean = false,
        minShortSide: Int = MIN_LOGICAL_SHORT_SIDE,
        maxLongSide: Int = MAX_LONG_SIDE,
    ): DisplaySize {
        val safeW = max(1f, viewportWidthPx)
        val safeH = max(1f, viewportHeightPx)
        val d = max(1f, density)
        val aspect = safeW / safeH

        // Align with iOS Retina `matchScreen`: 3x on phones (capped at 1440 short), 2x on tablets (capped at 1600 short).
        val shortPx = min(safeW, safeH)
        val shortDp = shortPx / d
        val retinaScale = if (isTablet) TABLET_TARGET_RETINA_SCALE else PHONE_TARGET_RETINA_SCALE
        val maxShort = (if (isTablet) MAX_TABLET_SHORT_SIDE else MAX_PHONE_SHORT_SIDE).toFloat()
        val targetShort = max(minShortSide.toFloat(), max(shortPx, shortDp * retinaScale)).coerceAtMost(maxShort)

        var w: Float
        var h: Float
        if (aspect >= 1f) {
            h = targetShort
            w = targetShort * aspect
        } else {
            w = targetShort
            h = targetShort / aspect
        }
        val longSide = max(w, h)
        if (longSide > maxLongSide) {
            val scale = maxLongSide / longSide
            w *= scale
            h *= scale
        }
        val evenW = makeEven((w.roundToInt()).coerceAtLeast(320))
        val evenH = makeEven((h.roundToInt()).coerceAtLeast(320))
        return DisplaySize(width = evenW, height = evenH)
    }

    /** Resolves target virtual display dimensions from the selected [DisplayPreset]. */
    fun resolveSessionDisplaySize(
        viewport: UsableViewport,
        density: Float,
        isTablet: Boolean,
        preset: DisplayPreset,
    ): DisplaySize {
        val fixed = preset.fixedSize
        return fixed ?: evenProportionalDisplaySize(
            viewportWidthPx = viewport.widthPx,
            viewportHeightPx = viewport.heightPx,
            density = density,
            isTablet = isTablet,
        )
    }

    /** Computes the rendered video rectangle inside [viewport] obeying [scaleMode] (`ASPECT_FIT` or `ASPECT_FILL`). */
    fun computeVideoRect(
        viewport: UsableViewport,
        videoWidthPx: Int,
        videoHeightPx: Int,
        scaleMode: VideoScaleMode = VideoScaleMode.ASPECT_FIT,
    ): VideoRectPx {
        if (scaleMode == VideoScaleMode.ASPECT_FIT) {
            return fitVideoRect(viewport, videoWidthPx, videoHeightPx)
        }
        if (videoWidthPx <= 0 || videoHeightPx <= 0 || viewport.widthPx <= 0f || viewport.heightPx <= 0f) {
            return VideoRectPx(viewport.leftPx, viewport.topPx, max(1f, viewport.widthPx), max(1f, viewport.heightPx))
        }
        val videoAspect = videoWidthPx.toFloat() / videoHeightPx.toFloat()
        val viewAspect = viewport.widthPx / viewport.heightPx
        val fillW: Float
        val fillH: Float
        if (videoAspect > viewAspect) {
            fillH = viewport.heightPx
            fillW = fillH * videoAspect
        } else {
            fillW = viewport.widthPx
            fillH = fillW / videoAspect
        }
        val left = viewport.leftPx + (viewport.widthPx - fillW) * 0.5f
        val top = viewport.topPx + (viewport.heightPx - fillH) * 0.5f
        return VideoRectPx(left = left, top = top, width = fillW, height = fillH)
    }

    /** Computes the aspect-fitted rendered video rectangle inside [viewport] (zero distortion). */
    fun fitVideoRect(
        viewport: UsableViewport,
        videoWidthPx: Int,
        videoHeightPx: Int,
    ): VideoRectPx {
        if (videoWidthPx <= 0 || videoHeightPx <= 0 || viewport.widthPx <= 0f || viewport.heightPx <= 0f) {
            return VideoRectPx(viewport.leftPx, viewport.topPx, max(1f, viewport.widthPx), max(1f, viewport.heightPx))
        }
        val videoAspect = videoWidthPx.toFloat() / videoHeightPx.toFloat()
        val viewAspect = viewport.widthPx / viewport.heightPx
        val fitW: Float
        val fitH: Float
        if (videoAspect > viewAspect) {
            fitW = viewport.widthPx
            fitH = viewport.widthPx / videoAspect
        } else {
            fitH = viewport.heightPx
            fitW = viewport.heightPx * videoAspect
        }
        val left = viewport.leftPx + (viewport.widthPx - fitW) * 0.5f
        val top = viewport.topPx + (viewport.heightPx - fitH) * 0.5f
        return VideoRectPx(left = left, top = top, width = fitW, height = fitH)
    }

    /** Normalizes a touch point `(touchX, touchY)` in root pixels into `[0, 1]` relative to [videoRect]. */
    fun normalizeTouchToVideo(
        touchX: Float,
        touchY: Float,
        videoRect: VideoRectPx,
    ): Pair<Double, Double> {
        val nx = ((touchX - videoRect.left) / max(1f, videoRect.width)).coerceIn(0f, 1f).toDouble()
        val ny = ((touchY - videoRect.top) / max(1f, videoRect.height)).coerceIn(0f, 1f).toDouble()
        return nx to ny
    }

    /** Guards `resizeDisplay` against tiny inset jitter (`<= 16px` width/height and `< 1%` aspect change). */
    fun isSignificantDisplayChange(
        previous: DisplaySize?,
        next: DisplaySize,
        pixelThreshold: Int = 16,
    ): Boolean {
        if (previous == null) return true
        val dw = abs(previous.width - next.width)
        val dh = abs(previous.height - next.height)
        if (dw > pixelThreshold || dh > pixelThreshold) return true
        val prevAspect = previous.width.toFloat() / max(1, previous.height)
        val nextAspect = next.width.toFloat() / max(1, next.height)
        return abs(prevAspect - nextAspect) > 0.01f
    }

    private fun makeEven(value: Int): Int = if (value % 2 == 0) value else value + 1
}
