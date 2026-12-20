package com.veil.android.session

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.util.Log

/**
 * Pure JVM-testable echo-suppression guard preventing remote clipboard updates from bouncing back
 * to the host via Android's `OnPrimaryClipChangedListener`.
 */
class ClipboardEchoGuard(
    private val suppressWindowMs: Long = 1_500L,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private var lastRemoteText: String? = null
    private var lastRemoteAtMs: Long = 0L
    private var lastSentText: String? = null

    fun recordRemoteApplied(text: String) {
        lastRemoteText = text
        lastRemoteAtMs = clockMs()
        lastSentText = text
    }

    fun shouldSendLocal(text: String): Boolean {
        if (text.isEmpty()) return false
        val now = clockMs()
        if (text == lastRemoteText && now - lastRemoteAtMs <= suppressWindowMs) {
            return false
        }
        if (text == lastSentText) return false
        lastSentText = text
        return true
    }

    fun reset() {
        lastRemoteText = null
        lastRemoteAtMs = 0L
        lastSentText = null
    }
}

/**
 * Bidirectional Android clipboard monitor mirroring iOS `ClipboardSyncMonitor`.
 */
class ClipboardSyncMonitor(
    context: Context,
    private val onSendToHost: (String) -> Unit,
) {
    private val clipboard = context.getSystemService(ClipboardManager::class.java)
    private val guard = ClipboardEchoGuard()
    @Volatile private var enabled: Boolean = true
    @Volatile private var sessionActive: Boolean = false
    private var listenerRegistered: Boolean = false

    private val listener = ClipboardManager.OnPrimaryClipChangedListener {
        if (!enabled || !sessionActive) return@OnPrimaryClipChangedListener
        pushLocalClipIfChanged()
    }

    fun setEnabled(enabled: Boolean) {
        this.enabled = enabled
        updateRegistration()
        Log.i(TAG, "clipboardSync enabled=$enabled")
    }

    fun setSessionActive(active: Boolean) {
        sessionActive = active
        if (!active) guard.reset()
        updateRegistration()
    }

    fun onAppForeground() {
        if (enabled && sessionActive) {
            pushLocalClipIfChanged()
        }
    }

    fun applyRemoteClipboard(text: String?) {
        if (!enabled || text == null) return
        val cm = clipboard ?: return
        guard.recordRemoteApplied(text)
        runCatching {
            cm.setPrimaryClip(ClipData.newPlainText("Veil", text))
        }.onFailure {
            Log.w(TAG, "applyRemoteClipboard failed: ${it.message}")
        }
    }

    fun pushLocalClipIfChanged() {
        if (!enabled || !sessionActive) return
        val text = readLocalPlainText() ?: return
        if (!guard.shouldSendLocal(text)) return
        onSendToHost(text)
    }

    private fun readLocalPlainText(): String? {
        val cm = clipboard ?: return null
        return runCatching {
            val clip = cm.primaryClip ?: return@runCatching null
            if (clip.itemCount <= 0) return@runCatching null
            clip.getItemAt(0)?.text?.toString()
        }.getOrNull()
    }

    private fun updateRegistration() {
        val cm = clipboard ?: return
        val wantRegistered = enabled && sessionActive
        if (wantRegistered && !listenerRegistered) {
            runCatching { cm.addPrimaryClipChangedListener(listener) }
            listenerRegistered = true
        } else if (!wantRegistered && listenerRegistered) {
            runCatching { cm.removePrimaryClipChangedListener(listener) }
            listenerRegistered = false
        }
    }

    fun release() {
        val cm = clipboard
        if (listenerRegistered && cm != null) {
            runCatching { cm.removePrimaryClipChangedListener(listener) }
            listenerRegistered = false
        }
    }

    companion object {
        private const val TAG = "VeilClipboard"
    }
}
