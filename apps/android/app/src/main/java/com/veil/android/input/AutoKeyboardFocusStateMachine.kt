package com.veil.android.input

import com.veil.android.session.TextInputEventKind
import com.veil.protocol.TextInputState
import com.veil.protocol.WireRect
import kotlin.math.abs

/**
 * 1:1 Kotlin port of iOS `AutoKeyboardFocusStateMachine` (`AutoKeyboardFocusController.swift`).
 *
 * Manages automatic soft-keyboard show/hide decisions from host `TextInputFocus` / `TextInputMoved`
 * events with:
 * - Sequence deduplication so recomposition/replays never double-trigger
 * - `300ms` blur debounce (cancelled immediately by a new `FOCUS` or `MOVED` event)
 * - `2500ms` same-frame manual-dismiss cooldown (cleared when user switches fields or taps canvas)
 * - Protection of manually opened keyboards when no text field was focused (`manualWhileUnfocused`)
 */
class AutoKeyboardFocusStateMachine(
    val blurDebounceMs: Long = DEFAULT_BLUR_DEBOUNCE_MS,
    val manualDismissCooldownMs: Long = DEFAULT_MANUAL_DISMISS_COOLDOWN_MS,
    val sameFrameTolerance: Double = DEFAULT_SAME_FRAME_TOLERANCE,
) {
    enum class Action {
        NONE,
        SHOW,
        SCHEDULE_HIDE,
        CANCEL_SCHEDULED_HIDE,
    }

    data class Decision(
        val action: Action,
        val reason: String,
    )

    private var lastSequence: Long = -1L
    private var lastFocusedFrame: WireRect? = null
    private var suppressedFrame: WireRect? = null
    private var manualDismissedAtMs: Long = 0L
    private var keyboardAutoOpened: Boolean = false
    private var manualWhileUnfocused: Boolean = false
    private var pendingBlurHide: Boolean = false

    val isAutoOpened: Boolean get() = keyboardAutoOpened
    val isPendingBlurHide: Boolean get() = pendingBlurHide

    fun evaluateTextInputEvent(
        sequence: Long,
        kind: TextInputEventKind,
        textInputState: TextInputState?,
        keyboardVisible: Boolean,
        autoShowEnabled: Boolean,
        blockedByOverlayOrLock: Boolean,
        hardwareKeyboardAttached: Boolean,
        nowMs: Long,
    ): Decision {
        if (sequence == lastSequence) {
            return Decision(Action.NONE, "DUPLICATE_SEQ")
        }
        lastSequence = sequence

        if (kind == TextInputEventKind.NONE) {
            return Decision(Action.NONE, "KIND_NONE")
        }

        if (blockedByOverlayOrLock) {
            if (textInputState == null) {
                lastFocusedFrame = null
            }
            return Decision(Action.NONE, "BLOCKED_BY_OVERLAY")
        }

        // MOVED events only cancel a pending blur hide; they never pop the keyboard back up on their own.
        if (kind == TextInputEventKind.MOVED) {
            if (textInputState != null) {
                lastFocusedFrame = textInputState.frame
                if (pendingBlurHide) {
                    pendingBlurHide = false
                    return Decision(Action.CANCEL_SCHEDULED_HIDE, "MOVED_CANCELED_BLUR")
                }
            }
            return Decision(Action.NONE, "MOVED_IGNORED")
        }

        // Text field blurred / lost focus.
        if (textInputState == null) {
            lastFocusedFrame = null
            suppressedFrame = null
            if (!autoShowEnabled) {
                return Decision(Action.NONE, "DISABLED_BY_SETTING")
            }
            if (!keyboardVisible) {
                keyboardAutoOpened = false
                manualWhileUnfocused = false
                pendingBlurHide = false
                return Decision(Action.NONE, "BLUR_ALREADY_HIDDEN")
            }
            if (manualWhileUnfocused || !keyboardAutoOpened) {
                return Decision(Action.NONE, "PROTECT_MANUAL_KEYBOARD")
            }
            pendingBlurHide = true
            return Decision(Action.SCHEDULE_HIDE, "BLUR_SCHEDULE_HIDE")
        }

        // Text field gained focus (`FOCUS` with non-null `textInputState`).
        val incomingFrame = textInputState.frame
        val prevSuppressed = suppressedFrame
        lastFocusedFrame = incomingFrame

        if (pendingBlurHide) {
            pendingBlurHide = false
        }

        if (!autoShowEnabled) {
            return Decision(Action.NONE, "DISABLED_BY_SETTING")
        }
        if (hardwareKeyboardAttached) {
            return Decision(Action.NONE, "HARDWARE_KEYBOARD_ATTACHED")
        }

        // Check same-frame manual-dismiss suppression window.
        val cooldownActive = manualDismissedAtMs > 0L && (nowMs - manualDismissedAtMs) in 0 until manualDismissCooldownMs
        if (prevSuppressed != null) {
            if (isSameFrame(prevSuppressed, incomingFrame, sameFrameTolerance) && cooldownActive) {
                return Decision(Action.NONE, "SUPPRESSED_SAME_FRAME_COOLDOWN")
            }
            // User moved to a different text field or cooldown elapsed -> clear suppression.
            suppressedFrame = null
            manualDismissedAtMs = 0L
        } else if (cooldownActive && keyboardVisible) {
            return Decision(Action.NONE, "ALREADY_VISIBLE")
        }

        if (keyboardVisible) {
            manualWhileUnfocused = false
            return Decision(Action.CANCEL_SCHEDULED_HIDE, "ALREADY_VISIBLE")
        }

        keyboardAutoOpened = true
        manualWhileUnfocused = false
        return Decision(Action.SHOW, "TEXT_INPUT_FOCUSED")
    }

    /** Called after [blurDebounceMs] elapses on a scheduled blur hide. Returns true if IME should hide now. */
    fun commitScheduledBlurHide(
        textInputState: TextInputState?,
        keyboardVisible: Boolean,
        autoShowEnabled: Boolean,
    ): Boolean {
        if (!pendingBlurHide) return false
        pendingBlurHide = false
        if (!autoShowEnabled || textInputState != null || !keyboardVisible) return false
        if (manualWhileUnfocused || !keyboardAutoOpened) return false
        keyboardAutoOpened = false
        return true
    }

    fun noteManualKeyboardShow(textInputState: TextInputState?) {
        pendingBlurHide = false
        suppressedFrame = null
        manualDismissedAtMs = 0L
        keyboardAutoOpened = false
        manualWhileUnfocused = (textInputState == null)
    }

    fun noteManualKeyboardDismiss(
        textInputState: TextInputState?,
        nowMs: Long,
    ) {
        pendingBlurHide = false
        keyboardAutoOpened = false
        manualWhileUnfocused = false
        val frameToSuppress = textInputState?.frame ?: lastFocusedFrame
        if (frameToSuppress != null) {
            suppressedFrame = frameToSuppress
            manualDismissedAtMs = nowMs
        } else {
            suppressedFrame = null
            manualDismissedAtMs = 0L
        }
    }

    /** User intentionally tapped the remote canvas (e.g. re-tapping the same input after dismissing IME). */
    fun noteUserCanvasTap() {
        suppressedFrame = null
        manualDismissedAtMs = 0L
    }

    fun noteOverlayOrLockBlocked() {
        pendingBlurHide = false
    }

    fun noteAutoShowSettingChanged(enabled: Boolean) {
        if (!enabled) {
            pendingBlurHide = false
        }
    }

    fun reset() {
        lastSequence = -1L
        lastFocusedFrame = null
        suppressedFrame = null
        manualDismissedAtMs = 0L
        keyboardAutoOpened = false
        manualWhileUnfocused = false
        pendingBlurHide = false
    }

    companion object {
        const val DEFAULT_BLUR_DEBOUNCE_MS = 300L
        const val DEFAULT_MANUAL_DISMISS_COOLDOWN_MS = 2_500L
        const val DEFAULT_SAME_FRAME_TOLERANCE = 0.02

        fun isSameFrame(a: WireRect, b: WireRect, tolerance: Double = DEFAULT_SAME_FRAME_TOLERANCE): Boolean =
            abs(a.x - b.x) <= tolerance &&
                abs(a.y - b.y) <= tolerance &&
                abs(a.width - b.width) <= tolerance &&
                abs(a.height - b.height) <= tolerance
    }
}
