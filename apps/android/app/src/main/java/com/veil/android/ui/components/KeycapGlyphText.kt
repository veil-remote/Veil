package com.veil.android.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

private val VectorKeycapSymbols: Set<Char> = setOf(
    '⌘', '⌥', '⌃', '⇧', '⇥', '␣', '⌫', '⌦', '↩', '↑', '↓', '←', '→', '↖', '↘', '⇞', '⇟',
)

/**
 * Computes exact blueprint §2.4 font-size tier for circular keycap buttons (`38/40/42.dp`).
 */
fun keycapFontSizeFor(label: String, buttonDiameter: Dp?): TextUnit {
    val len = label.length
    val tier = when {
        buttonDiameter == null -> 1
        buttonDiameter < 39.dp -> 0
        buttonDiameter < 41.dp -> 1
        else -> 2
    }
    return when {
        len <= 2 -> when (tier) {
            0 -> 13.sp
            1 -> 13.5.sp
            else -> 14.sp
        }
        len == 3 -> when (tier) {
            0 -> 11.5.sp
            1 -> 12.sp
            else -> 12.5.sp
        }
        len == 4 -> when (tier) {
            0 -> 10.2.sp
            1 -> 10.8.sp
            else -> 11.2.sp
        }
        else -> when (tier) {
            0 -> 9.2.sp
            1 -> 9.6.sp
            else -> 10.2.sp
        }
    }
}

/**
 * Cross-ROM crisp keycap text renderer. Draws macOS special key symbols (`⌘ ⌥ ⌃ ⇧ ⇥ ␣ ⌫ ⌦ ↩ ↑ ↓ ← → ↖ ↘ ⇞ ⇟`)
 * via vector [Canvas] inside [InlineTextContent] so emulators and OEM ROMs never render `□` missing glyphs.
 * Scales uniformly down to [minScale] (default `0.62f`) on overflow with zero `...` truncation.
 */
@Composable
fun KeycapGlyphText(
    text: String,
    modifier: Modifier = Modifier,
    color: Color = Color.White,
    fontSize: TextUnit? = null,
    buttonDiameter: Dp? = null,
    fontWeight: FontWeight = FontWeight.SemiBold,
    minScale: Float = 0.62f,
) {
    val resolvedFontSize = fontSize ?: keycapFontSizeFor(text, buttonDiameter)
    val annotated = remember(text) {
        buildAnnotatedString {
            for (ch in text) {
                if (ch in VectorKeycapSymbols) {
                    appendInlineContent(id = "glyph_$ch", alternateText = ch.toString())
                } else {
                    append(ch)
                }
            }
        }
    }
    val inlineContent = remember(text, color, resolvedFontSize) {
        buildMap<String, InlineTextContent> {
            val glyphSize = (resolvedFontSize.value * 1.02f).sp
            for (ch in text) {
                if (ch in VectorKeycapSymbols && "glyph_$ch" !in this) {
                    put(
                        "glyph_$ch",
                        InlineTextContent(
                            placeholder = Placeholder(
                                width = glyphSize,
                                height = glyphSize,
                                placeholderVerticalAlign = PlaceholderVerticalAlign.TextCenter,
                            ),
                        ) {
                            Canvas(modifier = Modifier.fillMaxSize()) {
                                drawMacKeyGlyph(ch, color)
                            }
                        },
                    )
                }
            }
        }
    }
    val textStyle = remember(color, resolvedFontSize, fontWeight) {
        TextStyle(
            color = color,
            fontSize = resolvedFontSize,
            fontWeight = fontWeight,
            fontFeatureSettings = "tnum",
            lineHeight = resolvedFontSize * 1.15f,
        )
    }

    Layout(
        modifier = modifier,
        content = {
            BasicText(
                text = annotated,
                style = textStyle,
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Visible,
                inlineContent = inlineContent,
            )
        },
    ) { measurables, constraints ->
        val childConstraints = Constraints(
            minWidth = 0,
            maxWidth = Constraints.Infinity,
            minHeight = 0,
            maxHeight = constraints.maxHeight,
        )
        val placeable = measurables.first().measure(childConstraints)
        val maxW = if (constraints.hasBoundedWidth) constraints.maxWidth else placeable.width
        val rawScale = if (placeable.width > maxW && placeable.width > 0) {
            maxW.toFloat() / placeable.width.toFloat()
        } else {
            1f
        }
        val scale = rawScale.coerceIn(minScale, 1f)
        val layoutW = (placeable.width * scale).roundToInt().coerceIn(
            constraints.minWidth,
            if (constraints.hasBoundedWidth) constraints.maxWidth else Int.MAX_VALUE,
        )
        val layoutH = (placeable.height * scale).roundToInt().coerceIn(
            constraints.minHeight,
            if (constraints.hasBoundedHeight) constraints.maxHeight else Int.MAX_VALUE,
        )
        layout(layoutW, layoutH) {
            placeable.placeWithLayer(
                x = (layoutW - placeable.width) / 2,
                y = (layoutH - placeable.height) / 2,
            ) {
                scaleX = scale
                scaleY = scale
            }
        }
    }
}

private fun DrawScope.drawMacKeyGlyph(glyph: Char, color: Color) {
    val w = size.width
    val h = size.height
    val m = minOf(w, h)
    val sw = maxOf(1.1f, m * 0.105f)
    val stroke = Stroke(width = sw, cap = StrokeCap.Round, join = StrokeJoin.Round)
    val p = m * 0.13f

    when (glyph) {
        '⌘' -> {
            // Looped square Command symbol
            val cx = w / 2f
            val cy = h / 2f
            val boxHalf = m * 0.155f
            val loopR = m * 0.15f
            drawLine(color, Offset(cx - boxHalf, cy - boxHalf), Offset(cx + boxHalf, cy - boxHalf), sw, StrokeCap.Round)
            drawLine(color, Offset(cx - boxHalf, cy + boxHalf), Offset(cx + boxHalf, cy + boxHalf), sw, StrokeCap.Round)
            drawLine(color, Offset(cx - boxHalf, cy - boxHalf), Offset(cx - boxHalf, cy + boxHalf), sw, StrokeCap.Round)
            drawLine(color, Offset(cx + boxHalf, cy - boxHalf), Offset(cx + boxHalf, cy + boxHalf), sw, StrokeCap.Round)
            drawCircle(color, radius = loopR, center = Offset(cx - boxHalf - loopR * 0.72f, cy - boxHalf - loopR * 0.72f), style = stroke)
            drawCircle(color, radius = loopR, center = Offset(cx + boxHalf + loopR * 0.72f, cy - boxHalf - loopR * 0.72f), style = stroke)
            drawCircle(color, radius = loopR, center = Offset(cx - boxHalf - loopR * 0.72f, cy + boxHalf + loopR * 0.72f), style = stroke)
            drawCircle(color, radius = loopR, center = Offset(cx + boxHalf + loopR * 0.72f, cy + boxHalf + loopR * 0.72f), style = stroke)
        }
        '⌥' -> {
            // Option: diagonal ramp + top right bar
            val topY = h * 0.28f
            val botY = h * 0.72f
            val path = Path().apply {
                moveTo(p, topY)
                lineTo(w * 0.34f, topY)
                lineTo(w * 0.66f, botY)
                lineTo(w - p, botY)
            }
            drawPath(path, color, style = stroke)
            drawLine(color, Offset(w * 0.56f, topY), Offset(w - p, topY), sw, StrokeCap.Round)
        }
        '⌃' -> {
            // Control caret
            val path = Path().apply {
                moveTo(w * 0.20f, h * 0.64f)
                lineTo(w * 0.50f, h * 0.30f)
                lineTo(w * 0.80f, h * 0.64f)
            }
            drawPath(path, color, style = stroke)
        }
        '⇧' -> {
            // Shift upward hollow arrow
            val path = Path().apply {
                moveTo(w * 0.50f, h * 0.16f)
                lineTo(w * 0.84f, h * 0.52f)
                lineTo(w * 0.64f, h * 0.52f)
                lineTo(w * 0.64f, h * 0.82f)
                lineTo(w * 0.36f, h * 0.82f)
                lineTo(w * 0.36f, h * 0.52f)
                lineTo(w * 0.16f, h * 0.52f)
                close()
            }
            drawPath(path, color, style = stroke)
        }
        '⇥' -> {
            // Tab right arrow to vertical stop bar
            val midY = h * 0.50f
            drawLine(color, Offset(p, midY), Offset(w * 0.68f, midY), sw, StrokeCap.Round)
            val head = Path().apply {
                moveTo(w * 0.48f, h * 0.28f)
                lineTo(w * 0.69f, midY)
                lineTo(w * 0.48f, h * 0.72f)
            }
            drawPath(head, color, style = stroke)
            drawLine(color, Offset(w * 0.84f, h * 0.24f), Offset(w * 0.84f, h * 0.76f), sw, StrokeCap.Round)
        }
        '␣' -> {
            // Space open bottom bracket
            val path = Path().apply {
                moveTo(w * 0.16f, h * 0.48f)
                lineTo(w * 0.16f, h * 0.70f)
                lineTo(w * 0.84f, h * 0.70f)
                lineTo(w * 0.84f, h * 0.48f)
            }
            drawPath(path, color, style = stroke)
        }
        '⌫' -> {
            // Backspace left-pointed box with X
            val path = Path().apply {
                moveTo(w * 0.14f, h * 0.50f)
                lineTo(w * 0.36f, h * 0.24f)
                lineTo(w * 0.86f, h * 0.24f)
                lineTo(w * 0.86f, h * 0.76f)
                lineTo(w * 0.36f, h * 0.76f)
                close()
            }
            drawPath(path, color, style = stroke)
            drawLine(color, Offset(w * 0.49f, h * 0.39f), Offset(w * 0.71f, h * 0.61f), sw * 0.9f, StrokeCap.Round)
            drawLine(color, Offset(w * 0.71f, h * 0.39f), Offset(w * 0.49f, h * 0.61f), sw * 0.9f, StrokeCap.Round)
        }
        '⌦' -> {
            // Forward delete right-pointed box with X
            val path = Path().apply {
                moveTo(w * 0.86f, h * 0.50f)
                lineTo(w * 0.64f, h * 0.24f)
                lineTo(w * 0.14f, h * 0.24f)
                lineTo(w * 0.14f, h * 0.76f)
                lineTo(w * 0.64f, h * 0.76f)
                close()
            }
            drawPath(path, color, style = stroke)
            drawLine(color, Offset(w * 0.29f, h * 0.39f), Offset(w * 0.51f, h * 0.61f), sw * 0.9f, StrokeCap.Round)
            drawLine(color, Offset(w * 0.51f, h * 0.39f), Offset(w * 0.29f, h * 0.61f), sw * 0.9f, StrokeCap.Round)
        }
        '↩' -> {
            // Return hooked left arrow
            val path = Path().apply {
                moveTo(w * 0.82f, h * 0.26f)
                lineTo(w * 0.82f, h * 0.58f)
                lineTo(w * 0.20f, h * 0.58f)
            }
            drawPath(path, color, style = stroke)
            val head = Path().apply {
                moveTo(w * 0.38f, h * 0.40f)
                lineTo(w * 0.18f, h * 0.58f)
                lineTo(w * 0.38f, h * 0.76f)
            }
            drawPath(head, color, style = stroke)
        }
        '↑' -> {
            drawLine(color, Offset(w * 0.50f, h * 0.82f), Offset(w * 0.50f, h * 0.20f), sw, StrokeCap.Round)
            val head = Path().apply {
                moveTo(w * 0.26f, h * 0.42f)
                lineTo(w * 0.50f, h * 0.18f)
                lineTo(w * 0.74f, h * 0.42f)
            }
            drawPath(head, color, style = stroke)
        }
        '↓' -> {
            drawLine(color, Offset(w * 0.50f, h * 0.18f), Offset(w * 0.50f, h * 0.80f), sw, StrokeCap.Round)
            val head = Path().apply {
                moveTo(w * 0.26f, h * 0.58f)
                lineTo(w * 0.50f, h * 0.82f)
                lineTo(w * 0.74f, h * 0.58f)
            }
            drawPath(head, color, style = stroke)
        }
        '←' -> {
            drawLine(color, Offset(w * 0.82f, h * 0.50f), Offset(w * 0.20f, h * 0.50f), sw, StrokeCap.Round)
            val head = Path().apply {
                moveTo(w * 0.42f, h * 0.26f)
                lineTo(w * 0.18f, h * 0.50f)
                lineTo(w * 0.42f, h * 0.74f)
            }
            drawPath(head, color, style = stroke)
        }
        '→' -> {
            drawLine(color, Offset(w * 0.18f, h * 0.50f), Offset(w * 0.80f, h * 0.50f), sw, StrokeCap.Round)
            val head = Path().apply {
                moveTo(w * 0.58f, h * 0.26f)
                lineTo(w * 0.82f, h * 0.50f)
                lineTo(w * 0.58f, h * 0.74f)
            }
            drawPath(head, color, style = stroke)
        }
        '↖' -> {
            drawLine(color, Offset(w * 0.78f, h * 0.78f), Offset(w * 0.24f, h * 0.24f), sw, StrokeCap.Round)
            val head = Path().apply {
                moveTo(w * 0.56f, h * 0.24f)
                lineTo(w * 0.22f, h * 0.22f)
                lineTo(w * 0.24f, h * 0.56f)
            }
            drawPath(head, color, style = stroke)
        }
        '↘' -> {
            drawLine(color, Offset(w * 0.22f, h * 0.22f), Offset(w * 0.76f, h * 0.76f), sw, StrokeCap.Round)
            val head = Path().apply {
                moveTo(w * 0.44f, h * 0.76f)
                lineTo(w * 0.78f, h * 0.78f)
                lineTo(w * 0.76f, h * 0.44f)
            }
            drawPath(head, color, style = stroke)
        }
        '⇞' -> {
            // Page Up
            drawLine(color, Offset(w * 0.50f, h * 0.82f), Offset(w * 0.50f, h * 0.22f), sw, StrokeCap.Round)
            drawPath(Path().apply { moveTo(w * 0.28f, h * 0.44f); lineTo(w * 0.50f, h * 0.22f); lineTo(w * 0.72f, h * 0.44f) }, color, style = stroke)
            drawLine(color, Offset(w * 0.28f, h * 0.62f), Offset(w * 0.72f, h * 0.62f), sw * 0.85f, StrokeCap.Round)
            drawLine(color, Offset(w * 0.28f, h * 0.76f), Offset(w * 0.72f, h * 0.76f), sw * 0.85f, StrokeCap.Round)
        }
        '⇟' -> {
            // Page Down
            drawLine(color, Offset(w * 0.50f, h * 0.18f), Offset(w * 0.50f, h * 0.78f), sw, StrokeCap.Round)
            drawPath(Path().apply { moveTo(w * 0.28f, h * 0.56f); lineTo(w * 0.50f, h * 0.78f); lineTo(w * 0.72f, h * 0.56f) }, color, style = stroke)
            drawLine(color, Offset(w * 0.28f, h * 0.24f), Offset(w * 0.72f, h * 0.24f), sw * 0.85f, StrokeCap.Round)
            drawLine(color, Offset(w * 0.28f, h * 0.38f), Offset(w * 0.72f, h * 0.38f), sw * 0.85f, StrokeCap.Round)
        }
        else -> {
            drawRoundRect(
                color = color,
                topLeft = Offset(p, p),
                size = Size(w - p * 2, h - p * 2),
                cornerRadius = CornerRadius(m * 0.15f),
                style = stroke,
            )
        }
    }
}
