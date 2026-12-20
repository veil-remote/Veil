package com.veil.android.input

import com.veil.android.storage.ShortcutAction
import com.veil.protocol.InputEvent
import com.veil.protocol.X11Keysyms

/**
 * Executes preset and custom macOS shortcut combos over [InputEvent.Key], tracking held modifiers
 * so disconnect/background/cancellation always releases every modifier key cleanly.
 */
class ShortcutExecutor(
    private val sendInput: (InputEvent) -> Unit,
    private val onToggleKeyboard: () -> Unit = {},
    private val onOpenAppLibrary: () -> Unit = {},
    private val onToggleHostMute: () -> Unit = {},
    private val onScreenshot: () -> Unit = {},
    private val onDisconnect: () -> Unit = {},
) {
    private val heldModifiers = LinkedHashSet<UInt>()

    @Synchronized
    fun execute(action: ShortcutAction) {
        when (action) {
            ShortcutAction.None -> Unit
            ShortcutAction.Keyboard -> onToggleKeyboard()
            ShortcutAction.AppLibrary -> onOpenAppLibrary()
            ShortcutAction.ToggleHostMute -> onToggleHostMute()
            ShortcutAction.Disconnect -> onDisconnect()
            ShortcutAction.Screenshot -> {
                onScreenshot()
                executeKeyCombo(
                    modifiers = listOf(X11Keysyms.SHIFT_LEFT, X11Keysyms.COMMAND_LEFT),
                    keysym = X11Keysyms.DIGIT_4,
                )
            }
            else -> {
                action.keyCombo?.let { (mods, key) ->
                    executeKeyCombo(mods, key)
                    return
                }
                action.singleKeyTap?.let { key ->
                    executeKeyCombo(emptyList(), key)
                }
            }
        }
    }

    @Synchronized
    fun executeKeyCombo(modifiers: List<UInt>, keysym: UInt) {
        val pressedMods = ArrayList<UInt>(modifiers.size)
        try {
            for (mod in modifiers) {
                heldModifiers.add(mod)
                pressedMods.add(mod)
                sendInput(InputEvent.Key(mod, down = true))
            }
            sendInput(InputEvent.Key(keysym, down = true))
            sendInput(InputEvent.Key(keysym, down = false))
        } finally {
            for (i in pressedMods.indices.reversed()) {
                val mod = pressedMods[i]
                heldModifiers.remove(mod)
                sendInput(InputEvent.Key(mod, down = false))
            }
        }
    }

    /** Releases every currently tracked modifier in reverse order (safe on disconnect/background). */
    @Synchronized
    fun releaseAllModifiers() {
        val snapshot = heldModifiers.toList().asReversed()
        heldModifiers.clear()
        for (mod in snapshot) {
            sendInput(InputEvent.Key(mod, down = false))
        }
    }

    @Synchronized
    fun heldModifierCount(): Int = heldModifiers.size
}
