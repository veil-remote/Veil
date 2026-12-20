package com.veil.android.ui.session

import android.app.Activity
import android.content.pm.ActivityInfo
import android.os.Build
import android.view.WindowManager
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.veil.protocol.DesktopMode

/**
 * Orientation & immersive system-bar policy:
 * - While inside a remote session, requests `SCREEN_ORIENTATION_SENSOR` so physical rotation to
 *   landscape works even when Android/HyperOS system portrait lock (`accelerometer_rotation=0`)
 *   is enabled, and toggling `SINGLE_APP <-> FULL_DESKTOP` never snaps back to portrait.
 * - Outside a session (host list), restores `SCREEN_ORIENTATION_UNSPECIFIED`.
 * - Hides status + navigation bars ONLY during landscape remote sessions (`SHORT_EDGES` / API 35 `ALWAYS`).
 */
@Composable
fun SessionSystemChrome(
    inSession: Boolean,
    isLandscape: Boolean,
    desktopMode: DesktopMode = DesktopMode.SINGLE_APP,
) {
    val view = LocalView.current

    DisposableEffect(view, inSession) {
        val activity = view.context as? Activity ?: return@DisposableEffect onDispose {}
        if (inSession) {
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR
        } else {
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
        onDispose {
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }

    DisposableEffect(view, inSession, isLandscape, desktopMode) {
        val window = (view.context as? Activity)?.window ?: return@DisposableEffect onDispose {}
        val controller = WindowCompat.getInsetsController(window, view)
        val shouldHide = inSession && isLandscape

        val prevCutoutMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes.layoutInDisplayCutoutMode
        } else 0

        controller.isAppearanceLightStatusBars = false
        controller.isAppearanceLightNavigationBars = false

        if (shouldHide) {
            controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val attrs = window.attributes
                attrs.layoutInDisplayCutoutMode = if (Build.VERSION.SDK_INT >= 35) {
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                } else {
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                }
                window.attributes = attrs
            }
        } else {
            controller.show(WindowInsetsCompat.Type.systemBars())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val attrs = window.attributes
                attrs.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT
                window.attributes = attrs
            }
        }

        onDispose {
            controller.isAppearanceLightStatusBars = false
            controller.isAppearanceLightNavigationBars = false
            controller.show(WindowInsetsCompat.Type.systemBars())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val attrs = window.attributes
                attrs.layoutInDisplayCutoutMode = prevCutoutMode
                window.attributes = attrs
            }
        }
    }
}
