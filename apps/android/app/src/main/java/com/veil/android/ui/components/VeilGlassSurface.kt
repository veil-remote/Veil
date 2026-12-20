package com.veil.android.ui.components

import android.content.Context
import android.os.Build
import android.os.PowerManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.veil.android.ui.theme.VeilColors
import dev.chrisbanes.haze.HazeInputScale
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect

enum class VeilGlassVariant {
    DOCK_PILL,
    CONTROL_CENTER,
    TOUCH_BAR,
    KEYBOARD_BAR,
}

/**
 * Real-time Haze glass surface (API 31+ when not in power-save / fallback mode) with a **single**
 * `0.75.dp` top-left -> bottom-right highlight gradient border (zero double borders!).
 * Automatically skips `hazeEffect` completely when `blurEnabled == false` (e.g. drawer progress > 0.85f).
 */
@Composable
fun VeilGlassSurface(
    hazeState: HazeState?,
    shape: Shape,
    modifier: Modifier = Modifier,
    variant: VeilGlassVariant = VeilGlassVariant.DOCK_PILL,
    blurEnabled: Boolean = true,
    content: @Composable BoxScope.() -> Unit,
) {
    val context = LocalContext.current
    val powerSave = remember(context) {
        val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
        pm?.isPowerSaveMode == true
    }
    val useRealtimeBlur = blurEnabled &&
        hazeState != null &&
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
        !powerSave

    val spec = remember(variant) {
        when (variant) {
            VeilGlassVariant.DOCK_PILL -> GlassSpec(
                wash = VeilColors.DockCharcoalWash,
                tint = VeilColors.DockGlassTint,
                fallbackBg = VeilColors.FallbackDockSurface,
                fallbackStroke = VeilColors.FallbackDockStroke,
                fallbackStrokeWidth = 0.75.dp,
            )
            VeilGlassVariant.CONTROL_CENTER -> GlassSpec(
                wash = Color(0x99121418),
                tint = VeilColors.ControlCenterGlassTint,
                fallbackBg = VeilColors.FallbackControlCenterSurface,
                fallbackStroke = VeilColors.FallbackDockStroke,
                fallbackStrokeWidth = 0.75.dp,
            )
            VeilGlassVariant.TOUCH_BAR -> GlassSpec(
                wash = Color.Transparent,
                tint = VeilColors.TouchBarGlassTint,
                fallbackBg = VeilColors.FallbackBarSurface,
                fallbackStroke = VeilColors.TouchBarStroke,
                fallbackStrokeWidth = 0.75.dp,
            )
            VeilGlassVariant.KEYBOARD_BAR -> GlassSpec(
                wash = Color.Transparent,
                tint = VeilColors.KeyboardBarGlassTint,
                fallbackBg = VeilColors.FallbackBarSurface,
                fallbackStroke = VeilColors.FallbackKeyboardStroke,
                fallbackStrokeWidth = 1.dp,
            )
        }
    }

    val hazeStyle = remember(spec) {
        val tints = buildList {
            if (spec.wash.alpha > 0f) add(HazeTint(spec.wash))
            add(HazeTint(spec.tint))
        }
        HazeStyle(
            backgroundColor = Color.Transparent,
            tints = tints,
            blurRadius = 20.dp,
            fallbackTint = HazeTint(spec.fallbackBg),
        )
    }

    val highlightBrush = remember {
        Brush.linearGradient(
            colors = listOf(VeilColors.GlassStrokeTopLeft, VeilColors.GlassStrokeBottomRight),
        )
    }

    val surfaceModifier = if (useRealtimeBlur) {
        modifier
            .clip(shape)
            .hazeEffect(state = hazeState!!, style = hazeStyle) {
                this.blurEnabled = true
                this.inputScale = HazeInputScale.Fixed(0.35f)
                this.noiseFactor = 0f
            }
            .border(width = 0.75.dp, brush = highlightBrush, shape = shape)
    } else if (variant == VeilGlassVariant.DOCK_PILL) {
        modifier
            .clip(shape)
            .background(color = spec.fallbackBg, shape = shape)
            .border(width = 0.75.dp, brush = highlightBrush, shape = shape)
    } else {
        modifier
            .clip(shape)
            .background(color = spec.fallbackBg, shape = shape)
            .border(width = spec.fallbackStrokeWidth, color = spec.fallbackStroke, shape = shape)
    }

    Box(modifier = surfaceModifier, content = content)
}

private data class GlassSpec(
    val wash: Color,
    val tint: Color,
    val fallbackBg: Color,
    val fallbackStroke: Color,
    val fallbackStrokeWidth: Dp,
)
