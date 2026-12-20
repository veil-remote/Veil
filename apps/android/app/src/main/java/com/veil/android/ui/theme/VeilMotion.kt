package com.veil.android.ui.theme

import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.spring
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize

/**
 * Calibrated iOS-aligned low-stiffness spring system for 120Hz interruptible UI transitions.
 * Zero fixed-duration `tween` specs exist in this object; infinite decorative shimmer/pulse
 * loops stay local to their leaf composables.
 */
object VeilMotion {
    const val INTERACTIVE_DAMPING: Float = 0.82f
    const val INTERACTIVE_STIFFNESS: Float = 280f

    const val SHARED_ELEMENT_DAMPING: Float = 0.84f
    const val SHARED_ELEMENT_STIFFNESS: Float = 320f

    const val CONTROL_DAMPING: Float = 0.82f
    const val CONTROL_STIFFNESS: Float = 380f

    const val PRESS_DAMPING: Float = 0.78f
    const val PRESS_STIFFNESS: Float = 520f

    const val RUBBER_RETURN_DAMPING: Float = 0.78f
    const val RUBBER_RETURN_STIFFNESS: Float = 340f

    const val DISMISS_DAMPING: Float = 0.86f
    const val DISMISS_STIFFNESS: Float = 460f

    const val HOST_SESSION_DAMPING: Float = 0.88f
    const val HOST_SESSION_STIFFNESS: Float = 240f

    // Explicit thresholds prevent Compose's default 0.01f cutoff from truncating the smooth tail.
    const val SCALAR_THRESHOLD: Float = 0.001f
    const val PIXEL_THRESHOLD: Float = 0.5f

    const val DRAWER_DECELERATION_RATE: Float = VeilSpringPhysics.DEFAULT_DECELERATION_RATE
    const val RUBBER_BAND_COEFF: Float = VeilSpringPhysics.DEFAULT_RUBBER_BAND_COEFFICIENT
    const val DRAWER_DISMISS_FRACTION: Float = VeilSpringPhysics.DRAWER_DISMISS_FRACTION

    // Non-animation protocol/UX dwell timers
    const val TOAST_DURATION_MS: Long = 2_200L
    const val CONNECTING_MIN_DWELL_MS: Long = 120L
    const val PREPARING_MIN_DWELL_MS: Long = 60L
    const val ZOOMING_DURATION_MS: Long = 220L
    const val BOTTOM_CARD_MIN_DISPLAY_MS: Long = 400L
    const val BIOMETRIC_AUTO_TRIGGER_DELAY_MS: Long = 60L
    const val KEYBOARD_SUPPRESS_GRACE_MS: Long = 450L

    // Pre-allocated typed SpringSpecs (zero allocation during recomposition / 120Hz frames)
    val interactiveSpring: SpringSpec<Float> = spring(
        dampingRatio = INTERACTIVE_DAMPING,
        stiffness = INTERACTIVE_STIFFNESS,
        visibilityThreshold = SCALAR_THRESHOLD,
    )
    val interactivePixelSpring: SpringSpec<Float> = spring(
        dampingRatio = INTERACTIVE_DAMPING,
        stiffness = INTERACTIVE_STIFFNESS,
        visibilityThreshold = PIXEL_THRESHOLD,
    )
    val interactiveSizeSpring: SpringSpec<IntSize> = spring(
        dampingRatio = INTERACTIVE_DAMPING,
        stiffness = INTERACTIVE_STIFFNESS,
        visibilityThreshold = IntSize(1, 1),
    )
    val interactiveOffsetSpring: SpringSpec<IntOffset> = spring(
        dampingRatio = INTERACTIVE_DAMPING,
        stiffness = INTERACTIVE_STIFFNESS,
        visibilityThreshold = IntOffset(1, 1),
    )

    val sharedElementSpring: SpringSpec<Rect> = spring(
        dampingRatio = SHARED_ELEMENT_DAMPING,
        stiffness = SHARED_ELEMENT_STIFFNESS,
        visibilityThreshold = Rect(PIXEL_THRESHOLD, PIXEL_THRESHOLD, PIXEL_THRESHOLD, PIXEL_THRESHOLD),
    )
    val sharedElementScalarSpring: SpringSpec<Float> = spring(
        dampingRatio = SHARED_ELEMENT_DAMPING,
        stiffness = SHARED_ELEMENT_STIFFNESS,
        visibilityThreshold = SCALAR_THRESHOLD,
    )

    val controlSpring: SpringSpec<Float> = spring(
        dampingRatio = CONTROL_DAMPING,
        stiffness = CONTROL_STIFFNESS,
        visibilityThreshold = SCALAR_THRESHOLD,
    )
    val controlPixelSpring: SpringSpec<Float> = spring(
        dampingRatio = CONTROL_DAMPING,
        stiffness = CONTROL_STIFFNESS,
        visibilityThreshold = PIXEL_THRESHOLD,
    )
    val controlSizeSpring: SpringSpec<IntSize> = spring(
        dampingRatio = CONTROL_DAMPING,
        stiffness = CONTROL_STIFFNESS,
        visibilityThreshold = IntSize(1, 1),
    )

    val pressSpring: SpringSpec<Float> = spring(
        dampingRatio = PRESS_DAMPING,
        stiffness = PRESS_STIFFNESS,
        visibilityThreshold = SCALAR_THRESHOLD,
    )

    val rubberReturnSpring: SpringSpec<Float> = spring(
        dampingRatio = RUBBER_RETURN_DAMPING,
        stiffness = RUBBER_RETURN_STIFFNESS,
        visibilityThreshold = PIXEL_THRESHOLD,
    )
    val rubberReturnScalarSpring: SpringSpec<Float> = spring(
        dampingRatio = RUBBER_RETURN_DAMPING,
        stiffness = RUBBER_RETURN_STIFFNESS,
        visibilityThreshold = SCALAR_THRESHOLD,
    )

    val dismissSpring: SpringSpec<Float> = spring(
        dampingRatio = DISMISS_DAMPING,
        stiffness = DISMISS_STIFFNESS,
        visibilityThreshold = SCALAR_THRESHOLD,
    )
    val dismissPixelSpring: SpringSpec<Float> = spring(
        dampingRatio = DISMISS_DAMPING,
        stiffness = DISMISS_STIFFNESS,
        visibilityThreshold = PIXEL_THRESHOLD,
    )
    val dismissSizeSpring: SpringSpec<IntSize> = spring(
        dampingRatio = DISMISS_DAMPING,
        stiffness = DISMISS_STIFFNESS,
        visibilityThreshold = IntSize(1, 1),
    )
    val dismissOffsetSpring: SpringSpec<IntOffset> = spring(
        dampingRatio = DISMISS_DAMPING,
        stiffness = DISMISS_STIFFNESS,
        visibilityThreshold = IntOffset(1, 1),
    )

    val hostSessionSharedBoundsSpring: SpringSpec<Rect> = spring(
        dampingRatio = HOST_SESSION_DAMPING,
        stiffness = HOST_SESSION_STIFFNESS,
        visibilityThreshold = Rect(PIXEL_THRESHOLD, PIXEL_THRESHOLD, PIXEL_THRESHOLD, PIXEL_THRESHOLD),
    )
    val sessionRouteEnterSpring: SpringSpec<Float> = spring(
        dampingRatio = 0.88f,
        stiffness = 320f,
        visibilityThreshold = SCALAR_THRESHOLD,
    )
    val sessionRouteExitSpring: SpringSpec<Float> = spring(
        dampingRatio = 0.88f,
        stiffness = 360f,
        visibilityThreshold = SCALAR_THRESHOLD,
    )

    fun <T> interactive(threshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = INTERACTIVE_DAMPING,
        stiffness = INTERACTIVE_STIFFNESS,
        visibilityThreshold = threshold,
    )

    fun <T> sharedElement(threshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = SHARED_ELEMENT_DAMPING,
        stiffness = SHARED_ELEMENT_STIFFNESS,
        visibilityThreshold = threshold,
    )

    fun <T> control(threshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = CONTROL_DAMPING,
        stiffness = CONTROL_STIFFNESS,
        visibilityThreshold = threshold,
    )

    fun <T> press(threshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = PRESS_DAMPING,
        stiffness = PRESS_STIFFNESS,
        visibilityThreshold = threshold,
    )

    fun <T> rubberReturn(threshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = RUBBER_RETURN_DAMPING,
        stiffness = RUBBER_RETURN_STIFFNESS,
        visibilityThreshold = threshold,
    )

    fun <T> dismiss(threshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = DISMISS_DAMPING,
        stiffness = DISMISS_STIFFNESS,
        visibilityThreshold = threshold,
    )

    fun projectedOffset(
        current: Float,
        velocityPxPerSec: Float,
        decelerationRate: Float = DRAWER_DECELERATION_RATE,
    ): Float = VeilSpringPhysics.project(current, velocityPxPerSec, decelerationRate)

    fun rubberBand(
        offset: Float,
        dimension: Float,
        coeff: Float = RUBBER_BAND_COEFF,
    ): Float = VeilSpringPhysics.rubberBand(offset, dimension, coeff)

    fun shouldDismissDrawer(
        dismissFraction: Float,
        velocityAlongDismissPxPerSec: Float,
        dismissVelocityThresholdPx: Float,
        rejectVelocityThresholdPx: Float,
    ): Boolean = VeilSpringPhysics.shouldDismiss(
        dismissFraction = dismissFraction,
        velocityAlongDismissPxPerSec = velocityAlongDismissPxPerSec,
        dismissVelocityThresholdPx = dismissVelocityThresholdPx,
        rejectVelocityThresholdPx = rejectVelocityThresholdPx,
    )
}
