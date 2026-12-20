package com.veil.android.ui.session

import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import com.veil.protocol.CursorShape
import kotlinx.coroutines.flow.StateFlow

/**
 * 120Hz zero-recomposition Mac cursor overlay drawn strictly in the draw phase (`Modifier.drawBehind`).
 * Isolates [cursorShapeFlow] and [imeOffsetYProvider] so cursor moves, shape changes, and IME
 * avoidance springs never trigger parent recomposition.
 */
@Composable
fun MacCursorOverlay(
    normalizedPosition: State<Offset>,
    visible: State<Boolean>,
    cursorShapeFlow: StateFlow<CursorShape>,
    videoRect: Size,
    videoOrigin: Offset,
    imeOffsetYProvider: () -> Float = { 0f },
    activeVideoRectProvider: () -> VideoRectPx = {
        VideoRectPx(videoOrigin.x, videoOrigin.y + imeOffsetYProvider(), videoRect.width, videoRect.height)
    },
    modifier: Modifier = Modifier,
) {
    val cursorShapeState = cursorShapeFlow.collectAsState()
    Spacer(
        modifier = modifier
            .fillMaxSize()
            .drawBehind {
                val activeRect = activeVideoRectProvider()
                if (!visible.value || activeRect.width <= 0f || activeRect.height <= 0f) return@drawBehind
                val pos = normalizedPosition.value
                val cursorShape = cursorShapeState.value
                val screenX = activeRect.left + pos.x.coerceIn(0f, 1f) * activeRect.width
                val screenY = activeRect.top + pos.y.coerceIn(0f, 1f) * activeRect.height
                val d = density
                val spec = cursorSpec(cursorShape)
                val w = spec.widthDp * d
                val h = spec.heightDp * d
                val hx = spec.hotspotXDp * d
                val hy = spec.hotspotYDp * d

                translate(left = screenX - hx, top = screenY - hy) {
                    drawCursorVector(cursorShape, w, h, d)
                }
            },
    )
}

private data class CursorSpec(
    val widthDp: Float,
    val heightDp: Float,
    val hotspotXDp: Float,
    val hotspotYDp: Float,
)

private fun cursorSpec(shape: CursorShape): CursorSpec = when (shape) {
    CursorShape.ARROW -> CursorSpec(32f, 36f, 6.0f, 6.0f)
    CursorShape.I_BEAM -> CursorSpec(24f, 32f, 12.0f, 16.0f)
    CursorShape.POINTING_HAND -> CursorSpec(32f, 34f, 12.5f, 6.0f)
    CursorShape.OPEN_HAND -> CursorSpec(32f, 32f, 16.0f, 16.0f)
    CursorShape.CLOSED_HAND -> CursorSpec(30f, 30f, 15.0f, 15.0f)
    CursorShape.CROSSHAIR -> CursorSpec(30f, 30f, 15.0f, 15.0f)
    CursorShape.RESIZE_LEFT_RIGHT -> CursorSpec(34f, 24f, 17.0f, 12.0f)
    CursorShape.RESIZE_UP_DOWN -> CursorSpec(24f, 34f, 12.0f, 17.0f)
}

private fun DrawScope.drawCursorVector(shape: CursorShape, w: Float, h: Float, d: Float) {
    val outlineStroke = Stroke(width = 1.6f * d, cap = StrokeCap.Round, join = StrokeJoin.Round)
    val thinOutline = Stroke(width = 1.2f * d, cap = StrokeCap.Round, join = StrokeJoin.Round)

    when (shape) {
        CursorShape.ARROW -> {
            val path = Path().apply {
                moveTo(w * 0.19f, h * 0.17f)
                lineTo(w * 0.19f, h * 0.72f)
                lineTo(w * 0.34f, h * 0.57f)
                lineTo(w * 0.45f, h * 0.79f)
                lineTo(w * 0.55f, h * 0.74f)
                lineTo(w * 0.44f, h * 0.53f)
                lineTo(w * 0.64f, h * 0.52f)
                close()
            }
            drawPath(path, Color.Black)
            drawPath(path, Color.White, style = outlineStroke)
        }
        CursorShape.I_BEAM -> {
            val cx = w * 0.5f
            drawLine(Color.White, Offset(cx, h * 0.18f), Offset(cx, h * 0.82f), 3.0f * d, StrokeCap.Round)
            drawLine(Color.White, Offset(cx - 4.5f * d, h * 0.18f), Offset(cx + 4.5f * d, h * 0.18f), 2.8f * d, StrokeCap.Round)
            drawLine(Color.White, Offset(cx - 4.5f * d, h * 0.82f), Offset(cx + 4.5f * d, h * 0.82f), 2.8f * d, StrokeCap.Round)
            drawLine(Color.Black, Offset(cx, h * 0.20f), Offset(cx, h * 0.80f), 1.4f * d, StrokeCap.Round)
            drawLine(Color.Black, Offset(cx - 4f * d, h * 0.18f), Offset(cx + 4f * d, h * 0.18f), 1.3f * d, StrokeCap.Round)
            drawLine(Color.Black, Offset(cx - 4f * d, h * 0.82f), Offset(cx + 4f * d, h * 0.82f), 1.3f * d, StrokeCap.Round)
        }
        CursorShape.POINTING_HAND -> {
            val path = Path().apply {
                moveTo(w * 0.39f, h * 0.18f)
                lineTo(w * 0.39f, h * 0.50f)
                lineTo(w * 0.28f, h * 0.44f)
                lineTo(w * 0.22f, h * 0.52f)
                lineTo(w * 0.36f, h * 0.78f)
                lineTo(w * 0.68f, h * 0.78f)
                lineTo(w * 0.74f, h * 0.48f)
                lineTo(w * 0.50f, h * 0.44f)
                lineTo(w * 0.50f, h * 0.18f)
                close()
            }
            drawPath(path, Color.White)
            drawPath(path, Color.Black, style = thinOutline)
        }
        CursorShape.OPEN_HAND -> {
            drawRoundRect(
                color = Color.White,
                topLeft = Offset(w * 0.24f, h * 0.34f),
                size = Size(w * 0.52f, h * 0.46f),
                cornerRadius = CornerRadius(6f * d),
            )
            drawRoundRect(
                color = Color.Black,
                topLeft = Offset(w * 0.24f, h * 0.34f),
                size = Size(w * 0.52f, h * 0.46f),
                cornerRadius = CornerRadius(6f * d),
                style = thinOutline,
            )
            listOf(0.32f, 0.45f, 0.58f, 0.70f).forEachIndexed { idx, fx ->
                val top = if (idx == 1 || idx == 2) h * 0.18f else h * 0.24f
                drawLine(Color.White, Offset(w * fx, h * 0.42f), Offset(w * fx, top), 3.6f * d, StrokeCap.Round)
                drawLine(Color.Black, Offset(w * fx, h * 0.42f), Offset(w * fx, top), 1.4f * d, StrokeCap.Round)
            }
        }
        CursorShape.CLOSED_HAND -> {
            drawRoundRect(
                color = Color.White,
                topLeft = Offset(w * 0.22f, h * 0.32f),
                size = Size(w * 0.56f, h * 0.46f),
                cornerRadius = CornerRadius(7f * d),
            )
            drawRoundRect(
                color = Color.Black,
                topLeft = Offset(w * 0.22f, h * 0.32f),
                size = Size(w * 0.56f, h * 0.46f),
                cornerRadius = CornerRadius(7f * d),
                style = thinOutline,
            )
            drawLine(Color.Black, Offset(w * 0.30f, h * 0.48f), Offset(w * 0.70f, h * 0.48f), 1.1f * d, StrokeCap.Round)
        }
        CursorShape.CROSSHAIR -> {
            val cx = w * 0.5f
            val cy = h * 0.5f
            drawLine(Color.White, Offset(cx, 3f * d), Offset(cx, h - 3f * d), 3.2f * d, StrokeCap.Round)
            drawLine(Color.White, Offset(3f * d, cy), Offset(w - 3f * d, cy), 3.2f * d, StrokeCap.Round)
            drawLine(Color.Black, Offset(cx, 3f * d), Offset(cx, h - 3f * d), 1.2f * d, StrokeCap.Round)
            drawLine(Color.Black, Offset(3f * d, cy), Offset(w - 3f * d, cy), 1.2f * d, StrokeCap.Round)
        }
        CursorShape.RESIZE_LEFT_RIGHT -> {
            val cy = h * 0.5f
            val path = Path().apply {
                moveTo(3f * d, cy)
                lineTo(11f * d, cy - 5.5f * d)
                lineTo(11f * d, cy - 2f * d)
                lineTo(w - 11f * d, cy - 2f * d)
                lineTo(w - 11f * d, cy - 5.5f * d)
                lineTo(w - 3f * d, cy)
                lineTo(w - 11f * d, cy + 5.5f * d)
                lineTo(w - 11f * d, cy + 2f * d)
                lineTo(11f * d, cy + 2f * d)
                lineTo(11f * d, cy + 5.5f * d)
                close()
            }
            drawPath(path, Color.Black)
            drawPath(path, Color.White, style = thinOutline)
        }
        CursorShape.RESIZE_UP_DOWN -> {
            val cx = w * 0.5f
            val path = Path().apply {
                moveTo(cx, 3f * d)
                lineTo(cx - 5.5f * d, 11f * d)
                lineTo(cx - 2f * d, 11f * d)
                lineTo(cx - 2f * d, h - 11f * d)
                lineTo(cx - 5.5f * d, h - 11f * d)
                lineTo(cx, h - 3f * d)
                lineTo(cx + 5.5f * d, h - 11f * d)
                lineTo(cx + 2f * d, h - 11f * d)
                lineTo(cx + 2f * d, 11f * d)
                lineTo(cx + 5.5f * d, 11f * d)
                close()
            }
            drawPath(path, Color.Black)
            drawPath(path, Color.White, style = thinOutline)
        }
    }
}
