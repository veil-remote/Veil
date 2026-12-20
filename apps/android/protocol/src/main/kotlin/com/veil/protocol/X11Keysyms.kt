package com.veil.protocol

/**
 * X11 keysyms carried by [InputEvent.Key], mirroring `InputEvents.swift` `Keysym` plus named
 * constants for letters, digits, symbols, editing/navigation keys, F1–F12, and macOS modifiers (`⌃⌥⇧⌘`).
 */
object X11Keysyms {
    // Editing & control keys
    const val BACK_SPACE: UInt = 0xFF08u
    const val TAB: UInt = 0xFF09u
    const val RETURN: UInt = 0xFF0Du
    const val ESCAPE: UInt = 0xFF1Bu
    const val DELETE: UInt = 0xFFFFu
    const val SPACE: UInt = 0x0020u

    // Navigation keys
    const val HOME: UInt = 0xFF50u
    const val LEFT: UInt = 0xFF51u
    const val UP: UInt = 0xFF52u
    const val RIGHT: UInt = 0xFF53u
    const val DOWN: UInt = 0xFF54u
    const val PAGE_UP: UInt = 0xFF55u
    const val PAGE_DOWN: UInt = 0xFF56u
    const val END: UInt = 0xFF57u

    // Function keys F1–F12
    const val F1: UInt = 0xFFBEu
    const val F2: UInt = 0xFFBFu
    const val F3: UInt = 0xFFC0u
    const val F4: UInt = 0xFFC1u
    const val F5: UInt = 0xFFC2u
    const val F6: UInt = 0xFFC3u
    const val F7: UInt = 0xFFC4u
    const val F8: UInt = 0xFFC5u
    const val F9: UInt = 0xFFC6u
    const val F10: UInt = 0xFFC7u
    const val F11: UInt = 0xFFC8u
    const val F12: UInt = 0xFFC9u

    // Modifiers (macOS ⌃⌥⇧⌘)
    const val SHIFT_LEFT: UInt = 0xFFE1u
    const val SHIFT_RIGHT: UInt = 0xFFE2u
    const val CONTROL_LEFT: UInt = 0xFFE3u
    const val CONTROL_RIGHT: UInt = 0xFFE4u
    const val CAPS_LOCK: UInt = 0xFFE5u
    const val OPTION_LEFT: UInt = 0xFFE7u
    const val OPTION_RIGHT: UInt = 0xFFE8u
    const val COMMAND_LEFT: UInt = 0xFFEBu
    const val COMMAND_RIGHT: UInt = 0xFFECu

    // Digits 0–9
    const val DIGIT_0: UInt = 0x0030u
    const val DIGIT_1: UInt = 0x0031u
    const val DIGIT_2: UInt = 0x0032u
    const val DIGIT_3: UInt = 0x0033u
    const val DIGIT_4: UInt = 0x0034u
    const val DIGIT_5: UInt = 0x0035u
    const val DIGIT_6: UInt = 0x0036u
    const val DIGIT_7: UInt = 0x0037u
    const val DIGIT_8: UInt = 0x0038u
    const val DIGIT_9: UInt = 0x0039u

    // Uppercase letters A–Z
    const val A: UInt = 0x0041u
    const val B: UInt = 0x0042u
    const val C: UInt = 0x0043u
    const val D: UInt = 0x0044u
    const val E: UInt = 0x0045u
    const val F: UInt = 0x0046u
    const val G: UInt = 0x0047u
    const val H: UInt = 0x0048u
    const val I: UInt = 0x0049u
    const val J: UInt = 0x004Au
    const val K: UInt = 0x004Bu
    const val L: UInt = 0x004Cu
    const val M: UInt = 0x004Du
    const val N: UInt = 0x004Eu
    const val O: UInt = 0x004Fu
    const val P: UInt = 0x0050u
    const val Q: UInt = 0x0051u
    const val R: UInt = 0x0052u
    const val S: UInt = 0x0053u
    const val T: UInt = 0x0054u
    const val U: UInt = 0x0055u
    const val V: UInt = 0x0056u
    const val W: UInt = 0x0057u
    const val X: UInt = 0x0058u
    const val Y: UInt = 0x0059u
    const val Z: UInt = 0x005Au

    // Lowercase letters a–z
    const val a: UInt = 0x0061u
    const val b: UInt = 0x0062u
    const val c: UInt = 0x0063u
    const val d: UInt = 0x0064u
    const val e: UInt = 0x0065u
    const val f: UInt = 0x0066u
    const val g: UInt = 0x0067u
    const val h: UInt = 0x0068u
    const val i: UInt = 0x0069u
    const val j: UInt = 0x006Au
    const val k: UInt = 0x006Bu
    const val l: UInt = 0x006Cu
    const val m: UInt = 0x006Du
    const val n: UInt = 0x006Eu
    const val o: UInt = 0x006Fu
    const val p: UInt = 0x0070u
    const val q: UInt = 0x0071u
    const val r: UInt = 0x0072u
    const val s: UInt = 0x0073u
    const val t: UInt = 0x0074u
    const val u: UInt = 0x0075u
    const val v: UInt = 0x0076u
    const val w: UInt = 0x0077u
    const val x: UInt = 0x0078u
    const val y: UInt = 0x0079u
    const val z: UInt = 0x007Au

    // Common ASCII symbol keys
    const val EXCLAM: UInt = 0x0021u
    const val QUOTE_DBL: UInt = 0x0022u
    const val NUMBER_SIGN: UInt = 0x0023u
    const val DOLLAR: UInt = 0x0024u
    const val PERCENT: UInt = 0x0025u
    const val AMPERSAND: UInt = 0x0026u
    const val APOSTROPHE: UInt = 0x0027u
    const val PAREN_LEFT: UInt = 0x0028u
    const val PAREN_RIGHT: UInt = 0x0029u
    const val ASTERISK: UInt = 0x002Au
    const val PLUS: UInt = 0x002Bu
    const val COMMA: UInt = 0x002Cu
    const val MINUS: UInt = 0x002Du
    const val PERIOD: UInt = 0x002Eu
    const val SLASH: UInt = 0x002Fu
    const val COLON: UInt = 0x003Au
    const val SEMICOLON: UInt = 0x003Bu
    const val LESS: UInt = 0x003Cu
    const val EQUAL: UInt = 0x003Du
    const val GREATER: UInt = 0x003Eu
    const val QUESTION: UInt = 0x003Fu
    const val AT: UInt = 0x0040u
    const val BRACKET_LEFT: UInt = 0x005Bu
    const val BACKSLASH: UInt = 0x005Cu
    const val BRACKET_RIGHT: UInt = 0x005Du
    const val ASCII_CIRCUM: UInt = 0x005Eu
    const val UNDERSCORE: UInt = 0x005Fu
    const val GRAVE: UInt = 0x0060u
    const val BRACE_LEFT: UInt = 0x007Bu
    const val BAR: UInt = 0x007Cu
    const val BRACE_RIGHT: UInt = 0x007Du
    const val ASCII_TILDE: UInt = 0x007Eu

    /** Maps a Unicode code point to its X11 keysym, or `null` for unsupported control characters. */
    fun forCodePoint(codePoint: Int): UInt? = when (codePoint) {
        0x0A, 0x0D -> RETURN
        0x09 -> TAB
        0x08, 0x7F -> BACK_SPACE
        0x1B -> ESCAPE
        in 0x20..0x7E, in 0xA0..0xFF -> codePoint.toUInt()
        in 0x0100..0x10_FFFF -> (0x0100_0000 or codePoint).toUInt()
        else -> null
    }

    /** Convenience mapper for BMP [Char] values. */
    fun forChar(ch: Char): UInt? = forCodePoint(ch.code)
}
