package com.veil.android.ui.components

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.graphics.graphicsLayer
import com.veil.android.ui.theme.VeilMotion
import kotlinx.coroutines.launch

/**
 * 5-tier spring press feedback aligned with iOS `VeilPressStyle`.
 * Disables Android gray ripples and animates scale + alpha via [Animatable] + [VeilMotion.pressSpring],
 * reading values strictly inside `Modifier.graphicsLayer` for **zero recomposition** at 120Hz.
 */
enum class VeilPressStyle(
    val pressedScale: Float,
    val pressedAlpha: Float,
) {
    CARD(pressedScale = 0.975f, pressedAlpha = 0.96f),
    TILE(pressedScale = 0.965f, pressedAlpha = 0.92f),
    CONTROL(pressedScale = 0.96f, pressedAlpha = 0.88f),
    ROW(pressedScale = 0.985f, pressedAlpha = 0.84f),
    COMPACT_ICON(pressedScale = 0.90f, pressedAlpha = 0.78f),
}

fun Modifier.veilPressFeedback(
    style: VeilPressStyle,
    interactionSource: MutableInteractionSource,
    enabled: Boolean = true,
): Modifier = composed {
    val scaleAnim = remember { Animatable(1f) }
    val alphaAnim = remember { Animatable(1f) }

    LaunchedEffect(interactionSource, enabled, style) {
        if (!enabled) {
            launch { scaleAnim.animateTo(1f, VeilMotion.pressSpring) }
            launch { alphaAnim.animateTo(1f, VeilMotion.pressSpring) }
            return@LaunchedEffect
        }
        val activePresses = HashSet<PressInteraction.Press>()
        interactionSource.interactions.collect { interaction ->
            when (interaction) {
                is PressInteraction.Press -> activePresses.add(interaction)
                is PressInteraction.Release -> activePresses.remove(interaction.press)
                is PressInteraction.Cancel -> activePresses.remove(interaction.press)
            }
            val pressed = activePresses.isNotEmpty()
            val targetScale = if (pressed) style.pressedScale else 1f
            val targetAlpha = if (pressed) style.pressedAlpha else 1f
            // Animatable cancels the prior animation while carrying velocity for seamless rapid taps.
            launch { scaleAnim.animateTo(targetScale, VeilMotion.pressSpring) }
            launch { alphaAnim.animateTo(targetAlpha, VeilMotion.pressSpring) }
        }
    }

    this.graphicsLayer {
        val s = scaleAnim.value
        scaleX = s
        scaleY = s
        alpha = alphaAnim.value
    }
}

fun Modifier.veilPressScale(
    style: VeilPressStyle,
    pressed: Boolean,
): Modifier = composed {
    val scaleAnim = remember { Animatable(1f) }
    val alphaAnim = remember { Animatable(1f) }

    LaunchedEffect(pressed, style) {
        val targetScale = if (pressed) style.pressedScale else 1f
        val targetAlpha = if (pressed) style.pressedAlpha else 1f
        launch { scaleAnim.animateTo(targetScale, VeilMotion.pressSpring) }
        launch { alphaAnim.animateTo(targetAlpha, VeilMotion.pressSpring) }
    }

    this.graphicsLayer {
        val s = scaleAnim.value
        scaleX = s
        scaleY = s
        alpha = alphaAnim.value
    }
}

fun Modifier.veilClickable(
    style: VeilPressStyle = VeilPressStyle.CONTROL,
    enabled: Boolean = true,
    onClick: () -> Unit,
): Modifier = composed {
    val interactionSource = remember { MutableInteractionSource() }
    this
        .veilPressFeedback(style, interactionSource, enabled = enabled)
        .clickable(
            interactionSource = interactionSource,
            indication = null,
            enabled = enabled,
            onClick = onClick,
        )
}
