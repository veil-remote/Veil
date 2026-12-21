package com.veil.android

import com.veil.android.ui.session.SessionDockKeyboardPolicy
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class SessionDockKeyboardPolicyTest {
    @Test
    fun `portrait bottom bar shows after Terminal to Browser switch once drawer closes without keyboard`() {
        assertTrue(
            SessionDockKeyboardPolicy.shouldShowPortraitBottomBar(
                drawerOpen = false,
                portraitGrabberDragging = false,
                keyboardVisible = false,
            ),
        )

        // Drawer open hides floating portrait dock bar unless user is actively dragging the grabber.
        assertFalse(
            SessionDockKeyboardPolicy.shouldShowPortraitBottomBar(
                drawerOpen = true,
                portraitGrabberDragging = false,
                keyboardVisible = false,
            ),
        )
        assertTrue(
            SessionDockKeyboardPolicy.shouldShowPortraitBottomBar(
                drawerOpen = true,
                portraitGrabberDragging = true,
                keyboardVisible = false,
            ),
        )

        // Active keyboard hides bottom bar while IME is up.
        assertFalse(
            SessionDockKeyboardPolicy.shouldShowPortraitBottomBar(
                drawerOpen = false,
                portraitGrabberDragging = false,
                keyboardVisible = true,
            ),
        )
    }

    @Test
    fun `blocking overlays and inactive session always dismiss keyboard intent`() {
        assertFalse(
            SessionDockKeyboardPolicy.shouldDismissKeyboardForOverlay(
                isActiveSession = true,
                drawerOpen = false,
                portraitGrabberDragging = false,
                showReconnectingCard = false,
                editingShortcutSlot = false,
            ),
        )
        assertTrue(
            SessionDockKeyboardPolicy.shouldDismissKeyboardForOverlay(
                isActiveSession = false,
                drawerOpen = false,
                portraitGrabberDragging = false,
                showReconnectingCard = false,
                editingShortcutSlot = false,
            ),
        )
        assertTrue(
            SessionDockKeyboardPolicy.shouldDismissKeyboardForOverlay(
                isActiveSession = true,
                drawerOpen = true,
                portraitGrabberDragging = false,
                showReconnectingCard = false,
                editingShortcutSlot = false,
            ),
        )
        assertTrue(
            SessionDockKeyboardPolicy.shouldDismissKeyboardForOverlay(
                isActiveSession = true,
                drawerOpen = false,
                portraitGrabberDragging = true,
                showReconnectingCard = false,
                editingShortcutSlot = false,
            ),
        )
        assertTrue(
            SessionDockKeyboardPolicy.shouldDismissKeyboardForOverlay(
                isActiveSession = true,
                drawerOpen = false,
                portraitGrabberDragging = false,
                showReconnectingCard = true,
                editingShortcutSlot = false,
            ),
        )
        assertTrue(
            SessionDockKeyboardPolicy.shouldDismissKeyboardForOverlay(
                isActiveSession = true,
                drawerOpen = false,
                portraitGrabberDragging = false,
                showReconnectingCard = false,
                editingShortcutSlot = true,
            ),
        )
    }

    @Test
    fun `ime attachment recovery awaits only when soft keyboard expected with zero ime inset`() {
        assertEquals(750L, SessionDockKeyboardPolicy.IME_ATTACH_RECOVERY_TIMEOUT_MS)

        // Software keyboard expected, but IME never appeared (imeBottomPx == 0) -> triggers recovery watchdog.
        assertTrue(
            SessionDockKeyboardPolicy.shouldAwaitImeAttachment(
                keyboardVisible = true,
                imeBottomPx = 0,
                hardwareKeyboardAttached = false,
                editingShortcutSlot = false,
            ),
        )

        // IME visibly raised -> healthy, do not recover/dismiss.
        assertFalse(
            SessionDockKeyboardPolicy.shouldAwaitImeAttachment(
                keyboardVisible = true,
                imeBottomPx = 680,
                hardwareKeyboardAttached = false,
                editingShortcutSlot = false,
            ),
        )

        // Hardware keyboard attached -> imeBottomPx == 0 is expected (floating bar only).
        assertFalse(
            SessionDockKeyboardPolicy.shouldAwaitImeAttachment(
                keyboardVisible = true,
                imeBottomPx = 0,
                hardwareKeyboardAttached = true,
                editingShortcutSlot = false,
            ),
        )

        // Shortcut slot modal owns its own focus.
        assertFalse(
            SessionDockKeyboardPolicy.shouldAwaitImeAttachment(
                keyboardVisible = true,
                imeBottomPx = 0,
                hardwareKeyboardAttached = false,
                editingShortcutSlot = true,
            ),
        )

        // Keyboard already hidden.
        assertFalse(
            SessionDockKeyboardPolicy.shouldAwaitImeAttachment(
                keyboardVisible = false,
                imeBottomPx = 0,
                hardwareKeyboardAttached = false,
                editingShortcutSlot = false,
            ),
        )
    }
}
