package com.veil.android

import com.veil.android.input.AutoKeyboardFocusStateMachine
import com.veil.android.input.AutoKeyboardFocusStateMachine.Action
import com.veil.android.session.TextInputEventKind
import com.veil.protocol.TextInputState
import com.veil.protocol.WireRect
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class AutoKeyboardFocusStateMachineTest {
    private val fieldA = TextInputState(frame = WireRect(0.1, 0.2, 0.5, 0.05), caret = null)
    private val fieldANear = TextInputState(frame = WireRect(0.105, 0.205, 0.5, 0.05), caret = null)
    private val fieldB = TextInputState(frame = WireRect(0.1, 0.6, 0.5, 0.05), caret = null)

    @Test
    fun `focus shows keyboard when enabled and respects disabled and hardware keyboard`() {
        val machine = AutoKeyboardFocusStateMachine()
        val disabled = machine.evaluateTextInputEvent(
            sequence = 1L,
            kind = TextInputEventKind.FOCUS,
            textInputState = fieldA,
            keyboardVisible = false,
            autoShowEnabled = false,
            blockedByOverlayOrLock = false,
            hardwareKeyboardAttached = false,
            nowMs = 1_000L,
        )
        assertEquals(Action.NONE, disabled.action)
        assertEquals("DISABLED_BY_SETTING", disabled.reason)

        val hw = machine.evaluateTextInputEvent(
            sequence = 2L,
            kind = TextInputEventKind.FOCUS,
            textInputState = fieldA,
            keyboardVisible = false,
            autoShowEnabled = true,
            blockedByOverlayOrLock = false,
            hardwareKeyboardAttached = true,
            nowMs = 1_100L,
        )
        assertEquals(Action.NONE, hw.action)
        assertEquals("HARDWARE_KEYBOARD_ATTACHED", hw.reason)

        val show = machine.evaluateTextInputEvent(
            sequence = 3L,
            kind = TextInputEventKind.FOCUS,
            textInputState = fieldA,
            keyboardVisible = false,
            autoShowEnabled = true,
            blockedByOverlayOrLock = false,
            hardwareKeyboardAttached = false,
            nowMs = 1_200L,
        )
        assertEquals(Action.SHOW, show.action)
        assertTrue(machine.isAutoOpened)

        // Duplicate sequence never re-triggers
        val dup = machine.evaluateTextInputEvent(
            sequence = 3L,
            kind = TextInputEventKind.FOCUS,
            textInputState = fieldA,
            keyboardVisible = false,
            autoShowEnabled = true,
            blockedByOverlayOrLock = false,
            hardwareKeyboardAttached = false,
            nowMs = 1_300L,
        )
        assertEquals(Action.NONE, dup.action)
        assertEquals("DUPLICATE_SEQ", dup.reason)
    }

    @Test
    fun `blur schedules debounced hide and moved cancels it without re-showing`() {
        val machine = AutoKeyboardFocusStateMachine()
        assertEquals(
            Action.SHOW,
            machine.evaluateTextInputEvent(1L, TextInputEventKind.FOCUS, fieldA, false, true, false, false, 1_000L).action,
        )
        val blur = machine.evaluateTextInputEvent(2L, TextInputEventKind.FOCUS, null, true, true, false, false, 1_200L)
        assertEquals(Action.SCHEDULE_HIDE, blur.action)
        assertTrue(machine.isPendingBlurHide)

        // MOVED cancels pending hide without requesting SHOW
        val moved = machine.evaluateTextInputEvent(3L, TextInputEventKind.MOVED, fieldA, true, true, false, false, 1_300L)
        assertEquals(Action.CANCEL_SCHEDULED_HIDE, moved.action)
        assertFalse(machine.isPendingBlurHide)

        // Fresh blur commits hide cleanly
        assertEquals(
            Action.SCHEDULE_HIDE,
            machine.evaluateTextInputEvent(4L, TextInputEventKind.FOCUS, null, true, true, false, false, 1_500L).action,
        )
        assertTrue(machine.commitScheduledBlurHide(null, keyboardVisible = true, autoShowEnabled = true))
        assertFalse(machine.isAutoOpened)
    }

    @Test
    fun `manual dismiss suppresses same frame within 2500ms but switching fields or tapping clears it`() {
        val machine = AutoKeyboardFocusStateMachine()
        assertEquals(
            Action.SHOW,
            machine.evaluateTextInputEvent(1L, TextInputEventKind.FOCUS, fieldA, false, true, false, false, 1_000L).action,
        )
        machine.noteManualKeyboardDismiss(fieldA, nowMs = 2_000L)

        // Same frame within cooldown -> suppressed
        val suppressed = machine.evaluateTextInputEvent(2L, TextInputEventKind.FOCUS, fieldANear, false, true, false, false, 3_500L)
        assertEquals(Action.NONE, suppressed.action)
        assertEquals("SUPPRESSED_SAME_FRAME_COOLDOWN", suppressed.reason)

        // Switching to fieldB clears suppression immediately
        val switched = machine.evaluateTextInputEvent(3L, TextInputEventKind.FOCUS, fieldB, false, true, false, false, 3_600L)
        assertEquals(Action.SHOW, switched.action)

        // Dismiss again, then simulate user tapping canvas -> re-tap same field shows immediately
        machine.noteManualKeyboardDismiss(fieldB, nowMs = 4_000L)
        machine.noteUserCanvasTap()
        val retapped = machine.evaluateTextInputEvent(4L, TextInputEventKind.FOCUS, fieldB, false, true, false, false, 4_200L)
        assertEquals(Action.SHOW, retapped.action)
    }

    @Test
    fun `manual keyboard opened while unfocused is protected from blur hide`() {
        val machine = AutoKeyboardFocusStateMachine()
        machine.noteManualKeyboardShow(textInputState = null)
        val blur = machine.evaluateTextInputEvent(1L, TextInputEventKind.FOCUS, null, true, true, false, false, 1_000L)
        assertEquals(Action.NONE, blur.action)
        assertEquals("PROTECT_MANUAL_KEYBOARD", blur.reason)
    }
}
