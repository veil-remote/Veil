package com.veil.android

import android.content.Intent
import android.os.SystemClock
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import androidx.fragment.app.FragmentActivity
import com.veil.android.debug.VeilLoopbackHost
import com.veil.android.session.ForcedRouteMode
import com.veil.android.storage.HostShortcutConfig
import com.veil.android.storage.ShortcutSlotCount
import com.veil.android.storage.TrustedHost
import com.veil.protocol.DesktopMode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Debug-only verification harness (completely excluded from `release` builds via `src/release/` no-op).
 * Supports:
 * - `--es veil_debug_harness <hosts|loopback|loopback_4slot|unlock_card>`
 * - `--es veil_debug_force_route <cloudflare|cloudflare_relay|none>` (with optional `--ez veil_debug_reconnect true`)
 * - `--es veil_debug_pinch_test <zoom_in|zoom_in_edge|pan|tap_center|reset_pinch>`
 */
object VeilDebugHook {
    private const val TAG = "VeilDebugHook"
    private const val EXTRA_MODE = "veil_debug_harness"
    private const val EXTRA_FORCE_ROUTE = "veil_debug_force_route"
    private const val EXTRA_RECONNECT = "veil_debug_reconnect"
    private const val EXTRA_PINCH_TEST = "veil_debug_pinch_test"

    private var scope: CoroutineScope? = null
    private var loopbackHost: VeilLoopbackHost? = null

    fun attach(controller: VeilAppController, intent: Intent?) {
        applyForceRouteExtra(controller, intent, allowReconnect = false)
        val mode = intent?.getStringExtra(EXTRA_MODE)?.trim()?.lowercase() ?: return
        Log.i(TAG, "attaching debug harness mode=$mode")
        detach()
        val activeScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        scope = activeScope

        when (mode) {
            "hosts" -> activeScope.launch {
                val now = System.currentTimeMillis()
                controller.hostStore.upsert(
                    TrustedHost(
                        hostKey = "11".repeat(32),
                        name = "Studio Mac",
                        addresses = listOf("192.168.1.20:5988"),
                        lastConnectedAtMs = now,
                        isPinned = true,
                        shortcutConfig = HostShortcutConfig(slotCount = ShortcutSlotCount.FOUR),
                        muteHostAudio = true,
                    ),
                )
                controller.hostStore.upsert(
                    TrustedHost(
                        hostKey = "22".repeat(32),
                        name = "MacBook Pro",
                        addresses = listOf("192.168.1.42:5988"),
                        lastConnectedAtMs = now - 3_600_000L,
                        isPinned = false,
                        shortcutConfig = HostShortcutConfig(slotCount = ShortcutSlotCount.TWO),
                        muteHostAudio = true,
                    ),
                )
            }
            "loopback", "loopback_4slot", "unlock_card" -> activeScope.launch {
                val locked = (mode == "unlock_card")
                val slots = if (mode == "loopback_4slot") ShortcutSlotCount.FOUR else ShortcutSlotCount.TWO
                val host = VeilLoopbackHost(startLocked = locked)
                loopbackHost = host
                val port = host.start()
                val hostKey = host.hostKey
                val trusted = TrustedHost(
                    hostKey = hostKey,
                    name = "Studio Mac",
                    addresses = listOf("127.0.0.1:$port"),
                    lastConnectedAtMs = System.currentTimeMillis(),
                    isPinned = true,
                    shortcutConfig = HostShortcutConfig(slotCount = slots),
                    muteHostAudio = true,
                    desktopModePreference = DesktopMode.FULL_DESKTOP,
                )
                controller.hostStore.upsert(trusted)
                Log.i(TAG, "loopback host ready port=$port locked=$locked slots=$slots")
                controller.connectToHost(trusted)
            }
        }
    }

    fun handleNewIntent(controller: VeilAppController, activity: FragmentActivity, intent: Intent?) {
        if (intent == null) return
        applyForceRouteExtra(controller, intent, allowReconnect = true)
        val pinchTest = intent.getStringExtra(EXTRA_PINCH_TEST)?.trim()?.lowercase()
        if (!pinchTest.isNullOrEmpty()) {
            Log.i(TAG, "running debug pinch test=$pinchTest")
            dispatchPinchTest(activity, pinchTest)
        }
    }

    private fun applyForceRouteExtra(
        controller: VeilAppController,
        intent: Intent?,
        allowReconnect: Boolean,
    ) {
        val raw = intent?.getStringExtra(EXTRA_FORCE_ROUTE)?.trim()?.lowercase() ?: return
        val mode = when (raw) {
            "cloudflare" -> ForcedRouteMode.CLOUDFLARE
            "cloudflare_relay", "relay" -> ForcedRouteMode.CLOUDFLARE_RELAY
            "none", "auto", "" -> ForcedRouteMode.NONE
            else -> {
                Log.w(TAG, "ignoring unknown force_route=$raw")
                return
            }
        }
        controller.debugForcedRoute = mode
        Log.i(TAG, "debugForcedRoute set to $mode")
        if (allowReconnect && intent.getBooleanExtra(EXTRA_RECONNECT, false)) {
            val targetHost = controller.activeConnectingHost.value
                ?: controller.hostStore.hosts.value.firstOrNull {
                    it.hostKey.equals(controller.lastSessionHostKey.value, ignoreCase = true)
                }
                ?: controller.hostStore.hosts.value.firstOrNull()
            if (targetHost != null) {
                Log.i(TAG, "reconnecting host='${targetHost.displayName}' with forcedRoute=$mode")
                controller.disconnectSession()
                val reconnectScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
                reconnectScope.launch {
                    delay(450L)
                    controller.connectToHost(targetHost)
                }
            } else {
                Log.w(TAG, "no paired host found to reconnect under forcedRoute=$mode")
            }
        }
    }

    private fun dispatchPinchTest(activity: FragmentActivity, testName: String) {
        val decor = activity.window?.decorView ?: return
        val w = decor.width.toFloat().coerceAtLeast(100f)
        val h = decor.height.toFloat().coerceAtLeast(100f)
        val cx = w * 0.5f
        val cy = h * 0.45f
        val density = activity.resources.displayMetrics.density.coerceAtLeast(1f)

        val mainScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        mainScope.launch {
            delay(80L)
            when (testName) {
                "zoom_in" -> injectTwoFingerGesture(
                    decor = decor,
                    start0 = cx - 45f * density to cy,
                    end0 = cx - 130f * density to cy,
                    start1 = cx + 45f * density to cy,
                    end1 = cx + 130f * density to cy,
                    steps = 18,
                    stepDelayMs = 16L,
                )
                "zoom_out" -> injectTwoFingerGesture(
                    decor = decor,
                    start0 = cx - 130f * density to cy,
                    end0 = cx - 35f * density to cy,
                    start1 = cx + 130f * density to cy,
                    end1 = cx + 35f * density to cy,
                    steps = 18,
                    stepDelayMs = 16L,
                )
                "pan" -> injectTwoFingerGesture(
                    decor = decor,
                    start0 = cx - 50f * density to cy,
                    end0 = cx - 50f * density + 95f * density to cy + 55f * density,
                    start1 = cx + 50f * density to cy,
                    end1 = cx + 50f * density + 95f * density to cy + 55f * density,
                    steps = 16,
                    stepDelayMs = 16L,
                )
                "tap_center" -> injectSingleTap(decor, cx, cy)
                "pinch_and_lift_one" -> injectTwoFingerLiftOne(
                    decor = decor,
                    start0 = cx - 45f * density to cy,
                    end0 = cx - 110f * density to cy,
                    start1 = cx + 45f * density to cy,
                    end1 = cx + 110f * density to cy,
                )
                else -> Log.w(TAG, "unknown pinch_test=$testName")
            }
        }
    }

    private suspend fun injectSingleTap(decor: android.view.View, x: Float, y: Float) {
        val downTime = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(downTime, downTime, MotionEvent.ACTION_DOWN, x, y, 0).apply {
            source = InputDevice.SOURCE_TOUCHSCREEN
        }
        decor.dispatchTouchEvent(down)
        down.recycle()
        delay(55L)
        val up = MotionEvent.obtain(downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x, y, 0).apply {
            source = InputDevice.SOURCE_TOUCHSCREEN
        }
        decor.dispatchTouchEvent(up)
        up.recycle()
    }

    private suspend fun injectTwoFingerGesture(
        decor: android.view.View,
        start0: Pair<Float, Float>,
        end0: Pair<Float, Float>,
        start1: Pair<Float, Float>,
        end1: Pair<Float, Float>,
        steps: Int,
        stepDelayMs: Long,
    ) {
        val downTime = SystemClock.uptimeMillis()
        dispatchPointer(decor, downTime, downTime, MotionEvent.ACTION_DOWN, listOf(0 to start0))
        delay(stepDelayMs)
        dispatchPointer(
            decor,
            downTime,
            SystemClock.uptimeMillis(),
            MotionEvent.ACTION_POINTER_DOWN or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT),
            listOf(0 to start0, 1 to start1),
        )
        for (i in 1..steps) {
            delay(stepDelayMs)
            val t = i.toFloat() / steps.toFloat()
            val p0 = lerp(start0.first, end0.first, t) to lerp(start0.second, end0.second, t)
            val p1 = lerp(start1.first, end1.first, t) to lerp(start1.second, end1.second, t)
            dispatchPointer(decor, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_MOVE, listOf(0 to p0, 1 to p1))
        }
        delay(stepDelayMs)
        dispatchPointer(
            decor,
            downTime,
            SystemClock.uptimeMillis(),
            MotionEvent.ACTION_POINTER_UP or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT),
            listOf(0 to end0, 1 to end1),
        )
        delay(stepDelayMs)
        dispatchPointer(decor, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, listOf(0 to end0))
    }

    private suspend fun injectTwoFingerLiftOne(
        decor: android.view.View,
        start0: Pair<Float, Float>,
        end0: Pair<Float, Float>,
        start1: Pair<Float, Float>,
        end1: Pair<Float, Float>,
    ) {
        val downTime = SystemClock.uptimeMillis()
        dispatchPointer(decor, downTime, downTime, MotionEvent.ACTION_DOWN, listOf(0 to start0))
        delay(16L)
        dispatchPointer(
            decor,
            downTime,
            SystemClock.uptimeMillis(),
            MotionEvent.ACTION_POINTER_DOWN or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT),
            listOf(0 to start0, 1 to start1),
        )
        for (i in 1..12) {
            delay(16L)
            val t = i.toFloat() / 12f
            val p0 = lerp(start0.first, end0.first, t) to lerp(start0.second, end0.second, t)
            val p1 = lerp(start1.first, end1.first, t) to lerp(start1.second, end1.second, t)
            dispatchPointer(decor, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_MOVE, listOf(0 to p0, 1 to p1))
        }
        delay(16L)
        dispatchPointer(
            decor,
            downTime,
            SystemClock.uptimeMillis(),
            MotionEvent.ACTION_POINTER_UP or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT),
            listOf(0 to end0, 1 to end1),
        )
        // Drag the remaining finger briefly to verify post-2-finger suppression blocks accidental scroll/tap.
        for (i in 1..4) {
            delay(16L)
            val p0 = (end0.first + i * 18f) to (end0.second + i * 12f)
            dispatchPointer(decor, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_MOVE, listOf(0 to p0))
        }
        delay(16L)
        dispatchPointer(
            decor,
            downTime,
            SystemClock.uptimeMillis(),
            MotionEvent.ACTION_UP,
            listOf(0 to ((end0.first + 72f) to (end0.second + 48f))),
        )
    }

    private fun dispatchPointer(
        decor: android.view.View,
        downTime: Long,
        eventTime: Long,
        action: Int,
        pointers: List<Pair<Int, Pair<Float, Float>>>,
    ) {
        val props = Array(pointers.size) { idx ->
            MotionEvent.PointerProperties().apply {
                id = pointers[idx].first
                toolType = MotionEvent.TOOL_TYPE_FINGER
            }
        }
        val coords = Array(pointers.size) { idx ->
            MotionEvent.PointerCoords().apply {
                x = pointers[idx].second.first
                y = pointers[idx].second.second
                pressure = 1f
                size = 1f
            }
        }
        val ev = MotionEvent.obtain(
            downTime,
            eventTime,
            action,
            pointers.size,
            props,
            coords,
            0,
            0,
            1f,
            1f,
            0,
            0,
            InputDevice.SOURCE_TOUCHSCREEN,
            0,
        )
        decor.dispatchTouchEvent(ev)
        ev.recycle()
    }

    private fun lerp(a: Float, b: Float, t: Float): Float = a + (b - a) * t

    fun detach() {
        loopbackHost?.stop()
        loopbackHost = null
        scope = null
    }
}
