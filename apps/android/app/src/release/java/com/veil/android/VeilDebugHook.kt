package com.veil.android

import android.content.Intent
import androidx.fragment.app.FragmentActivity

/**
 * Release build no-op stub: zero debug harness code ships in release APKs.
 */
object VeilDebugHook {
    fun attach(controller: VeilAppController, intent: Intent?) = Unit
    fun handleNewIntent(controller: VeilAppController, activity: FragmentActivity, intent: Intent?) = Unit
    fun detach() = Unit
}
