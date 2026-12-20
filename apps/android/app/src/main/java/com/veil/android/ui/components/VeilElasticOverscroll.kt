package com.veil.android.ui.components

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationState
import androidx.compose.animation.core.DecayAnimationSpec
import androidx.compose.animation.core.animateDecay
import androidx.compose.animation.rememberSplineBasedDecay
import androidx.compose.foundation.gestures.FlingBehavior
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.ScrollScope
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import com.veil.android.ui.theme.VeilMotion
import com.veil.android.ui.theme.VeilSpringPhysics
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlin.math.abs

/**
 * iOS UIScrollView-inspired elastic rubber-band overscroll applied purely in `Modifier.graphicsLayer`
 * so dragging past list bounds or bouncing off an edge triggers **zero recomposition** at 120Hz.
 */
fun Modifier.veilElasticOverscroll(
    orientation: Orientation = Orientation.Vertical,
    maxSpanDp: Dp = 260.dp,
    enabled: Boolean = true,
    allowStartOverscroll: Boolean = true,
): Modifier = composed {
    if (!enabled) return@composed this

    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val overscrollOffset = remember { Animatable(0f) }
    val rawOverscroll = remember { mutableFloatStateOf(0f) }
    val maxSpanPx = with(density) { maxSpanDp.toPx().coerceAtLeast(1f) }
    val isVertical = orientation == Orientation.Vertical

    val connection = remember(isVertical, maxSpanPx, scope, allowStartOverscroll) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source != NestedScrollSource.UserInput) return Offset.Zero
                val currentRaw = rawOverscroll.floatValue
                if (abs(currentRaw) < 0.01f) return Offset.Zero
                val delta = if (isVertical) available.y else available.x
                if (delta == 0f || (currentRaw > 0f && delta > 0f) || (currentRaw < 0f && delta < 0f)) {
                    return Offset.Zero
                }
                val nextRaw = if ((currentRaw > 0f && currentRaw + delta <= 0f) ||
                    (currentRaw < 0f && currentRaw + delta >= 0f)
                ) {
                    0f
                } else {
                    currentRaw + delta
                }
                val consumedDelta = nextRaw - currentRaw
                rawOverscroll.floatValue = nextRaw
                val mapped = VeilSpringPhysics.rubberBand(nextRaw, maxSpanPx)
                scope.launch {
                    overscrollOffset.stop()
                    overscrollOffset.snapTo(mapped)
                }
                return if (isVertical) Offset(0f, consumedDelta) else Offset(consumedDelta, 0f)
            }

            override fun onPostScroll(
                consumed: Offset,
                available: Offset,
                source: NestedScrollSource,
            ): Offset {
                if (source != NestedScrollSource.UserInput) return Offset.Zero
                val delta = if (isVertical) available.y else available.x
                if (delta == 0f) return Offset.Zero
                if (!allowStartOverscroll && delta > 0f && rawOverscroll.floatValue <= 0f) {
                    return Offset.Zero
                }
                val nextRaw = rawOverscroll.floatValue + delta
                rawOverscroll.floatValue = nextRaw
                val mapped = VeilSpringPhysics.rubberBand(nextRaw, maxSpanPx)
                scope.launch {
                    overscrollOffset.stop()
                    overscrollOffset.snapTo(mapped)
                }
                return if (isVertical) Offset(0f, delta) else Offset(delta, 0f)
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                if (abs(overscrollOffset.value) <= 0.5f && abs(rawOverscroll.floatValue) <= 0.5f) {
                    return Velocity.Zero
                }
                val vel = if (isVertical) available.y else available.x
                rawOverscroll.floatValue = 0f
                overscrollOffset.animateTo(
                    targetValue = 0f,
                    animationSpec = VeilMotion.rubberReturnSpring,
                    initialVelocity = (vel * 0.35f).coerceIn(-1800f, 1800f),
                )
                return if (isVertical) Velocity(0f, available.y) else Velocity(available.x, 0f)
            }

            override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity {
                val vel = if (isVertical) available.y else available.x
                if (abs(overscrollOffset.value) > 0.5f || abs(rawOverscroll.floatValue) > 0.5f) {
                    rawOverscroll.floatValue = 0f
                    overscrollOffset.animateTo(
                        targetValue = 0f,
                        animationSpec = VeilMotion.rubberReturnSpring,
                        initialVelocity = (vel * 0.30f).coerceIn(-1800f, 1800f),
                    )
                    return available
                }
                if (abs(vel) > 180f && (allowStartOverscroll || vel < 0f)) {
                    val bounceVel = (vel * 0.25f).coerceIn(-2000f, 2000f)
                    overscrollOffset.animateTo(
                        targetValue = 0f,
                        animationSpec = VeilMotion.rubberReturnSpring,
                        initialVelocity = bounceVel,
                    )
                    return if (isVertical) Velocity(0f, available.y) else Velocity(available.x, 0f)
                }
                return Velocity.Zero
            }
        }
    }

    this
        .nestedScroll(connection)
        .graphicsLayer {
            if (isVertical) {
                translationY = overscrollOffset.value
            } else {
                translationX = overscrollOffset.value
            }
        }
}

/**
 * Smooth spline-based fling behavior aligned with iOS scroll coasting deceleration at 120Hz.
 */
@Composable
fun rememberVeilFlingBehavior(): FlingBehavior {
    val decaySpec = rememberSplineBasedDecay<Float>()
    return remember(decaySpec) { VeilSplineFlingBehavior(decaySpec) }
}

private class VeilSplineFlingBehavior(
    private val flingDecay: DecayAnimationSpec<Float>,
) : FlingBehavior {
    override suspend fun ScrollScope.performFling(initialVelocity: Float): Float {
        if (abs(initialVelocity) <= 1f) return initialVelocity
        val carriedVelocity = initialVelocity * 1.04f
        var velocityLeft = carriedVelocity
        var lastValue = 0f
        val state = AnimationState(initialValue = 0f, initialVelocity = carriedVelocity)
        try {
            state.animateDecay(flingDecay) {
                val delta = value - lastValue
                val consumed = scrollBy(delta)
                lastValue = value
                velocityLeft = velocity
                if (abs(delta - consumed) > 0.5f) {
                    cancelAnimation()
                }
            }
        } catch (_: CancellationException) {
            velocityLeft = state.velocity
        }
        return velocityLeft
    }
}
