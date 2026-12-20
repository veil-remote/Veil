package com.veil.protocol

import java.io.ByteArrayOutputStream

/** Pointer button bitmask carried by [InputEvent.Pointer] and [InputEvent.Stylus]. */
object PointerButtons {
    const val NONE: Int = 0
    const val LEFT: Int = 1 shl 0
    const val RIGHT: Int = 1 shl 1
    const val MIDDLE: Int = 1 shl 2
    const val KNOWN_MASK: Int = 0b111
}

enum class ScrollGesturePhase(val rawValue: Int) {
    BEGAN(0),
    CHANGED(1),
    ENDED(2),
    MOMENTUM_BEGAN(3),
    MOMENTUM(4),
    MOMENTUM_ENDED(5);

    companion object {
        fun fromRawValue(value: Int): ScrollGesturePhase? = entries.firstOrNull { it.rawValue == value }
    }
}

enum class MagnifyPhase(val rawValue: Int) {
    BEGAN(0),
    CHANGED(1),
    ENDED(2);

    companion object {
        fun fromRawValue(value: Int): MagnifyPhase? = entries.firstOrNull { it.rawValue == value }
    }
}

enum class StylusPhase(val rawValue: Int) {
    HOVER(0),
    DOWN(1),
    MOVE(2),
    UP(3),
    CANCELLED(4),
    EXIT(5);

    companion object {
        fun fromRawValue(value: Int): StylusPhase? = entries.firstOrNull { it.rawValue == value }
    }
}

/**
 * Binary input event sent on [RelayChannel.INPUT] (`Protocol/v1.md` §8).
 * Positions are normalized fractions of the session display (`0..1`).
 */
sealed interface InputEvent {
    data class Pointer(
        val x: Double,
        val y: Double,
        val buttons: Int,
    ) : InputEvent

    data class Scroll(
        val x: Double,
        val y: Double,
        val dx: Double,
        val dy: Double,
        val phase: ScrollGesturePhase,
    ) : InputEvent

    data class Magnify(
        val x: Double,
        val y: Double,
        val amount: Double,
        val phase: MagnifyPhase,
    ) : InputEvent

    data class Key(
        val keysym: UInt,
        val down: Boolean,
    ) : InputEvent

    data class Stylus(
        val x: Double,
        val y: Double,
        val pressure: Float,
        val tiltX: Float,
        val tiltY: Float,
        val buttons: Int,
        val phase: StylusPhase,
    ) : InputEvent

    fun encode(): ByteArray {
        val out = ByteArrayOutputStream(23)
        when (this) {
            is Pointer -> {
                out.writeU8(1)
                out.writeF32(x.toFloat())
                out.writeF32(y.toFloat())
                out.writeU8(buttons)
            }
            is Scroll -> {
                out.writeU8(2)
                out.writeF32(x.toFloat())
                out.writeF32(y.toFloat())
                out.writeF32(dx.toFloat())
                out.writeF32(dy.toFloat())
                out.writeU8(phase.rawValue)
            }
            is Magnify -> {
                out.writeU8(3)
                out.writeF32(x.toFloat())
                out.writeF32(y.toFloat())
                out.writeF32(amount.toFloat())
                out.writeU8(phase.rawValue)
            }
            is Key -> {
                out.writeU8(4)
                out.writeU32(keysym)
                out.writeU8(if (down) 1 else 0)
            }
            is Stylus -> {
                out.writeU8(5)
                out.writeF32(x.toFloat())
                out.writeF32(y.toFloat())
                out.writeF32(pressure)
                out.writeF32(tiltX)
                out.writeF32(tiltY)
                out.writeU8(buttons)
                out.writeU8(phase.rawValue)
            }
        }
        return out.toByteArray()
    }

    companion object {
        fun decode(payload: ByteArray): InputEvent {
            val reader = WireReader(payload, RelayChannel.INPUT)
            return when (reader.readU8().toInt()) {
                1 -> {
                    val x = reader.readF32AsDouble()
                    val y = reader.readF32AsDouble()
                    val buttons = reader.readU8().toInt()
                    reader.finish()
                    if ((buttons and PointerButtons.KNOWN_MASK.inv()) != 0) throw WireException(RelayChannel.INPUT)
                    Pointer(x = x, y = y, buttons = buttons)
                }
                2 -> {
                    val x = reader.readF32AsDouble()
                    val y = reader.readF32AsDouble()
                    val dx = reader.readF32AsDouble()
                    val dy = reader.readF32AsDouble()
                    val phase = ScrollGesturePhase.fromRawValue(reader.readU8().toInt())
                        ?: throw WireException(RelayChannel.INPUT)
                    reader.finish()
                    Scroll(x = x, y = y, dx = dx, dy = dy, phase = phase)
                }
                3 -> {
                    val x = reader.readF32AsDouble()
                    val y = reader.readF32AsDouble()
                    val amount = reader.readF32AsDouble()
                    val phase = MagnifyPhase.fromRawValue(reader.readU8().toInt())
                        ?: throw WireException(RelayChannel.INPUT)
                    reader.finish()
                    Magnify(x = x, y = y, amount = amount, phase = phase)
                }
                4 -> {
                    val keysym = reader.readU32()
                    val down = reader.readU8().toInt()
                    reader.finish()
                    if (down > 1) throw WireException(RelayChannel.INPUT)
                    Key(keysym = keysym, down = down == 1)
                }
                5 -> {
                    val x = reader.readF32AsDouble()
                    val y = reader.readF32AsDouble()
                    val pressure = reader.readF32()
                    val tiltX = reader.readF32()
                    val tiltY = reader.readF32()
                    val buttons = reader.readU8().toInt()
                    val phase = StylusPhase.fromRawValue(reader.readU8().toInt())
                        ?: throw WireException(RelayChannel.INPUT)
                    reader.finish()
                    if ((buttons and PointerButtons.KNOWN_MASK.inv()) != 0) throw WireException(RelayChannel.INPUT)
                    Stylus(
                        x = x,
                        y = y,
                        pressure = pressure,
                        tiltX = tiltX,
                        tiltY = tiltY,
                        buttons = buttons,
                        phase = phase,
                    )
                }
                else -> throw WireException(RelayChannel.INPUT)
            }
        }
    }
}
