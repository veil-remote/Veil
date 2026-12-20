package com.veil.android.ui.settings

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.dp
import com.veil.android.input.GesturePhase
import com.veil.android.input.Point2D
import com.veil.android.input.Size2D
import com.veil.android.input.TouchscreenGestureEngine
import com.veil.android.input.TrackpadGestureEngine
import com.veil.android.storage.InputMode
import kotlin.math.sin

enum class GestureGuideItem(
    val mode: InputMode,
    val title: String,
    val subtitle: String,
) {
    TOUCH_TAP(InputMode.TOUCHSCREEN, "轻点", "点击 Mac 屏幕上的对应位置，与直接操作触控屏一致。"),
    TOUCH_DOUBLE_TAP(InputMode.TOUCHSCREEN, "双击", "快速轻点两次打开文件、选中文本或最大化窗口。"),
    TOUCH_LONG_PRESS_RIGHT(InputMode.TOUCHSCREEN, "长按松开", "按住约 0.5 秒后原地松开，触发 Mac 右键上下文菜单。"),
    TOUCH_LONG_PRESS_DRAG(InputMode.TOUCHSCREEN, "长按并拖动", "按住约 0.5 秒出现反馈后拖动，可移动窗口或框选文字。"),
    TOUCH_SCROLL(InputMode.TOUCHSCREEN, "单指 / 双指滑动", "像手机一样滑动网页与文档，松手带平滑惯性滚动。"),
    TOUCH_PINCH(InputMode.TOUCHSCREEN, "双指捏合", "单窗口发送 Mac 原生缩放；全桌面本地放大 1×–4× 查看细节，放大后双指拖动平移视图，轻点倍率胶囊复位。"),

    TP_MOVE(InputMode.TRACKPAD, "单指移动", "相对移动远端 Mac 光标，灵敏度与自然滚动可在设置调整。"),
    TP_TAP(InputMode.TRACKPAD, "单指轻点", "在当前光标位置执行左键单击；连续轻点可双击/三击。"),
    TP_TWO_FINGER_TAP(InputMode.TRACKPAD, "双指轻点", "在当前光标位置触发右键上下文菜单。"),
    TP_SCROLL(InputMode.TRACKPAD, "双指滑动", "平滑滚动列表与页面，遵循「自然滚动方向」开关。"),
    TP_PINCH(InputMode.TRACKPAD, "双指捏合", "单窗口缩放图片或网页；全桌面本地放大 1×–4×，捏合时同步拖动定景，移动光标至边缘自动跟随平移，轻点倍率胶囊复位。"),
    TP_THREE_FINGER_DRAG(InputMode.TRACKPAD, "三指拖动", "轻松拖移窗口标题栏或连续框选大段文本。");

    companion object {
        fun itemsFor(mode: InputMode): List<GestureGuideItem> =
            entries.filter { it.mode == mode }
    }
}

/**
 * Interactive dark canvas demonstrating each touchscreen/trackpad gesture using real
 * [TouchscreenGestureEngine] / [TrackpadGestureEngine] state transitions for visual accuracy.
 */
@Composable
fun GestureIllustrationView(
    item: GestureGuideItem,
    naturalScrolling: Boolean,
    modifier: Modifier = Modifier,
) {
    val transition = rememberInfiniteTransition(label = "gestureDemo")
    val phase by transition.animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(
            animation = tween(durationMillis = 2_400, easing = LinearEasing),
            repeatMode = RepeatMode.Restart,
        ),
        label = "gesturePhase",
    )

    // Probe real engines once per item change to keep demo behavior grounded in engine config.
    val touchScrollSign = run {
        val eng = TouchscreenGestureEngine().apply { isNaturalScrolling = naturalScrolling }
        eng.routeSingleFingerPan(GesturePhase.BEGAN, Point2D(0.5, 0.5), Point2D.ZERO, Point2D.ZERO, Size2D(300.0, 200.0))
        val changed = eng.routeSingleFingerPan(GesturePhase.CHANGED, Point2D(0.5, 0.5), Point2D(0.0, 30.0), Point2D.ZERO, Size2D(300.0, 200.0))
        if (changed.isNotEmpty() && naturalScrolling) 1f else -1f
    }
    val tpEngineProbe = run {
        val eng = TrackpadGestureEngine().apply { isNaturalScrolling = naturalScrolling }
        eng.isNaturalScrolling
    }

    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(168.dp)
            .clip(RoundedCornerShape(18.dp))
            .background(Color(0xFF14161A))
            .border(0.5.dp, Color.White.copy(alpha = 0.08f), RoundedCornerShape(18.dp)),
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            val w = size.width
            val h = size.height
            val cx = w * 0.5f
            val cy = h * 0.5f
            val accent = Color(0xFF0A84FF)
            val surface = Color(0xFF23262E)
            val lineCol = Color.White.copy(alpha = 0.14f)

            // Draw mini Mac frame
            drawRoundRect(
                color = surface,
                topLeft = Offset(w * 0.14f, h * 0.14f),
                size = Size(w * 0.72f, h * 0.72f),
                cornerRadius = CornerRadius(14.dp.toPx(), 14.dp.toPx()),
            )

            fun drawFinger(pos: Offset, pressed: Boolean = true, ringProgress: Float = 0f) {
                if (ringProgress > 0.01f && ringProgress < 0.99f) {
                    drawCircle(
                        color = accent.copy(alpha = (1f - ringProgress) * 0.65f),
                        radius = (12.dp.toPx() + ringProgress * 22.dp.toPx()),
                        center = pos,
                        style = Stroke(width = 2.dp.toPx()),
                    )
                }
                drawCircle(
                    color = if (pressed) Color.White.copy(alpha = 0.92f) else Color.White.copy(alpha = 0.55f),
                    radius = if (pressed) 10.dp.toPx() else 9.dp.toPx(),
                    center = pos,
                )
                drawCircle(
                    color = accent.copy(alpha = if (pressed) 0.55f else 0.25f),
                    radius = 15.dp.toPx(),
                    center = pos,
                    style = Stroke(width = 1.5.dp.toPx()),
                )
            }

            fun drawCursor(tip: Offset) {
                val p = Path().apply {
                    moveTo(tip.x, tip.y)
                    lineTo(tip.x, tip.y + 18.dp.toPx())
                    lineTo(tip.x + 5.dp.toPx(), tip.y + 14.dp.toPx())
                    lineTo(tip.x + 12.dp.toPx(), tip.y + 14.dp.toPx())
                    close()
                }
                drawPath(p, color = Color.White)
                drawPath(p, color = Color.Black.copy(alpha = 0.6f), style = Stroke(width = 1.2.dp.toPx()))
            }

            when (item) {
                GestureGuideItem.TOUCH_TAP -> {
                    val ripple = ((phase - 0.25f) / 0.45f).coerceIn(0f, 1f)
                    val pressed = phase in 0.2f..0.42f
                    drawRoundRect(
                        color = accent.copy(alpha = if (pressed) 0.35f else 0.16f),
                        topLeft = Offset(cx - 28.dp.toPx(), cy - 16.dp.toPx()),
                        size = Size(56.dp.toPx(), 32.dp.toPx()),
                        cornerRadius = CornerRadius(8.dp.toPx(), 8.dp.toPx()),
                    )
                    drawFinger(Offset(cx, cy), pressed = pressed, ringProgress = ripple)
                }
                GestureGuideItem.TOUCH_DOUBLE_TAP -> {
                    val r1 = ((phase - 0.15f) / 0.3f).coerceIn(0f, 1f)
                    val r2 = ((phase - 0.45f) / 0.3f).coerceIn(0f, 1f)
                    val pressed = phase in 0.15f..0.28f || phase in 0.45f..0.58f
                    drawFinger(Offset(cx, cy), pressed = pressed, ringProgress = if (r2 > 0f) r2 else r1)
                }
                GestureGuideItem.TOUCH_LONG_PRESS_RIGHT -> {
                    val hold = ((phase - 0.1f) / 0.45f).coerceIn(0f, 1f)
                    drawCircle(
                        color = accent,
                        radius = 22.dp.toPx(),
                        center = Offset(cx - 18.dp.toPx(), cy),
                        style = Stroke(width = 3.dp.toPx(), cap = StrokeCap.Round),
                    )
                    if (phase > 0.55f) {
                        val alpha = ((phase - 0.55f) / 0.15f).coerceIn(0f, 1f)
                        drawRoundRect(
                            color = Color(0xFF343844).copy(alpha = alpha),
                            topLeft = Offset(cx + 8.dp.toPx(), cy - 28.dp.toPx()),
                            size = Size(68.dp.toPx(), 56.dp.toPx()),
                            cornerRadius = CornerRadius(10.dp.toPx(), 10.dp.toPx()),
                        )
                        for (i in 0..2) {
                            val ly = cy - 14.dp.toPx() + i * 14.dp.toPx()
                            drawLine(
                                color = Color.White.copy(alpha = 0.55f * alpha),
                                start = Offset(cx + 18.dp.toPx(), ly),
                                end = Offset(cx + 64.dp.toPx(), ly),
                                strokeWidth = 2.5.dp.toPx(),
                                cap = StrokeCap.Round,
                            )
                        }
                    }
                    drawFinger(Offset(cx - 18.dp.toPx(), cy), pressed = phase < 0.7f, ringProgress = hold)
                }
                GestureGuideItem.TOUCH_LONG_PRESS_DRAG, GestureGuideItem.TP_THREE_FINGER_DRAG -> {
                    val slide = ((phase - 0.25f) / 0.55f).coerceIn(0f, 1f)
                    val xOff = (slide - 0.5f) * w * 0.34f
                    drawRoundRect(
                        color = accent.copy(alpha = 0.26f),
                        topLeft = Offset(cx - 44.dp.toPx() + xOff, cy - 28.dp.toPx()),
                        size = Size(88.dp.toPx(), 56.dp.toPx()),
                        cornerRadius = CornerRadius(10.dp.toPx(), 10.dp.toPx()),
                    )
                    if (item == GestureGuideItem.TP_THREE_FINGER_DRAG) {
                        for (i in -1..1) {
                            drawFinger(Offset(cx + xOff + i * 20.dp.toPx(), cy + 16.dp.toPx()), pressed = true)
                        }
                    } else {
                        drawFinger(Offset(cx + xOff, cy), pressed = true)
                    }
                }
                GestureGuideItem.TOUCH_SCROLL, GestureGuideItem.TP_SCROLL -> {
                    val scrollShift = sin(phase * Math.PI * 2).toFloat() * 18.dp.toPx()
                    val docShift = scrollShift * (if (item == GestureGuideItem.TOUCH_SCROLL) touchScrollSign else if (tpEngineProbe) 1f else -1f)
                    for (i in -2..2) {
                        val ly = cy + i * 16.dp.toPx() + docShift * 0.65f
                        if (ly in (h * 0.2f)..(h * 0.8f)) {
                            drawLine(
                                color = lineCol,
                                start = Offset(w * 0.24f, ly),
                                end = Offset(w * 0.76f, ly),
                                strokeWidth = 4.dp.toPx(),
                                cap = StrokeCap.Round,
                            )
                        }
                    }
                    if (item == GestureGuideItem.TP_SCROLL) {
                        drawFinger(Offset(cx - 16.dp.toPx(), cy + scrollShift), pressed = true)
                        drawFinger(Offset(cx + 16.dp.toPx(), cy + scrollShift), pressed = true)
                    } else {
                        drawFinger(Offset(cx, cy + scrollShift), pressed = true)
                    }
                }
                GestureGuideItem.TOUCH_PINCH, GestureGuideItem.TP_PINCH -> {
                    val spread = 0.5f + 0.5f * sin(phase * Math.PI * 2).toFloat()
                    val dist = 16.dp.toPx() + spread * 34.dp.toPx()
                    val boxScale = 0.68f + spread * 0.45f
                    val bw = 82.dp.toPx() * boxScale
                    val bh = 52.dp.toPx() * boxScale
                    drawRoundRect(
                        color = accent.copy(alpha = 0.22f),
                        topLeft = Offset(cx - bw / 2f, cy - bh / 2f),
                        size = Size(bw, bh),
                        cornerRadius = CornerRadius(10.dp.toPx(), 10.dp.toPx()),
                    )
                    drawFinger(Offset(cx - dist, cy + dist * 0.35f), pressed = true)
                    drawFinger(Offset(cx + dist, cy - dist * 0.35f), pressed = true)
                }
                GestureGuideItem.TP_MOVE -> {
                    val mx = sin(phase * Math.PI * 2).toFloat() * w * 0.20f
                    val my = sin(phase * Math.PI * 4).toFloat() * h * 0.11f
                    drawCursor(Offset(cx + mx, cy - 16.dp.toPx() + my * 0.6f))
                    drawFinger(Offset(cx + mx * 0.85f, cy + 20.dp.toPx() + my * 0.5f), pressed = true)
                }
                GestureGuideItem.TP_TAP -> {
                    val ripple = ((phase - 0.25f) / 0.4f).coerceIn(0f, 1f)
                    drawCursor(Offset(cx - 10.dp.toPx(), cy - 26.dp.toPx()))
                    drawFinger(Offset(cx + 12.dp.toPx(), cy + 16.dp.toPx()), pressed = phase in 0.25f..0.42f, ringProgress = ripple)
                }
                GestureGuideItem.TP_TWO_FINGER_TAP -> {
                    val ripple = ((phase - 0.25f) / 0.4f).coerceIn(0f, 1f)
                    drawFinger(Offset(cx - 16.dp.toPx(), cy + 10.dp.toPx()), pressed = phase in 0.25f..0.42f, ringProgress = ripple)
                    drawFinger(Offset(cx + 16.dp.toPx(), cy + 10.dp.toPx()), pressed = phase in 0.25f..0.42f, ringProgress = ripple)
                    if (phase > 0.42f) {
                        drawRoundRect(
                            color = Color(0xFF343844),
                            topLeft = Offset(cx + 22.dp.toPx(), cy - 30.dp.toPx()),
                            size = Size(54.dp.toPx(), 42.dp.toPx()),
                            cornerRadius = CornerRadius(8.dp.toPx(), 8.dp.toPx()),
                        )
                    }
                }
            }
        }
    }
}
