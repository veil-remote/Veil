package com.veil.android.core

import android.util.Log
import uniffi.pinnace_ffi.LogSink
import uniffi.pinnace_ffi.setLogSink
import java.util.concurrent.atomic.AtomicBoolean

/**
 * One-time initializer bridging Rust `pinnace_ffi` diagnostics into Android Logcat.
 */
object CoreBridge {
    private const val TAG = "VeilCore"
    private val initialized = AtomicBoolean(false)

    private val sink = object : LogSink {
        override fun record(level: String, target: String, message: String) {
            val line = "[$target] $message"
            when (level.uppercase()) {
                "ERROR" -> Log.e(TAG, line)
                "WARN", "WARNING" -> Log.w(TAG, line)
                "INFO" -> Log.i(TAG, line)
                else -> Log.d(TAG, line)
            }
        }
    }

    fun initialize() {
        if (!initialized.compareAndSet(false, true)) return
        setLogSink(sink)
    }
}
