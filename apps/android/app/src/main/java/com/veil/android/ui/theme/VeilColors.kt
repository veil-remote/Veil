package com.veil.android.ui.theme

import androidx.compose.ui.graphics.Color
import kotlin.math.max

/**
 * Exact 1:1 color tokens from blueprint §1.2 (`docs/design-spec.md` §3).
 */
object VeilColors {
    // Session & Drawer Pure Black
    val PureBlack = Color(0xFF000000)

    // Glass Wash & Tint Tokens
    val DockCharcoalWash = Color(0x57292929)
    val DockGlassTint = Color(0x803D3D3D)
    val ControlCenterGlassTint = Color(0x472E2E2E)
    val TouchBarGlassTint = Color(0x57000000)
    val KeyboardBarGlassTint = Color(0x5C000000)
    val KeyboardModifierLatched = Color(0xE03B8CFA)
    val GlassStrokeTopLeft = Color.White.copy(alpha = 0.28f)
    val GlassStrokeBottomRight = Color.White.copy(alpha = 0.08f)

    // Degraded (API < 31 / Power Save / SurfaceView fallback) Solid Charcoal Surfaces
    val FallbackDockSurface = Color(0xDB1E2024)
    val FallbackDockStroke = Color.White.copy(alpha = 0.18f)
    val FallbackControlCenterSurface = Color(0xF71A1C22)
    val FallbackBarSurface = Color(0xE614161A)
    val FallbackKeyboardStroke = Color.White.copy(alpha = 0.20f)

    // Control Center Tiles & Rows
    val TileInactive = Color.White.copy(alpha = 0.14f)
    val CompactRowBg = Color.White.copy(alpha = 0.08f)
    val GroupDivider = Color.White.copy(alpha = 0.10f)

    // Touch Bar
    val TouchBarButton = Color.White.copy(alpha = 0.12f)
    val TouchBarButtonSelected = Color.White.copy(alpha = 0.28f)
    val TouchBarSegmentSelected = Color.White.copy(alpha = 0.24f)
    val TouchBarStroke = Color.White.copy(alpha = 0.18f)
    val TouchBarStrokeSelected = Color.White.copy(alpha = 0.36f)
    val KeyboardKeyPressed = Color.White.copy(alpha = 0.22f)

    // Text Hierarchy (Session Dark)
    val PrimaryTitle = Color(0xFFEBEBEB)
    val BodyText = Color.White.copy(alpha = 0.90f)
    val DetailText = Color.White.copy(alpha = 0.94f)
    val SecondaryText = Color.White.copy(alpha = 0.64f)
    val CountText = Color.White.copy(alpha = 0.48f)

    // Accents & Status
    val ActiveBlue = Color(0xFF6BBDFF)
    val LibraryActiveBlue = Color(0xFF66B8FF)
    val SystemBlueLight = Color(0xFF007AFF)
    val SystemBlueDark = Color(0xFF0A84FF)

    val OnlineGreenSession = Color(0xFF5CE685)
    val OnlineGreenList = Color(0xFF65C566)
    val OnlineGreenPill = Color(0x2E33C761)

    val ErrorRedSession = Color(0xFFFF544A)
    val ErrorRedList = Color(0xFFE04F33)

    // Outer Page & Card Surfaces
    val PageBackgroundLight = Color(0xFFF2F3F7)
    val PageBackgroundDark = Color(0xFF000000)
    val CardBackgroundLight = Color(0xFFFFFFFF)
    val CardBackgroundDark = Color(0xFF1C1C20)
    val SubcardBackgroundLight = Color(0xFFF2F2F7)
    val SubcardBackgroundDark = Color(0xFF28282E)

    // Connection / Unlock Bottom Card Shell (zero outer border)
    val BottomCardLight = Color(0xFFFFFFFF)
    val BottomCardDark = Color(0xFF1C1C1E)
    val BottomCardPillLight = Color(0xFFF2F2F7)
    val BottomCardPillDark = Color(0xFF2C2C2E)
    val BottomCardShadowLight = Color.Black.copy(alpha = 0.12f)
    val BottomCardShadowDark = Color.Black.copy(alpha = 0.32f)

    // Hairline Borders & Window Cards
    val HairlineLight = Color.Black.copy(alpha = 0.08f)
    val HairlineDark = Color.White.copy(alpha = 0.11f)
    val WindowBorderActive = Color.White.copy(alpha = 0.75f)
    val WindowBorderInactive = Color.White.copy(alpha = 0.14f)
    val WindowPlaceholderLight = Color(0xEBF2F2F2)
    val WindowPlaceholderDark = Color(0xFF1A1C22)
    val StackBadgeBg = Color(0xDB121418)

    // Library Dark Surfaces
    val LibrarySearchSurface = Color(0xF01C1E24)
    val LibrarySearchLandscape = Color.White.copy(alpha = 0.12f)
    val LibraryDockPortrait = Color.White.copy(alpha = 0.08f)
    val LibraryDockLandscape = Color.White.copy(alpha = 0.11f)
    val SkeletonStart = Color.White.copy(alpha = 0.06f)
    val SkeletonEnd = Color.White.copy(alpha = 0.18f)

    // Resize / Window-Switch Mask
    val MaskBackdrop = Color(0xE0080808)

    /** Portrait `.bottom` drawer solid pure black `#000000` across all detents. */
    fun bottomDrawerGlassColor(p: Float): Color = PureBlack

    /** Continuous `.bottom` drawer top edge hairline stroke, vanishing at `.large`. */
    fun bottomDrawerTopStroke(p: Float): Color {
        val clamped = p.coerceIn(0f, 1f)
        return Color.White.copy(alpha = 0.16f * max(0f, 1f - clamped * 1.15f))
    }

    fun systemBlue(darkTheme: Boolean): Color = if (darkTheme) SystemBlueDark else SystemBlueLight
    fun pageBackground(darkTheme: Boolean): Color = if (darkTheme) PageBackgroundDark else PageBackgroundLight
    fun cardBackground(darkTheme: Boolean): Color = if (darkTheme) CardBackgroundDark else CardBackgroundLight
    fun subcardBackground(darkTheme: Boolean): Color = if (darkTheme) SubcardBackgroundDark else SubcardBackgroundLight
    fun bottomCardBackground(darkTheme: Boolean): Color = if (darkTheme) BottomCardDark else BottomCardLight
    fun bottomCardPill(darkTheme: Boolean): Color = if (darkTheme) BottomCardPillDark else BottomCardPillLight
    fun hairline(darkTheme: Boolean): Color = if (darkTheme) HairlineDark else HairlineLight
    fun primaryText(darkTheme: Boolean): Color = if (darkTheme) PrimaryTitle else Color(0xFF141416)
    fun secondaryText(darkTheme: Boolean): Color = if (darkTheme) SecondaryText else Color(0xFF666A73)
}
