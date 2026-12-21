package com.veil.android.ui.shortcuts

import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.veil.android.storage.ShortcutSlot
import kotlin.math.abs

/**
 * Display cutout bounding rect expressed in density-independent pixels (`dp`).
 */
@Immutable
data class CutoutRectDp(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
) {
    val height: Float get() = (bottom - top).coerceAtLeast(0f)
    val centerY: Float get() = (top + bottom) / 2f
}

/**
 * Resolved geometry for Android's Dynamic Island equivalent side floating shortcut slots
 * (blueprint §2.4).
 */
@Immutable
data class SideShortcutGeometry(
    val originX: Dp,
    val diameter: Dp,
    val topOuterY: Dp,
    val topInnerY: Dp,
    val bottomInnerY: Dp,
    val bottomOuterY: Dp,
    val isTrailing: Boolean,
    val laneWidth: Dp,
    val hasCenteredCutout: Boolean,
) {
    fun yForSlot(slot: ShortcutSlot): Dp = when (slot) {
        ShortcutSlot.TOP_OUTER -> topOuterY
        ShortcutSlot.TOP_INNER -> topInnerY
        ShortcutSlot.BOTTOM_INNER -> bottomInnerY
        ShortcutSlot.BOTTOM_OUTER -> bottomOuterY
    }

    /**
     * Orthogonal clearance for the unique right-side session rail so a right-edge cutout
     * (`ROTATION_270`) shifts the rail left without overlapping the cutout or shortcut slots.
     */
    fun trailingRailEndMargin(safeRightInset: Dp): Dp =
        if (isTrailing) maxOf(10.dp, laneWidth + 4.dp) else maxOf(10.dp, safeRightInset + 4.dp)
}

/**
 * Pure layout solver implementing all 4 screen-shape cases from blueprint §2.4:
 * - Portrait or tablet/expanded foldable (`screenH >= 500.dp`): returns `null` (hidden).
 * - Case A: centered left or right side cutout (`|centerY - H/2| <= H * 0.12`).
 * - Case B: off-center corner cutout -> anchors left safe midline and shifts away from cutout + `10.dp`.
 * - Case C: no cutout -> anchors left safe midline with `12.dp` central group gap and `8.dp` inter-slot gap.
 */
fun resolveAndroidShortcutSlots(
    screenW: Dp,
    screenH: Dp,
    cutoutLeftRectDp: CutoutRectDp?,
    cutoutRightRectDp: CutoutRectDp?,
    safeLeftInset: Dp,
    safeRightInset: Dp,
): SideShortcutGeometry? {
    if (screenW <= screenH || screenH >= 500.dp) return null

    val diameter = when {
        screenH < 385.dp -> 38.dp
        screenH < 425.dp -> 40.dp
        else -> 42.dp
    }
    val midY = screenH / 2f
    val interGap = 8.dp
    val edgeGap = 10.dp
    val minEdge = 8.dp
    val maxTop = (screenH - minEdge - diameter).coerceAtLeast(minEdge)

    val centeredLeft = cutoutLeftRectDp?.takeIf {
        abs(it.centerY - midY.value) <= screenH.value * 0.12f
    }
    val centeredRight = cutoutRightRectDp?.takeIf {
        abs(it.centerY - midY.value) <= screenH.value * 0.12f
    }
    val active = centeredLeft ?: centeredRight

    if (active != null) {
        val isTrailing = (centeredLeft == null && centeredRight != null)
        val laneW = maxOf(48.dp, (if (isTrailing) safeRightInset else safeLeftInset) + 6.dp)
        val originX = if (isTrailing) {
            screenW - laneW + (laneW - diameter) / 2f
        } else {
            (laneW - diameter) / 2f
        }
        val centerY = active.centerY.dp
        val effectiveSpan = maxOf(active.height.dp, 56.dp)
        val halfChannel = effectiveSpan / 2f + edgeGap

        val topInnerY = (centerY - halfChannel - diameter).coerceIn(minEdge, maxTop)
        val bottomInnerY = (centerY + halfChannel).coerceIn(minEdge, maxTop)
        val topOuterY = (topInnerY - interGap - diameter).coerceIn(minEdge, maxTop)
        val bottomOuterY = (bottomInnerY + diameter + interGap).coerceIn(minEdge, maxTop)

        return SideShortcutGeometry(
            originX = originX,
            diameter = diameter,
            topOuterY = topOuterY,
            topInnerY = topInnerY,
            bottomInnerY = bottomInnerY,
            bottomOuterY = bottomOuterY,
            isTrailing = isTrailing,
            laneWidth = laneW,
            hasCenteredCutout = true,
        )
    }

    // Case B (off-center corner cutout) & Case C (no cutout): anchor on left safe midline.
    val originX = 12.dp
    val laneW = diameter + 12.dp
    val halfChannel = 6.dp
    var topInnerY = midY - halfChannel - diameter
    var bottomInnerY = midY + halfChannel
    var topOuterY = topInnerY - interGap - diameter
    var bottomOuterY = bottomInnerY + diameter + interGap

    if (cutoutLeftRectDp != null) {
        val guardTop = cutoutLeftRectDp.top - edgeGap.value
        val guardBottom = cutoutLeftRectDp.bottom + edgeGap.value
        val clusterTop = topOuterY.value
        val clusterBottom = bottomOuterY.value + diameter.value
        val overlaps = clusterTop < guardBottom && clusterBottom > guardTop
        if (overlaps) {
            val shift = if (cutoutLeftRectDp.centerY < midY.value) {
                guardBottom - clusterTop
            } else {
                guardTop - clusterBottom
            }
            topOuterY = (topOuterY.value + shift).dp
            topInnerY = (topInnerY.value + shift).dp
            bottomInnerY = (bottomInnerY.value + shift).dp
            bottomOuterY = (bottomOuterY.value + shift).dp
        }
    }

    return SideShortcutGeometry(
        originX = originX,
        diameter = diameter,
        topOuterY = topOuterY.coerceIn(minEdge, maxTop),
        topInnerY = topInnerY.coerceIn(minEdge, maxTop),
        bottomInnerY = bottomInnerY.coerceIn(minEdge, maxTop),
        bottomOuterY = bottomOuterY.coerceIn(minEdge, maxTop),
        isTrailing = false,
        laneWidth = laneW,
        hasCenteredCutout = false,
    )
}

@Composable
fun rememberSideShortcutGeometry(
    screenW: Dp,
    screenH: Dp,
): SideShortcutGeometry? {
    val view = LocalView.current
    val density = LocalDensity.current
    val layoutDirection = LocalLayoutDirection.current
    val cutoutInsetsCompose = WindowInsets.displayCutout
    // Observe live inset values so overlay toggles / rotations trigger immediate recomposition.
    val obsLeft = cutoutInsetsCompose.getLeft(density, layoutDirection)
    val obsRight = cutoutInsetsCompose.getRight(density, layoutDirection)
    val obsTop = cutoutInsetsCompose.getTop(density)
    val obsBottom = cutoutInsetsCompose.getBottom(density)
    val layoutGeneration = remember { androidx.compose.runtime.mutableIntStateOf(0) }
    androidx.compose.runtime.DisposableEffect(view) {
        val listener = android.view.View.OnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            layoutGeneration.intValue += 1
        }
        view.addOnLayoutChangeListener(listener)
        onDispose {
            view.removeOnLayoutChangeListener(listener)
        }
    }
    return remember(view, screenW, screenH, density.density, obsLeft, obsRight, obsTop, obsBottom, layoutGeneration.intValue) {
        val insets = ViewCompat.getRootWindowInsets(view)
        val cutout = insets?.displayCutout
        val wPx = with(density) { screenW.toPx() }
        val hPx = with(density) { screenH.toPx() }
        val midXPx = wPx / 2f

        var leftRect: CutoutRectDp? = null
        var rightRect: CutoutRectDp? = null
        cutout?.boundingRects?.forEach { rect ->
            if (rect.width() <= 0 || rect.height() <= 0) return@forEach
            val rectDp = with(density) {
                CutoutRectDp(
                    left = rect.left.toDp().value,
                    top = rect.top.toDp().value,
                    right = rect.right.toDp().value,
                    bottom = rect.bottom.toDp().value,
                )
            }
            val cx = rect.exactCenterX()
            if (cx <= midXPx && rect.left < wPx * 0.25f) {
                if (leftRect == null || rectDp.height > leftRect!!.height) leftRect = rectDp
            } else if (cx > midXPx && rect.right > wPx * 0.75f) {
                if (rightRect == null || rectDp.height > rightRect!!.height) rightRect = rectDp
            }
        }

        val cutoutInsets = insets?.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.displayCutout())
        val safeLeftDp = with(density) { (cutoutInsets?.left ?: cutout?.safeInsetLeft ?: 0).toDp() }
        val safeRightDp = with(density) { (cutoutInsets?.right ?: cutout?.safeInsetRight ?: 0).toDp() }

        // Ensure cutout height in pixels won't get ignored on unusual OEM insets
        if (hPx <= 0f || wPx <= 0f) return@remember null
        resolveAndroidShortcutSlots(
            screenW = screenW,
            screenH = screenH,
            cutoutLeftRectDp = leftRect,
            cutoutRightRectDp = rightRect,
            safeLeftInset = safeLeftDp,
            safeRightInset = safeRightDp,
        )
    }
}
