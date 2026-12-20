package com.veil.android.ui.components

import android.graphics.Bitmap
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import kotlinx.coroutines.flow.StateFlow

/**
 * Leaf-level cached [ImageBitmap] resolver isolating [assetVersionFlow] subscriptions so background
 * icon/thumbnail decoding never recomposes parent screens or drawers.
 * When [keepObservingAfterHit] is `false` (static app icons), observation stops once decoded.
 */
@Composable
fun rememberCachedImageBitmap(
    key: Any?,
    assetVersionFlow: StateFlow<Long>?,
    keepObservingAfterHit: Boolean = false,
    lookup: () -> Bitmap?,
): ImageBitmap? {
    val initialBitmap = remember(key) { lookup() }
    val version = if (assetVersionFlow != null && (initialBitmap == null || keepObservingAfterHit)) {
        val state by assetVersionFlow.collectAsState()
        state
    } else {
        -1L
    }
    val bitmap = remember(key, version, initialBitmap) {
        if (initialBitmap != null && !keepObservingAfterHit) {
            initialBitmap
        } else {
            lookup() ?: initialBitmap
        }
    }
    return remember(bitmap) { bitmap?.asImageBitmap() }
}
