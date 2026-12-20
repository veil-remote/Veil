package com.veil.android.ui.theme

import com.veil.android.ui.library.PortraitDrawerDetent
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sign

/**
 * Pure, unit-testable iOS-aligned spring drag, rubber-band, and velocity projection physics.
 */
object VeilSpringPhysics {
    const val DEFAULT_RUBBER_BAND_COEFFICIENT: Float = 0.55f
    const val DEFAULT_DECELERATION_RATE: Float = 0.996f
    const val DRAWER_DISMISS_FRACTION: Float = 0.30f

    /**
     * Odd, strictly monotonic rubber-band curve bounded within `(-dimension, dimension)`.
     * Never compounds when fed raw unclamped overshoot from a gesture stream.
     */
    fun rubberBand(
        overshoot: Float,
        dimension: Float,
        coefficient: Float = DEFAULT_RUBBER_BAND_COEFFICIENT,
    ): Float {
        if (!overshoot.isFinite() || overshoot == 0f) return 0f
        val d = max(1f, if (dimension.isFinite()) dimension else 1f)
        val c = (if (coefficient.isFinite()) coefficient else DEFAULT_RUBBER_BAND_COEFFICIENT)
            .coerceAtLeast(0.01f)
        return sign(overshoot) * (1f - 1f / (abs(overshoot) * c / d + 1f)) * d
    }

    /**
     * Projects where an inertial drag settles given current position and release velocity (`px/s`),
     * matching UIScrollView `current + (v / 1000) * d / (1 - d)`.
     */
    fun project(
        value: Float,
        velocityPxPerSec: Float,
        decelerationRate: Float = DEFAULT_DECELERATION_RATE,
    ): Float {
        if (!value.isFinite()) return 0f
        val v = if (velocityPxPerSec.isFinite()) velocityPxPerSec else 0f
        val d = (if (decelerationRate.isFinite()) decelerationRate else DEFAULT_DECELERATION_RATE)
            .coerceIn(0.90f, 0.9999f)
        return value + (v / 1000f) * d / (1f - d)
    }

    /**
     * Dismiss rule: dismiss when fraction > 0.30 or velocity along dismiss axis exceeds threshold,
     * unless strong reverse velocity rejects dismissal while fraction <= 0.30.
     */
    fun shouldDismiss(
        dismissFraction: Float,
        velocityAlongDismissPxPerSec: Float,
        dismissVelocityThresholdPx: Float,
        rejectVelocityThresholdPx: Float,
    ): Boolean {
        val fraction = if (dismissFraction.isFinite()) dismissFraction else 0f
        val velocity = if (velocityAlongDismissPxPerSec.isFinite()) velocityAlongDismissPxPerSec else 0f
        if (fraction <= DRAWER_DISMISS_FRACTION && velocity < rejectVelocityThresholdPx) {
            return false
        }
        return fraction > DRAWER_DISMISS_FRACTION || velocity > dismissVelocityThresholdPx
    }

    /** Resolves target detent for the portrait `.bottom` App Library drawer upon drag release. */
    fun settlePortraitDrawerDetent(
        currentY: Float,
        velocityYPxPerSec: Float,
        peekTopY: Float,
        closedTopY: Float,
        dismissVelocityThresholdPx: Float,
        rejectVelocityThresholdPx: Float,
    ): PortraitDrawerDetent {
        val safeCurrentY = if (currentY.isFinite()) currentY else closedTopY
        val safeVelY = if (velocityYPxPerSec.isFinite()) velocityYPxPerSec else 0f
        val projected = project(safeCurrentY, safeVelY)
        val dismissSpan = (closedTopY - peekTopY).coerceAtLeast(1f)
        val dismissFraction = ((safeCurrentY - peekTopY) / dismissSpan).coerceIn(0f, 1f)
        return when {
            shouldDismiss(
                dismissFraction = dismissFraction,
                velocityAlongDismissPxPerSec = safeVelY,
                dismissVelocityThresholdPx = dismissVelocityThresholdPx,
                rejectVelocityThresholdPx = rejectVelocityThresholdPx,
            ) && projected > peekTopY -> PortraitDrawerDetent.CLOSED
            projected < peekTopY * 0.55f -> PortraitDrawerDetent.LARGE
            else -> PortraitDrawerDetent.PEEK
        }
    }

    /**
     * Resolves target detent when pulling the portrait drawer UP from the closed bottom grabber.
     * Avoids reusing the peek-dismiss fraction rule which mistakenly snapped upward drags back closed.
     */
    fun settlePortraitDrawerFromClosed(
        currentY: Float,
        startY: Float,
        velocityYPxPerSec: Float,
        peekTopY: Float,
        openDistanceThresholdPx: Float,
        openVelocityThresholdPx: Float,
        largeVelocityThresholdPx: Float,
    ): PortraitDrawerDetent {
        val safeCurrentY = if (currentY.isFinite()) currentY else startY
        val safeStartY = if (startY.isFinite()) startY else peekTopY
        val safeVelY = if (velocityYPxPerSec.isFinite()) velocityYPxPerSec else 0f
        val dragUpDistance = (safeStartY - safeCurrentY).coerceAtLeast(0f)
        val projected = project(safeCurrentY, safeVelY)
        return when {
            safeVelY <= -largeVelocityThresholdPx || safeCurrentY < peekTopY * 0.55f -> PortraitDrawerDetent.LARGE
            dragUpDistance >= openDistanceThresholdPx ||
                safeVelY <= -openVelocityThresholdPx ||
                projected <= peekTopY + (safeStartY - peekTopY) * 0.45f -> PortraitDrawerDetent.PEEK
            else -> PortraitDrawerDetent.CLOSED
        }
    }

    /**
     * Resolves whether the landscape `.trailing` App Library drawer stays open (`true`) or
     * dismisses rightward (`false`) upon drag release.
     */
    fun settleLandscapeDrawerOpen(
        currentOffsetX: Float,
        velocityXPxPerSec: Float,
        drawerWidthPx: Float,
        dismissVelocityThresholdPx: Float,
        rejectVelocityThresholdPx: Float,
    ): Boolean {
        val safeWidth = drawerWidthPx.coerceAtLeast(1f)
        val safeOffset = if (currentOffsetX.isFinite()) currentOffsetX else 0f
        val safeVelX = if (velocityXPxPerSec.isFinite()) velocityXPxPerSec else 0f
        val dismissFraction = (safeOffset / safeWidth).coerceIn(0f, 1f)
        val projected = project(safeOffset, safeVelX)
        val dismiss = shouldDismiss(
            dismissFraction = dismissFraction,
            velocityAlongDismissPxPerSec = safeVelX,
            dismissVelocityThresholdPx = dismissVelocityThresholdPx,
            rejectVelocityThresholdPx = rejectVelocityThresholdPx,
        ) && projected > safeWidth * 0.25f
        return !dismiss
    }

    /**
     * Resolves whether a floating panel (Control Center popover or Connection Bottom Card) should
     * dismiss along its positive drag axis or spring back to `0f`.
     */
    fun shouldDismissFloatingPanel(
        offsetPx: Float,
        velocityPxPerSec: Float,
        panelSpanPx: Float,
        dismissVelocityThresholdPx: Float,
        rejectVelocityThresholdPx: Float = -dismissVelocityThresholdPx * 0.55f,
        dismissFractionThreshold: Float = DRAWER_DISMISS_FRACTION,
    ): Boolean {
        val safeOffset = if (offsetPx.isFinite()) offsetPx else 0f
        val safeVel = if (velocityPxPerSec.isFinite()) velocityPxPerSec else 0f
        val span = panelSpanPx.coerceAtLeast(1f)
        if (safeOffset < 0f && safeVel <= dismissVelocityThresholdPx) {
            return false
        }
        val fraction = (safeOffset / span).coerceIn(0f, 1f)
        val projected = project(safeOffset, safeVel)
        if (fraction <= dismissFractionThreshold && safeVel < rejectVelocityThresholdPx) {
            return false
        }
        return (fraction > dismissFractionThreshold && projected > span * 0.25f) ||
            safeVel > dismissVelocityThresholdPx
    }
}
