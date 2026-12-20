package com.veil.android.input

import com.veil.protocol.MagnifyPhase
import com.veil.protocol.ScrollGesturePhase

enum class GesturePhase {
    BEGAN,
    CHANGED,
    ENDED,
    CANCELLED,
}

enum class HapticStyle {
    LIGHT,
    MEDIUM,
}

enum class CursorVisualStyle {
    HIDDEN,
    TRACKPAD_HOVER,
    TRACKPAD_CLICK,
    TRACKPAD_DRAG,
    TOUCH_TAP,
    TOUCH_LONG_PRESS,
    TOUCH_DRAG,
}

data class Point2D(val x: Double, val y: Double) {
    companion object {
        val ZERO = Point2D(0.0, 0.0)
    }
}

data class Size2D(val width: Double, val height: Double)

data class Rect2D(val left: Double, val top: Double, val width: Double, val height: Double) {
    val right: Double get() = left + width
    val bottom: Double get() = top + height
    fun contains(point: Point2D): Boolean =
        point.x >= left && point.x <= right && point.y >= top && point.y <= bottom
}

sealed interface GestureAction {
    data class Pointer(val x: Double, val y: Double, val buttons: Int) : GestureAction
    data class DelayedPointerRelease(val x: Double, val y: Double, val delayMs: Int) : GestureAction
    data class Scroll(
        val x: Double,
        val y: Double,
        val dx: Double,
        val dy: Double,
        val phase: ScrollGesturePhase,
    ) : GestureAction

    data class Magnify(
        val x: Double,
        val y: Double,
        val amount: Double,
        val phase: MagnifyPhase,
    ) : GestureAction

    data class KeyCombo(val modifiers: List<UInt>, val keysym: UInt) : GestureAction
    data class Haptic(val style: HapticStyle) : GestureAction
    data class CursorVisual(
        val normalized: Point2D,
        val style: CursorVisualStyle,
        val visible: Boolean,
    ) : GestureAction
}
