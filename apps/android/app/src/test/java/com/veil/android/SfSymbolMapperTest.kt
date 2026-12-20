package com.veil.android

import com.veil.android.ui.icons.SfSymbolMapper
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class SfSymbolMapperTest {
    @Test
    fun `maps core Touch Bar and requested SF Symbols to Material icons`() {
        val required = listOf(
            "square.and.pencil",
            "arrowshape.turn.up.left",
            "arrowshape.turn.up.left.2",
            "arrowshape.turn.up.right",
            "arrow.uturn.backward",
            "arrow.uturn.forward",
            "chevron.left",
            "chevron.right",
            "trash",
            "magnifyingglass",
            "plus",
            "minus",
            "xmark",
            "checkmark",
            "square.and.arrow.up",
            "speaker.slash",
            "speaker.wave.2",
            "scissors",
            "printer",
            "gearshape",
            "ellipsis",
            "lock",
            "keyboard",
            "display",
            "command",
            "option",
            "control",
            "shift",
        )
        for (symbol in required) {
            assertNotNull(SfSymbolMapper.resolveIcon(symbol), "expected icon mapping for $symbol")
        }
    }

    @Test
    fun `strips variant suffixes while preserving slash semantics`() {
        val baseTrash = SfSymbolMapper.resolveIcon("trash")
        assertEquals(baseTrash, SfSymbolMapper.resolveIcon("trash.fill"))
        assertEquals(baseTrash, SfSymbolMapper.resolveIcon("trash.circle.fill"))

        val speakerOn = SfSymbolMapper.resolveIcon("speaker.wave.2")
        val speakerOff = SfSymbolMapper.resolveIcon("speaker.slash.fill")
        assertNotNull(speakerOn)
        assertNotNull(speakerOff)
        assertFalse(speakerOn == speakerOff)
    }

    @Test
    fun `detects dotted SF Symbol patterns accurately`() {
        assertTrue(SfSymbolMapper.isDottedSfSymbolPattern("square.and.pencil"))
        assertTrue(SfSymbolMapper.isDottedSfSymbolPattern("arrowshape.turn.up.left.2"))
        assertTrue(SfSymbolMapper.isDottedSfSymbolPattern("chevron.left"))
        assertTrue(SfSymbolMapper.isDottedSfSymbolPattern("custom.weird.symbol.3"))
        assertFalse(SfSymbolMapper.isDottedSfSymbolPattern("Safari"))
        assertFalse(SfSymbolMapper.isDottedSfSymbolPattern("新建标签页"))
        assertFalse(SfSymbolMapper.isDottedSfSymbolPattern("Save 2.0"))
        assertFalse(SfSymbolMapper.isDottedSfSymbolPattern("v1.2"))
    }

    @Test
    fun `never leaks raw unknown SF Symbol names as text label`() {
        // Case 1: unknown symbol with no title -> FallbackIcon (no text)
        val noTitle = SfSymbolMapper.resolveTouchBarDisplay(
            title = null,
            symbol = "completely.unknown.custom.glyph",
        )
        assertTrue(noTitle is SfSymbolMapper.TouchBarDisplaySpec.FallbackIcon)
        assertNotNull((noTitle as SfSymbolMapper.TouchBarDisplaySpec.FallbackIcon).icon)

        // Case 2: raw SF Symbol name accidentally placed in title -> FallbackIcon (never leaked)
        val leakedTitle = SfSymbolMapper.resolveTouchBarDisplay(
            title = "square.and.pencil",
            symbol = null,
        )
        assertTrue(leakedTitle is SfSymbolMapper.TouchBarDisplaySpec.FallbackIcon)
        assertNotNull((leakedTitle as SfSymbolMapper.TouchBarDisplaySpec.FallbackIcon).icon)

        // Case 3: unknown symbol with readable human title -> LabelOnly keeping title
        val withTitle = SfSymbolMapper.resolveTouchBarDisplay(
            title = "回复全部",
            symbol = "totally.unmapped.reply.glyph",
        )
        assertTrue(withTitle is SfSymbolMapper.TouchBarDisplaySpec.LabelOnly)
        assertEquals("回复全部", (withTitle as SfSymbolMapper.TouchBarDisplaySpec.LabelOnly).label)

        // Case 4: known symbol with readable title -> IconAndLabel
        val both = SfSymbolMapper.resolveTouchBarDisplay(
            title = "新建",
            symbol = "square.and.pencil",
        )
        assertTrue(both is SfSymbolMapper.TouchBarDisplaySpec.IconAndLabel)
        both as SfSymbolMapper.TouchBarDisplaySpec.IconAndLabel
        assertNotNull(both.icon)
        assertEquals("新建", both.label)

        // Case 5: known symbol without title -> IconOnly
        val iconOnly = SfSymbolMapper.resolveTouchBarDisplay(
            title = null,
            symbol = "chevron.left",
        )
        assertTrue(iconOnly is SfSymbolMapper.TouchBarDisplaySpec.IconOnly)
    }
}
