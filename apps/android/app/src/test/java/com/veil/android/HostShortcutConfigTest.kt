package com.veil.android

import com.veil.android.input.ShortcutExecutor
import com.veil.android.storage.CustomMacShortcut
import com.veil.android.storage.CustomShortcutKey
import com.veil.android.storage.HostShortcutConfig
import com.veil.android.storage.LauncherAssetCache
import com.veil.android.storage.ShortcutAction
import com.veil.android.storage.ShortcutModifiers
import com.veil.android.storage.ShortcutSlot
import com.veil.android.storage.ShortcutSlotCount
import com.veil.android.storage.TrustedHost
import com.veil.android.storage.TrustedHostStore
import com.veil.protocol.DesktopMode
import com.veil.protocol.InputEvent
import com.veil.protocol.X11Keysyms
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class HostShortcutConfigTest {
    @Test
    fun `default config has 2 slots and switching 2 to 4 preserves outer slots`() {
        val def = HostShortcutConfig()
        assertEquals(ShortcutSlotCount.TWO, def.slotCount)
        assertEquals(listOf(ShortcutSlot.TOP_INNER, ShortcutSlot.BOTTOM_INNER), def.activeSlots)
        assertEquals(ShortcutAction.Copy, def.actionFor(ShortcutSlot.TOP_INNER))
        assertEquals(ShortcutAction.Paste, def.actionFor(ShortcutSlot.BOTTOM_INNER))
        assertEquals(ShortcutAction.Undo, def.actionFor(ShortcutSlot.TOP_OUTER))
        assertEquals(ShortcutAction.AppSwitch, def.actionFor(ShortcutSlot.BOTTOM_OUTER))

        val customOuter = ShortcutAction.Custom(
            CustomMacShortcut(
                modifiers = ShortcutModifiers.CONTROL + ShortcutModifiers.OPTION + ShortcutModifiers.SHIFT + ShortcutModifiers.COMMAND,
                key = CustomShortcutKey.F12,
                customName = " 构建 ",
            ),
        )
        val expanded = def.updating(ShortcutSlotCount.FOUR).updating(ShortcutSlot.TOP_OUTER, customOuter)
        val collapsed = expanded.updating(ShortcutSlotCount.TWO)
        assertEquals(customOuter, collapsed.topOuterSlot)
        val reExpanded = collapsed.updating(ShortcutSlotCount.FOUR)
        assertEquals(customOuter, reExpanded.actionFor(ShortcutSlot.TOP_OUTER))
        assertEquals("⌃⌥⇧⌘F12", customOuter.keycapLabel)
    }

    @Test
    fun `all 12 presets all 73 keys and trusted host JSON round trip`() {
        assertEquals(12, ShortcutAction.presetCases.size)
        assertEquals(73, CustomShortcutKey.entries.size)

        for (preset in ShortcutAction.presetCases) {
            val decoded = ShortcutAction.fromJsonValue(preset.toJsonValue())
            assertEquals(preset, decoded)
        }
        for (key in CustomShortcutKey.entries) {
            val action = ShortcutAction.Custom(CustomMacShortcut(ShortcutModifiers.COMMAND, key, "test"))
            val decoded = ShortcutAction.fromJsonValue(action.toJsonValue())
            assertEquals(action, decoded)
        }

        val host = TrustedHost(
            hostKey = "aa".repeat(32),
            name = "MacBook Pro",
            addresses = listOf("192.168.1.20:5988", "studio.local"),
            lastConnectedAtMs = 1_700_000_000_000L,
            isPinned = true,
            shortcutConfig = HostShortcutConfig(
                slotCount = ShortcutSlotCount.FOUR,
                topSlot = ShortcutAction.Copy,
                bottomSlot = ShortcutAction.Paste,
                topOuterSlot = ShortcutAction.Custom(
                    CustomMacShortcut(ShortcutModifiers.COMMAND + ShortcutModifiers.SHIFT, CustomShortcutKey.K, "清屏"),
                ),
                bottomOuterSlot = ShortcutAction.ToggleHostMute,
            ),
            muteHostAudio = true,
            desktopModePreference = DesktopMode.FULL_DESKTOP,
        )
        val encoded = TrustedHostStore.encodeHosts(listOf(host))
        val decoded = TrustedHostStore.decodeHosts(encoded)
        assertEquals(listOf(host), decoded)
    }

    @Test
    fun `shortcut executor sends ordered press and reverse modifier release`() {
        val sent = mutableListOf<InputEvent>()
        val executor = ShortcutExecutor(sendInput = { sent.add(it) })
        executor.execute(
            ShortcutAction.Custom(
                CustomMacShortcut(
                    modifiers = ShortcutModifiers.CONTROL + ShortcutModifiers.COMMAND,
                    key = CustomShortcutKey.C,
                ),
            ),
        )
        assertEquals(
            listOf(
                InputEvent.Key(X11Keysyms.CONTROL_LEFT, true),
                InputEvent.Key(X11Keysyms.COMMAND_LEFT, true),
                InputEvent.Key(X11Keysyms.c, true),
                InputEvent.Key(X11Keysyms.c, false),
                InputEvent.Key(X11Keysyms.COMMAND_LEFT, false),
                InputEvent.Key(X11Keysyms.CONTROL_LEFT, false),
            ),
            sent,
        )
        assertEquals(0, executor.heldModifierCount())
    }

    @Test
    fun `thumbnail blank frame filter rejects white frames and accepts content`() {
        val white = IntArray(24 * 24) { 0xFFFFFFFF.toInt() }
        assertTrue(LauncherAssetCache.isDegenerateBlankRgba24(white))

        val transparent = IntArray(24 * 24) { 0x00000000 }
        assertTrue(LauncherAssetCache.isDegenerateBlankRgba24(transparent))

        val striped = IntArray(24 * 24) { idx -> if (idx % 2 == 0) 0xFF101010.toInt() else 0xFFEFEFEF.toInt() }
        assertFalse(LauncherAssetCache.isDegenerateBlankRgba24(striped))
    }
}
