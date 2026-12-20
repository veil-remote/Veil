package com.veil.android

import com.veil.android.input.GestureAction
import com.veil.android.input.Point2D
import com.veil.android.input.TouchscreenGestureEngine
import com.veil.android.input.TrackpadGestureEngine
import com.veil.android.session.SessionTransport
import com.veil.android.session.TransportConnection
import com.veil.android.session.VeilSessionClient
import com.veil.android.storage.AppSettings
import com.veil.android.storage.InputMode
import com.veil.android.ui.library.AppLibraryLayout
import com.veil.android.ui.session.SessionViewportGeometry
import com.veil.android.ui.session.VideoRectPx
import com.veil.protocol.AudioCodec
import com.veil.protocol.ControlRequest
import com.veil.protocol.ControlResponse
import com.veil.protocol.Controller
import com.veil.protocol.DisplaySize
import com.veil.protocol.HostFeature
import com.veil.protocol.HostInfo
import com.veil.protocol.HostPlatform
import com.veil.protocol.InputEvent
import com.veil.protocol.PointerButtons
import com.veil.protocol.VideoCodec
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import uniffi.pinnace_ffi.Carrier
import uniffi.pinnace_ffi.Channel as FfiChannel
import uniffi.pinnace_ffi.Frame
import uniffi.pinnace_ffi.Identity
import uniffi.pinnace_ffi.NoHandle
import uniffi.pinnace_ffi.PathKind

private class InputTestConnection(private val key: String) : TransportConnection {
    val inbound = Channel<Frame>(Channel.UNLIMITED)
    val sentFrames = mutableListOf<Frame>()

    override val carrier: Carrier = Carrier.QUIC
    override val pathKind: PathKind = PathKind.LAN
    override val isPostQuantum: Boolean = true
    override fun rttMs(): UInt = 3u
    override fun peerKey(): String = key
    override fun peerIp(): String = "192.168.1.20"
    override suspend fun send(frame: Frame) { sentFrames.add(frame) }
    override suspend fun recv(): Frame = inbound.receive()
    override fun enterSession() = Unit
    override fun close() { inbound.close() }

    fun pushControl(resp: ControlResponse) {
        inbound.trySend(Frame(FfiChannel.CONTROL, resp.encode(), 0u))
    }
}

private class InputTestTransport(private val conn: InputTestConnection) : SessionTransport {
    override suspend fun connect(identity: Identity, host: String, port: Int, hostKey: String?): TransportConnection = conn
    override suspend fun connectCached(identity: Identity, hostKey: String): TransportConnection = conn
}

@OptIn(ExperimentalCoroutinesApi::class)
class InputPipelineTest {
    @Test
    fun `default input mode is touchscreen matching iOS`() {
        assertEquals(InputMode.TOUCHSCREEN, AppSettings().inputMode)
        assertEquals(InputMode.TOUCHSCREEN, InputMode.fromRawValue(null))
        assertEquals(InputMode.TOUCHSCREEN, InputMode.fromRawValue("unknown"))
        assertEquals(InputMode.TRACKPAD, InputMode.fromRawValue("trackpad"))
    }

    @Test
    fun `touchscreen and trackpad taps emit pointer down plus delayed release normalized to videoRect`() {
        // Video starts at (100, 200) with size 800x600 (letterboxed inside larger screen)
        val videoRect = VideoRectPx(left = 100f, top = 200f, width = 800f, height = 600f)
        val (nx, ny) = SessionViewportGeometry.normalizeTouchToVideo(touchX = 500f, touchY = 350f, videoRect = videoRect)
        assertEquals(0.5, nx, 1e-6)
        assertEquals(0.25, ny, 1e-6)

        val touch = TouchscreenGestureEngine()
        val touchActions = touch.handleTap(Point2D(nx, ny), timestampSec = 1.0)
        assertTrue(touchActions.any { it is GestureAction.Pointer && it.buttons == PointerButtons.LEFT && it.x == 0.5 && it.y == 0.25 })
        assertTrue(touchActions.any { it is GestureAction.DelayedPointerRelease && it.delayMs == 25 && it.x == 0.5 && it.y == 0.25 })

        val trackpad = TrackpadGestureEngine()
        val padActions = trackpad.handleTap(timestampSec = 1.0)
        assertTrue(padActions.any { it is GestureAction.Pointer && it.buttons == PointerButtons.LEFT && it.x == 0.5 && it.y == 0.5 })
        assertTrue(padActions.any { it is GestureAction.DelayedPointerRelease && it.delayMs == 25 })
    }

    @Test
    fun `session sends takeControl on ready, auto-reclaims on input, and delivers delayed pointer up`() =
        runTest(StandardTestDispatcher()) {
            val hostKey = "cd".repeat(32)
            val conn = InputTestConnection(hostKey)
            val client = VeilSessionClient(transport = InputTestTransport(conn), scope = backgroundScope)

            client.connectToHost(
                identity = Identity(NoHandle),
                hostKey = hostKey,
                addresses = listOf("192.168.1.20:5988"),
                displaySize = DisplaySize(1560, 822),
            )
            advanceTimeBy(100)
            runCurrent()

            conn.pushControl(ControlResponse.Hello(HostInfo("Mac", HostPlatform.MACOS, HostFeature.baselineV1, null, null)))
            conn.pushControl(ControlResponse.SessionReady(DisplaySize(1560, 822), VideoCodec.HEVC, AudioCodec.AAC_ELD))
            runCurrent()

            val readyControls = conn.sentFrames
                .filter { it.channel == FfiChannel.CONTROL }
                .map { ControlRequest.decode(it.payload) }
            assertTrue(readyControls.any { it is ControlRequest.TakeControl })
            assertTrue(readyControls.any { it is ControlRequest.RequestKeyframe })

            // Host temporarily hands control to another viewer -> next tap reclaims control
            conn.pushControl(ControlResponse.ControllerChanged(Controller.Other("iPhone"), showsWindow = true))
            runCurrent()
            conn.sentFrames.clear()

            client.sendInput(InputEvent.Pointer(0.3, 0.4, PointerButtons.LEFT))
            client.sendDelayedPointerRelease(0.3, 0.4, delayMs = 25L)
            runCurrent()

            assertTrue(
                conn.sentFrames.any {
                    it.channel == FfiChannel.CONTROL && ControlRequest.decode(it.payload) is ControlRequest.TakeControl
                },
            )
            assertTrue(
                conn.sentFrames.any {
                    it.channel == FfiChannel.INPUT &&
                        (InputEvent.decode(it.payload) as? InputEvent.Pointer)?.buttons == PointerButtons.LEFT
                },
            )

            advanceTimeBy(30L)
            runCurrent()
            assertTrue(
                conn.sentFrames.any {
                    it.channel == FfiChannel.INPUT &&
                        (InputEvent.decode(it.payload) as? InputEvent.Pointer)?.buttons == PointerButtons.NONE
                },
            )
            client.disconnect()
        }

    @Test
    fun `app library three-column layout constants match redesigned iOS proportions`() {
        assertEquals(
            1.0f,
            AppLibraryLayout.PHONE_WINDOWS_WEIGHT + AppLibraryLayout.PHONE_DOCK_WEIGHT + AppLibraryLayout.PHONE_APPS_WEIGHT,
            0.001f,
        )
        assertEquals(
            1.0f,
            AppLibraryLayout.TABLET_WINDOWS_WEIGHT + AppLibraryLayout.TABLET_DOCK_WEIGHT + AppLibraryLayout.TABLET_APPS_WEIGHT,
            0.001f,
        )
        assertEquals(2, AppLibraryLayout.WINDOW_GRID_COLUMNS)
        assertEquals(3, AppLibraryLayout.PHONE_ALL_APPS_COLUMNS)
        assertEquals(5, AppLibraryLayout.TABLET_ALL_APPS_COLUMNS)
        assertEquals(1200, AppLibraryLayout.SKELETON_SHIMMER_MS)
        assertEquals(300, AppLibraryLayout.SKELETON_CROSSFADE_MS)
    }

    @Test
    fun `video decoder output epoch gating drops stale pre-flush frames and renders post-flush frames`() {
        // Before flush: epoch 1 == codecEpoch 1 -> render
        assertTrue(com.veil.android.video.HevcVideoDecoder.shouldRenderOutputBuffer(infoSize = 4096, currentEpoch = 1L, codecEpoch = 1L))
        // Between caller increment (2) and handler flush completing (still 1) -> drop stale frame
        org.junit.jupiter.api.Assertions.assertFalse(
            com.veil.android.video.HevcVideoDecoder.shouldRenderOutputBuffer(infoSize = 4096, currentEpoch = 2L, codecEpoch = 1L),
        )
        // After handler flush advances codecEpoch to 2 -> render all subsequent frames!
        assertTrue(com.veil.android.video.HevcVideoDecoder.shouldRenderOutputBuffer(infoSize = 4096, currentEpoch = 2L, codecEpoch = 2L))
        // Empty EOS/config buffers never render
        org.junit.jupiter.api.Assertions.assertFalse(
            com.veil.android.video.HevcVideoDecoder.shouldRenderOutputBuffer(infoSize = 0, currentEpoch = 2L, codecEpoch = 2L),
        )
    }

    @Test
    fun `touchscreen single-finger pan emits scroll events with zero left-button drag`() {
        val touch = TouchscreenGestureEngine()
        val viewport = com.veil.android.input.Size2D(400.0, 800.0)
        val anchor = Point2D(0.5, 0.6)

        val began = touch.routeSingleFingerPan(
            phase = com.veil.android.input.GesturePhase.BEGAN,
            anchorNormalized = anchor,
            translationDp = Point2D.ZERO,
            velocityDp = Point2D.ZERO,
            viewportSizeDp = viewport,
        )
        val changed = touch.routeSingleFingerPan(
            phase = com.veil.android.input.GesturePhase.CHANGED,
            anchorNormalized = anchor,
            translationDp = Point2D(0.0, -120.0),
            velocityDp = Point2D(0.0, -500.0),
            viewportSizeDp = viewport,
        )
        val ended = touch.routeSingleFingerPan(
            phase = com.veil.android.input.GesturePhase.ENDED,
            anchorNormalized = anchor,
            translationDp = Point2D(0.0, -120.0),
            velocityDp = Point2D(0.0, -500.0),
            viewportSizeDp = viewport,
        )
        val all = began + changed + ended

        assertTrue(all.none { it is GestureAction.Pointer }, "Single-finger pan in Touchscreen mode must never emit Pointer/drag events")
        val scrolls = all.filterIsInstance<GestureAction.Scroll>()
        assertTrue(scrolls.any { it.phase == com.veil.protocol.ScrollGesturePhase.BEGAN })
        assertTrue(scrolls.any { it.phase == com.veil.protocol.ScrollGesturePhase.CHANGED && it.dy < 0.0 })
        assertTrue(scrolls.any { it.phase == com.veil.protocol.ScrollGesturePhase.ENDED })
        assertTrue(scrolls.any { it.phase == com.veil.protocol.ScrollGesturePhase.MOMENTUM_BEGAN })
    }

    @Test
    fun `touchscreen long-press stationary emits right-click, long-press move emits left drag, pinch cancels scroll`() {
        val touch = TouchscreenGestureEngine()
        val rect = com.veil.android.input.Rect2D(0.0, 0.0, 400.0, 800.0)

        // Stationary long-press -> right click
        touch.handleLongPress(com.veil.android.input.GesturePhase.BEGAN, Point2D(200.0, 400.0), rect)
        val rightClick = touch.handleLongPress(com.veil.android.input.GesturePhase.ENDED, Point2D(200.0, 400.0), rect)
        assertTrue(rightClick.any { it is GestureAction.Pointer && it.buttons == PointerButtons.RIGHT })

        // Long-press + move past threshold -> left drag + release
        touch.handleLongPress(com.veil.android.input.GesturePhase.BEGAN, Point2D(200.0, 400.0), rect)
        val dragStart = touch.handleLongPress(com.veil.android.input.GesturePhase.CHANGED, Point2D(240.0, 400.0), rect)
        val dragEnd = touch.handleLongPress(com.veil.android.input.GesturePhase.ENDED, Point2D(280.0, 400.0), rect)
        assertTrue(dragStart.any { it is GestureAction.Pointer && it.buttons == PointerButtons.LEFT })
        assertTrue(dragEnd.any { it is GestureAction.Pointer && it.buttons == PointerButtons.NONE })

        // Pinch cancels active scroll cleanly and emits Magnify
        touch.routeSingleFingerPan(
            com.veil.android.input.GesturePhase.BEGAN,
            Point2D(0.5, 0.5),
            Point2D.ZERO,
            Point2D.ZERO,
            com.veil.android.input.Size2D(rect.width, rect.height),
        )
        val pinchBegan = touch.handlePinch(com.veil.android.input.GesturePhase.BEGAN, Point2D(0.5, 0.5), 1.0)
        assertTrue(pinchBegan.any { it is GestureAction.Scroll && it.phase == com.veil.protocol.ScrollGesturePhase.ENDED })
        assertTrue(pinchBegan.any { it is GestureAction.Magnify && it.phase == com.veil.protocol.MagnifyPhase.BEGAN })
        val pinchChanged = touch.handlePinch(com.veil.android.input.GesturePhase.CHANGED, Point2D(0.5, 0.5), 1.25)
        assertTrue(pinchChanged.any { it is GestureAction.Magnify && it.phase == com.veil.protocol.MagnifyPhase.CHANGED && it.amount > 0.0 })
        val pinchEnded = touch.handlePinch(com.veil.android.input.GesturePhase.ENDED, Point2D(0.5, 0.5), 1.25)
        assertTrue(pinchEnded.any { it is GestureAction.Magnify && it.phase == com.veil.protocol.MagnifyPhase.ENDED })
    }
}
