package com.veil.android.storage

import androidx.compose.runtime.Immutable
import com.veil.protocol.X11Keysyms
import org.json.JSONObject

/**
 * Modifier bitmask for custom macOS shortcuts aligned 1:1 with iOS `CustomShortcutModifiers` (`⌃⌥⇧⌘`).
 */
@Immutable
data class ShortcutModifiers(val rawValue: Int) {
    val masked: Int get() = rawValue and MASK

    operator fun contains(flag: ShortcutModifiers): Boolean = (masked and flag.masked) == flag.masked
    operator fun plus(other: ShortcutModifiers): ShortcutModifiers = ShortcutModifiers(masked or other.masked)
    operator fun minus(other: ShortcutModifiers): ShortcutModifiers = ShortcutModifiers(masked and other.masked.inv())

    val isEmpty: Boolean get() = masked == 0
    val count: Int get() = Integer.bitCount(masked)

    /** Canonical Apple HIG modifier symbol order: `⌃⌥⇧⌘`. */
    val symbolPrefix: String
        get() = buildString {
            if (CONTROL in this@ShortcutModifiers) append('⌃')
            if (OPTION in this@ShortcutModifiers) append('⌥')
            if (SHIFT in this@ShortcutModifiers) append('⇧')
            if (COMMAND in this@ShortcutModifiers) append('⌘')
        }

    /** Protocol X11 keysyms in canonical Apple HIG order (`⌃⌥⇧⌘`). */
    val keysyms: List<UInt>
        get() = buildList(4) {
            if (CONTROL in this@ShortcutModifiers) add(X11Keysyms.CONTROL_LEFT)
            if (OPTION in this@ShortcutModifiers) add(X11Keysyms.OPTION_LEFT)
            if (SHIFT in this@ShortcutModifiers) add(X11Keysyms.SHIFT_LEFT)
            if (COMMAND in this@ShortcutModifiers) add(X11Keysyms.COMMAND_LEFT)
        }

    override fun equals(other: Any?): Boolean =
        this === other || (other is ShortcutModifiers && masked == other.masked)

    override fun hashCode(): Int = masked

    companion object {
        const val MASK: Int = 0b1111
        val NONE = ShortcutModifiers(0)
        val CONTROL = ShortcutModifiers(1 shl 0)
        val OPTION = ShortcutModifiers(1 shl 1)
        val SHIFT = ShortcutModifiers(1 shl 2)
        val COMMAND = ShortcutModifiers(1 shl 3)
    }
}

enum class CustomShortcutKeyCategory(val rawValue: String, val title: String) {
    LETTERS("letters", "字母"),
    DIGITS("digits", "数字"),
    EDITING_AND_NAVIGATION("editingAndNavigation", "控制与方向"),
    SYMBOLS("symbols", "符号"),
    FUNCTION_KEYS("functionKeys", "功能键");

    val keys: List<CustomShortcutKey>
        get() = CustomShortcutKey.entries.filter { it.category == this }
}

/**
 * All 73 supported custom macOS shortcut keys, aligned 1:1 with iOS `CustomShortcutKey`.
 * Letters always send lowercase ASCII keysyms (`0x61..0x7A`) because Shift is sent separately.
 */
enum class CustomShortcutKey(
    val rawValue: String,
    val category: CustomShortcutKeyCategory,
    val keycapSymbol: String,
    val keysym: UInt,
) {
    // Letters (26)
    A("a", CustomShortcutKeyCategory.LETTERS, "A", X11Keysyms.a),
    B("b", CustomShortcutKeyCategory.LETTERS, "B", X11Keysyms.b),
    C("c", CustomShortcutKeyCategory.LETTERS, "C", X11Keysyms.c),
    D("d", CustomShortcutKeyCategory.LETTERS, "D", X11Keysyms.d),
    E("e", CustomShortcutKeyCategory.LETTERS, "E", X11Keysyms.e),
    F("f", CustomShortcutKeyCategory.LETTERS, "F", X11Keysyms.f),
    G("g", CustomShortcutKeyCategory.LETTERS, "G", X11Keysyms.g),
    H("h", CustomShortcutKeyCategory.LETTERS, "H", X11Keysyms.h),
    I("i", CustomShortcutKeyCategory.LETTERS, "I", X11Keysyms.i),
    J("j", CustomShortcutKeyCategory.LETTERS, "J", X11Keysyms.j),
    K("k", CustomShortcutKeyCategory.LETTERS, "K", X11Keysyms.k),
    L("l", CustomShortcutKeyCategory.LETTERS, "L", X11Keysyms.l),
    M("m", CustomShortcutKeyCategory.LETTERS, "M", X11Keysyms.m),
    N("n", CustomShortcutKeyCategory.LETTERS, "N", X11Keysyms.n),
    O("o", CustomShortcutKeyCategory.LETTERS, "O", X11Keysyms.o),
    P("p", CustomShortcutKeyCategory.LETTERS, "P", X11Keysyms.p),
    Q("q", CustomShortcutKeyCategory.LETTERS, "Q", X11Keysyms.q),
    R("r", CustomShortcutKeyCategory.LETTERS, "R", X11Keysyms.r),
    S("s", CustomShortcutKeyCategory.LETTERS, "S", X11Keysyms.s),
    T("t", CustomShortcutKeyCategory.LETTERS, "T", X11Keysyms.t),
    U("u", CustomShortcutKeyCategory.LETTERS, "U", X11Keysyms.u),
    V("v", CustomShortcutKeyCategory.LETTERS, "V", X11Keysyms.v),
    W("w", CustomShortcutKeyCategory.LETTERS, "W", X11Keysyms.w),
    X("x", CustomShortcutKeyCategory.LETTERS, "X", X11Keysyms.x),
    Y("y", CustomShortcutKeyCategory.LETTERS, "Y", X11Keysyms.y),
    Z("z", CustomShortcutKeyCategory.LETTERS, "Z", X11Keysyms.z),

    // Digits (10)
    DIGIT_0("0", CustomShortcutKeyCategory.DIGITS, "0", X11Keysyms.DIGIT_0),
    DIGIT_1("1", CustomShortcutKeyCategory.DIGITS, "1", X11Keysyms.DIGIT_1),
    DIGIT_2("2", CustomShortcutKeyCategory.DIGITS, "2", X11Keysyms.DIGIT_2),
    DIGIT_3("3", CustomShortcutKeyCategory.DIGITS, "3", X11Keysyms.DIGIT_3),
    DIGIT_4("4", CustomShortcutKeyCategory.DIGITS, "4", X11Keysyms.DIGIT_4),
    DIGIT_5("5", CustomShortcutKeyCategory.DIGITS, "5", X11Keysyms.DIGIT_5),
    DIGIT_6("6", CustomShortcutKeyCategory.DIGITS, "6", X11Keysyms.DIGIT_6),
    DIGIT_7("7", CustomShortcutKeyCategory.DIGITS, "7", X11Keysyms.DIGIT_7),
    DIGIT_8("8", CustomShortcutKeyCategory.DIGITS, "8", X11Keysyms.DIGIT_8),
    DIGIT_9("9", CustomShortcutKeyCategory.DIGITS, "9", X11Keysyms.DIGIT_9),

    // Editing & Navigation (14)
    RETURN("return", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "↩", X11Keysyms.RETURN),
    TAB("tab", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "⇥", X11Keysyms.TAB),
    SPACE("space", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "␣", X11Keysyms.SPACE),
    BACKSPACE("backspace", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "⌫", X11Keysyms.BACK_SPACE),
    FORWARD_DELETE("forwardDelete", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "⌦", X11Keysyms.DELETE),
    ESCAPE("escape", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "Esc", X11Keysyms.ESCAPE),
    UP("up", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "↑", X11Keysyms.UP),
    DOWN("down", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "↓", X11Keysyms.DOWN),
    LEFT("left", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "←", X11Keysyms.LEFT),
    RIGHT("right", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "→", X11Keysyms.RIGHT),
    HOME("home", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "↖", X11Keysyms.HOME),
    END("end", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "↘", X11Keysyms.END),
    PAGE_UP("pageUp", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "⇞", X11Keysyms.PAGE_UP),
    PAGE_DOWN("pageDown", CustomShortcutKeyCategory.EDITING_AND_NAVIGATION, "⇟", X11Keysyms.PAGE_DOWN),

    // Symbols (11)
    MINUS("minus", CustomShortcutKeyCategory.SYMBOLS, "-", X11Keysyms.MINUS),
    EQUAL("equal", CustomShortcutKeyCategory.SYMBOLS, "=", X11Keysyms.EQUAL),
    LEFT_BRACKET("leftBracket", CustomShortcutKeyCategory.SYMBOLS, "[", X11Keysyms.BRACKET_LEFT),
    RIGHT_BRACKET("rightBracket", CustomShortcutKeyCategory.SYMBOLS, "]", X11Keysyms.BRACKET_RIGHT),
    BACKSLASH("backslash", CustomShortcutKeyCategory.SYMBOLS, "\\", X11Keysyms.BACKSLASH),
    SEMICOLON("semicolon", CustomShortcutKeyCategory.SYMBOLS, ";", X11Keysyms.SEMICOLON),
    QUOTE("quote", CustomShortcutKeyCategory.SYMBOLS, "'", X11Keysyms.APOSTROPHE),
    COMMA("comma", CustomShortcutKeyCategory.SYMBOLS, ",", X11Keysyms.COMMA),
    PERIOD("period", CustomShortcutKeyCategory.SYMBOLS, ".", X11Keysyms.PERIOD),
    SLASH("slash", CustomShortcutKeyCategory.SYMBOLS, "/", X11Keysyms.SLASH),
    GRAVE("grave", CustomShortcutKeyCategory.SYMBOLS, "`", X11Keysyms.GRAVE),

    // Function Keys (12)
    F1("f1", CustomShortcutKeyCategory.FUNCTION_KEYS, "F1", X11Keysyms.F1),
    F2("f2", CustomShortcutKeyCategory.FUNCTION_KEYS, "F2", X11Keysyms.F2),
    F3("f3", CustomShortcutKeyCategory.FUNCTION_KEYS, "F3", X11Keysyms.F3),
    F4("f4", CustomShortcutKeyCategory.FUNCTION_KEYS, "F4", X11Keysyms.F4),
    F5("f5", CustomShortcutKeyCategory.FUNCTION_KEYS, "F5", X11Keysyms.F5),
    F6("f6", CustomShortcutKeyCategory.FUNCTION_KEYS, "F6", X11Keysyms.F6),
    F7("f7", CustomShortcutKeyCategory.FUNCTION_KEYS, "F7", X11Keysyms.F7),
    F8("f8", CustomShortcutKeyCategory.FUNCTION_KEYS, "F8", X11Keysyms.F8),
    F9("f9", CustomShortcutKeyCategory.FUNCTION_KEYS, "F9", X11Keysyms.F9),
    F10("f10", CustomShortcutKeyCategory.FUNCTION_KEYS, "F10", X11Keysyms.F10),
    F11("f11", CustomShortcutKeyCategory.FUNCTION_KEYS, "F11", X11Keysyms.F11),
    F12("f12", CustomShortcutKeyCategory.FUNCTION_KEYS, "F12", X11Keysyms.F12);

    companion object {
        fun fromRawValue(raw: String): CustomShortcutKey? = entries.firstOrNull { it.rawValue == raw }
    }
}

@Immutable
data class CustomMacShortcut(
    val modifiers: ShortcutModifiers,
    val key: CustomShortcutKey,
    val customName: String = "",
) {
    val normalizedCustomName: String get() = customName.trim()
    val keycapLabel: String get() = modifiers.symbolPrefix + key.keycapSymbol
    val displayTitle: String
        get() = normalizedCustomName.let { if (it.isEmpty()) keycapLabel else "$it ($keycapLabel)" }
    val shortName: String
        get() = normalizedCustomName.ifEmpty { keycapLabel }
    val protocolKeyCombo: Pair<List<UInt>, UInt>
        get() = modifiers.keysyms to key.keysym

    fun normalized(): CustomMacShortcut =
        CustomMacShortcut(ShortcutModifiers(modifiers.masked), key, normalizedCustomName)

    fun toJson(): JSONObject = JSONObject()
        .put("type", "custom")
        .put("modifiers", modifiers.masked)
        .put("key", key.rawValue)
        .put("customName", normalizedCustomName)

    companion object {
        fun fromJson(obj: JSONObject): CustomMacShortcut? {
            val key = CustomShortcutKey.fromRawValue(obj.optString("key")) ?: return null
            val modifiers = ShortcutModifiers(obj.optInt("modifiers", 0))
            val name = obj.optString("customName", "")
            return CustomMacShortcut(modifiers, key, name).normalized()
        }
    }
}

/** All 12 preset shortcut slot actions plus arbitrary [Custom] macOS key combos. */
@Immutable
sealed interface ShortcutAction {
    data object None : ShortcutAction
    data object Copy : ShortcutAction
    data object Paste : ShortcutAction
    data object Undo : ShortcutAction
    data object AppSwitch : ShortcutAction
    data object Spotlight : ShortcutAction
    data object Screenshot : ShortcutAction
    data object Escape : ShortcutAction
    data object Keyboard : ShortcutAction
    data object AppLibrary : ShortcutAction
    data object ToggleHostMute : ShortcutAction
    data object Disconnect : ShortcutAction
    data class Custom(val shortcut: CustomMacShortcut) : ShortcutAction

    val presetRawValue: String?
        get() = when (this) {
            None -> "none"
            Copy -> "copy"
            Paste -> "paste"
            Undo -> "undo"
            AppSwitch -> "appSwitch"
            Spotlight -> "spotlight"
            Screenshot -> "screenshot"
            Escape -> "escape"
            Keyboard -> "keyboard"
            AppLibrary -> "appLibrary"
            ToggleHostMute -> "toggleHostMute"
            Disconnect -> "disconnect"
            is Custom -> null
        }

    val isVisible: Boolean get() = this != None
    val isCustom: Boolean get() = this is Custom

    val keycapLabel: String
        get() = when (this) {
            None -> ""
            Copy -> "⌘C"
            Paste -> "⌘V"
            Undo -> "⌘Z"
            Escape -> "Esc"
            AppSwitch -> "⌘⇥"
            Spotlight -> "⌘␣"
            Screenshot -> "⇧⌘4"
            Keyboard -> "键盘"
            AppLibrary -> "应用"
            ToggleHostMute -> "静音"
            Disconnect -> "断开"
            is Custom -> shortcut.keycapLabel
        }

    fun keycapLabel(muteHostAudio: Boolean): String =
        if (this == ToggleHostMute) (if (muteHostAudio) "静音" else "同响") else keycapLabel

    val shortName: String
        get() = when (this) {
            None -> "不显示"
            Copy -> "复制"
            Paste -> "粘贴"
            Undo -> "撤销"
            AppSwitch -> "切换应用"
            Spotlight -> "聚焦搜索"
            Screenshot -> "截屏分享"
            Escape -> "Esc"
            Keyboard -> "键盘"
            AppLibrary -> "应用库"
            ToggleHostMute -> "静音 Mac"
            Disconnect -> "断开连接"
            is Custom -> shortcut.shortName
        }

    val title: String
        get() = when (this) {
            None -> "无（不显示）"
            Copy -> "复制 (⌘C)"
            Paste -> "粘贴 (⌘V)"
            Undo -> "撤销 (⌘Z)"
            AppSwitch -> "切换应用 (⌘⇥)"
            Spotlight -> "聚焦搜索 (⌘␣)"
            Screenshot -> "截屏分享 (⇧⌘4)"
            Escape -> "Esc"
            Keyboard -> "键盘"
            AppLibrary -> "应用库"
            ToggleHostMute -> "静音 Mac"
            Disconnect -> "断开连接"
            is Custom -> shortcut.displayTitle
        }

    val keyCombo: Pair<List<UInt>, UInt>?
        get() = when (this) {
            Copy -> listOf(X11Keysyms.COMMAND_LEFT) to X11Keysyms.c
            Paste -> listOf(X11Keysyms.COMMAND_LEFT) to X11Keysyms.v
            Undo -> listOf(X11Keysyms.COMMAND_LEFT) to X11Keysyms.z
            AppSwitch -> listOf(X11Keysyms.COMMAND_LEFT) to X11Keysyms.TAB
            Spotlight -> listOf(X11Keysyms.COMMAND_LEFT) to X11Keysyms.SPACE
            is Custom -> if (shortcut.modifiers.isEmpty) null else shortcut.protocolKeyCombo
            None, Keyboard, Screenshot, Disconnect, AppLibrary, Escape, ToggleHostMute -> null
        }

    val singleKeyTap: UInt?
        get() = when (this) {
            Escape -> X11Keysyms.ESCAPE
            is Custom -> if (shortcut.modifiers.isEmpty) shortcut.key.keysym else null
            else -> null
        }

    fun toJsonValue(): Any = presetRawValue ?: (this as Custom).shortcut.toJson()

    companion object {
        val presetCases: List<ShortcutAction> = listOf(
            None, Copy, Paste, Undo, AppSwitch, Spotlight, Screenshot, Escape,
            Keyboard, AppLibrary, ToggleHostMute, Disconnect,
        )

        fun fromPresetRawValue(raw: String): ShortcutAction? = when (raw) {
            "none" -> None
            "copy" -> Copy
            "paste" -> Paste
            "undo" -> Undo
            "appSwitch" -> AppSwitch
            "spotlight" -> Spotlight
            "screenshot" -> Screenshot
            "escape" -> Escape
            "keyboard" -> Keyboard
            "appLibrary" -> AppLibrary
            "toggleHostMute" -> ToggleHostMute
            "disconnect" -> Disconnect
            else -> null
        }

        fun fromJsonValue(raw: Any?): ShortcutAction? = when (raw) {
            is String -> fromPresetRawValue(raw)
            is JSONObject -> {
                raw.optJSONObject("custom")?.let { nested ->
                    return CustomMacShortcut.fromJson(nested)?.let(::Custom)
                }
                val type = raw.optString("type")
                if (type == "custom") {
                    CustomMacShortcut.fromJson(raw)?.let(::Custom)
                } else {
                    fromPresetRawValue(type)
                }
            }
            else -> null
        }
    }
}

enum class ShortcutSlotCount(val rawValue: Int) {
    TWO(2),
    FOUR(4);

    companion object {
        fun fromRawValue(value: Int): ShortcutSlotCount? = entries.firstOrNull { it.rawValue == value }
    }
}

enum class ShortcutSlot(val rawValue: String) {
    TOP_OUTER("topOuter"),
    TOP_INNER("topInner"),
    BOTTOM_INNER("bottomInner"),
    BOTTOM_OUTER("bottomOuter"),
}

/**
 * Per-host landscape shortcut slot configuration (`TWO` default / `FOUR` expanded).
 * Switching between `TWO` and `FOUR` preserves `topOuterSlot` and `bottomOuterSlot`.
 */
@Immutable
data class HostShortcutConfig(
    val slotCount: ShortcutSlotCount = ShortcutSlotCount.TWO,
    val topSlot: ShortcutAction = ShortcutAction.Copy,
    val bottomSlot: ShortcutAction = ShortcutAction.Paste,
    val topOuterSlot: ShortcutAction = ShortcutAction.Undo,
    val bottomOuterSlot: ShortcutAction = ShortcutAction.AppSwitch,
) {
    val activeSlots: List<ShortcutSlot>
        get() = when (slotCount) {
            ShortcutSlotCount.TWO -> listOf(ShortcutSlot.TOP_INNER, ShortcutSlot.BOTTOM_INNER)
            ShortcutSlotCount.FOUR -> listOf(
                ShortcutSlot.TOP_OUTER,
                ShortcutSlot.TOP_INNER,
                ShortcutSlot.BOTTOM_INNER,
                ShortcutSlot.BOTTOM_OUTER,
            )
        }

    val visibleActiveSlots: List<ShortcutSlot>
        get() = activeSlots.filter { actionFor(it).isVisible }

    fun actionFor(slot: ShortcutSlot): ShortcutAction = when (slot) {
        ShortcutSlot.TOP_OUTER -> topOuterSlot
        ShortcutSlot.TOP_INNER -> topSlot
        ShortcutSlot.BOTTOM_INNER -> bottomSlot
        ShortcutSlot.BOTTOM_OUTER -> bottomOuterSlot
    }

    fun updating(slot: ShortcutSlot, action: ShortcutAction): HostShortcutConfig = when (slot) {
        ShortcutSlot.TOP_OUTER -> copy(topOuterSlot = action)
        ShortcutSlot.TOP_INNER -> copy(topSlot = action)
        ShortcutSlot.BOTTOM_INNER -> copy(bottomSlot = action)
        ShortcutSlot.BOTTOM_OUTER -> copy(bottomOuterSlot = action)
    }

    fun updating(slotCount: ShortcutSlotCount): HostShortcutConfig = copy(slotCount = slotCount)

    fun toJson(): JSONObject = JSONObject()
        .put("slotCount", slotCount.rawValue)
        .put("topSlot", topSlot.toJsonValue())
        .put("bottomSlot", bottomSlot.toJsonValue())
        .put("topOuterSlot", topOuterSlot.toJsonValue())
        .put("bottomOuterSlot", bottomOuterSlot.toJsonValue())

    companion object {
        fun fromJson(obj: JSONObject?): HostShortcutConfig {
            if (obj == null) return HostShortcutConfig()
            val slotCount = ShortcutSlotCount.fromRawValue(obj.optInt("slotCount", 2))
                ?: ShortcutSlotCount.TWO
            val topSlot = ShortcutAction.fromJsonValue(obj.opt("topSlot")) ?: ShortcutAction.Copy
            val bottomSlot = ShortcutAction.fromJsonValue(obj.opt("bottomSlot")) ?: ShortcutAction.Paste
            val topOuterSlot = ShortcutAction.fromJsonValue(obj.opt("topOuterSlot")) ?: ShortcutAction.Undo
            val bottomOuterSlot = ShortcutAction.fromJsonValue(obj.opt("bottomOuterSlot")) ?: ShortcutAction.AppSwitch
            return HostShortcutConfig(
                slotCount = slotCount,
                topSlot = topSlot,
                bottomSlot = bottomSlot,
                topOuterSlot = topOuterSlot,
                bottomOuterSlot = bottomOuterSlot,
            )
        }
    }
}
