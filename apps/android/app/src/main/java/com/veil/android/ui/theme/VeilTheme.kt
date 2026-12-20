package com.veil.android.ui.theme

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.LocalOverscrollConfiguration
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color

private val VeilDarkColorScheme = darkColorScheme(
    primary = VeilColors.SystemBlueDark,
    onPrimary = Color.White,
    secondary = VeilColors.ActiveBlue,
    onSecondary = Color.Black,
    background = VeilColors.PureBlack,
    onBackground = VeilColors.PrimaryTitle,
    surface = VeilColors.CardBackgroundDark,
    onSurface = VeilColors.PrimaryTitle,
    surfaceVariant = VeilColors.SubcardBackgroundDark,
    onSurfaceVariant = VeilColors.SecondaryText,
    surfaceContainerLow = VeilColors.PureBlack,
    surfaceContainer = VeilColors.CardBackgroundDark,
    surfaceContainerHigh = VeilColors.SubcardBackgroundDark,
    error = VeilColors.ErrorRedSession,
    outline = VeilColors.HairlineDark,
)

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun VeilTheme(
    darkTheme: Boolean = true,
    content: @Composable () -> Unit,
) {
    // Veil enforces a pure-black dark aesthetic matching iOS and disables harsh Android stretch overscroll.
    val _forceDark = darkTheme
    CompositionLocalProvider(LocalOverscrollConfiguration provides null) {
        MaterialTheme(
            colorScheme = VeilDarkColorScheme,
            content = content,
        )
    }
}
