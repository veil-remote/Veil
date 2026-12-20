package com.veil.android

import com.veil.android.session.ConnectionState
import com.veil.android.session.SessionTransport
import com.veil.android.session.TransportConnection
import com.veil.android.session.VeilSessionClient
import com.veil.protocol.AudioCodec
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioProfile
import com.veil.protocol.AudioStreamConfig
import com.veil.protocol.AudioWireCodec
import com.veil.protocol.ControlRequest
import com.veil.protocol.ControlResponse
import com.veil.protocol.DesktopMode
import com.veil.protocol.DisplaySize
import com.veil.protocol.DockApp
import com.veil.protocol.HostFeature
import com.veil.protocol.HostInfo
import com.veil.protocol.HostPlatform
import com.veil.protocol.LauncherContents
import com.veil.protocol.LauncherWindow
import com.veil.protocol.MenuBar
import com.veil.protocol.Relay
import com.veil.protocol.VeilExtensions
import com.veil.protocol.VideoCodec
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import uniffi.pinnace_ffi.Carrier
import uniffi.pinnace_ffi.Channel as FfiChannel
import uniffi.pinnace_ffi.Frame
import uniffi.pinnace_ffi.Identity
import uniffi.pinnace_ffi.NoHandle
import uniffi.pinnace_ffi.PathKind

private class FakeConnection(
    private val key: String,
    override val carrier: Carrier = Carrier.QUIC,
    override val pathKind: PathKind = PathKind.LAN,
) : TransportConnection {
    val inbound = Channel<Frame>(Channel.UNLIMITED)
    val sentFrames = mutableListOf<Frame>()
    var enteredSession = false
    var closed = false

    override val isPostQuantum: Boolean = true
    override fun rttMs(): UInt = 4u
    override fun peerKey(): String = key
    override fun peerIp(): String = "192.168.1.10"

    override suspend fun send(frame: Frame) {
        sentFrames.add(frame)
    }

    override suspend fun recv(): Frame = inbound.receive()

    override fun enterSession() {
        enteredSession = true
    }

    override fun close() {
        closed = true
        inbound.close()
    }

    fun pushControl(response: ControlResponse) {
        inbound.trySend(Frame(FfiChannel.CONTROL, response.encode(), 0u))
    }

    fun pushBottle(text: String) {
        inbound.trySend(Frame(FfiChannel.BOTTLE, text.toByteArray(Charsets.UTF_8), 0u))
    }
}

private class FakeTransport(private val conn: FakeConnection) : SessionTransport {
    override suspend fun connect(identity: Identity, host: String, port: Int, hostKey: String?): TransportConnection = conn
    override suspend fun connectCached(identity: Identity, hostKey: String): TransportConnection = conn
}

@OptIn(ExperimentalCoroutinesApi::class)
class VeilSessionClientTest {
    private val hostKey = "ab".repeat(32)

    private fun makeClient(scope: CoroutineScope, conn: FakeConnection): VeilSessionClient =
        VeilSessionClient(
            transport = FakeTransport(conn),
            scope = scope,
            cachedIconPathsProvider = { listOf("/Applications/Safari.app") },
        )

    @Test
    fun `enforces veil-ext negotiation and safe hi-fi audio handshake order`() = runTest(StandardTestDispatcher()) {
        val conn = FakeConnection(hostKey)
        val client = makeClient(backgroundScope, conn)

        client.connectToHost(
            identity = Identity(NoHandle),
            hostKey = hostKey,
            addresses = listOf("192.168.1.10:5988"),
            displaySize = DisplaySize(1080, 2400),
            deviceName = "Pixel 9",
            deliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
            muteHostAudio = true,
        )
        advanceTimeBy(100)
        runCurrent()

        // Host greets with baseline Hello
        conn.pushControl(
            ControlResponse.Hello(
                HostInfo("Studio", HostPlatform.MACOS, HostFeature.baselineV1, null, null),
            ),
        )
        runCurrent()

        // Verify Bottle probe sent immediately & BeginSession obeys Android safety rules
        assertEquals(Relay.EXTENSION_PROBE_TEXT, conn.sentFrames[0].payload.decodeToString())
        assertEquals(FfiChannel.BOTTLE, conn.sentFrames[0].channel)
        val beginReq = ControlRequest.decode(conn.sentFrames[1].payload) as ControlRequest.BeginSession
        assertEquals(listOf(VideoCodec.HEVC), beginReq.options.videoCodecs)
        assertEquals(listOf(AudioCodec.OPUS, AudioCodec.AAC_ELD), beginReq.options.audioCodecs)
        assertEquals(VeilSessionClient.DEFAULT_MAX_BITRATE_BPS, beginReq.options.maxBitrate)
        assertEquals(30_000_000, beginReq.options.maxBitrate)
        assertEquals(60, beginReq.options.maxFPS)
        assertFalse(beginReq.options.audio)
        assertFalse(beginReq.options.fullChroma)
        assertFalse(beginReq.options.hdr)

        // Host answers veil-ext/1 with extended flags including DYNAMIC_STREAM_CONTROL
        conn.pushBottle(
            VeilExtensions.encodeExtensionBottle(
                listOf(
                    HostFeature.DYNAMIC_STREAM_CONTROL,
                    HostFeature.FULL_DESKTOP,
                    HostFeature.HIGH_FIDELITY_AUDIO,
                    HostFeature.CURSOR_SHAPE,
                ),
            ),
        )
        runCurrent()
        assertTrue(HostFeature.DYNAMIC_STREAM_CONTROL in client.state.value.hostFeatures)
        assertTrue(HostFeature.HIGH_FIDELITY_AUDIO in client.state.value.hostFeatures)
        assertTrue(HostFeature.FULL_DESKTOP in client.state.value.hostFeatures)

        // Host sends SessionReady
        conn.pushControl(ControlResponse.SessionReady(DisplaySize(1080, 2400), VideoCodec.HEVC, AudioCodec.AAC_ELD))
        runCurrent()
        assertTrue(conn.enteredSession)
        assertEquals(ConnectionState.Streaming, client.state.value.connectionState)
        assertEquals(4, client.rttMs.value)

        val decodedAfterReady = conn.sentFrames
            .drop(2)
            .filter { it.channel == FfiChannel.CONTROL }
            .map { ControlRequest.decode(it.payload) }

        val configReqIndex = decodedAfterReady.indexOfFirst { it is ControlRequest.SetAudioConfig }
        assertTrue(configReqIndex >= 0, "expected SetAudioConfig before SetAudio(true)")
        assertTrue(decodedAfterReady.any { it is ControlRequest.SetMaxBitrate && it.bitrate == 30_000_000 })
        assertTrue(decodedAfterReady.any { it is ControlRequest.SetMaxFPS && it.fps == 60 })
        assertTrue(decodedAfterReady.any { it is ControlRequest.SetScale && it.scale == 1.0 })
        assertTrue(decodedAfterReady.any { it is ControlRequest.TakeControl }, "expected TakeControl on SessionReady")
        assertTrue(decodedAfterReady.any { it is ControlRequest.RequestKeyframe }, "expected immediate RequestKeyframe on SessionReady")
        val configReq = decodedAfterReady[configReqIndex] as ControlRequest.SetAudioConfig
        assertEquals(AudioProfile.AUTO, configReq.profile)
        assertEquals(AudioDeliveryMode.QUALITY_PRIORITY, configReq.deliveryMode)
        assertEquals(true, configReq.muteHostAudio)
        assertFalse(decodedAfterReady.any { it is ControlRequest.SetAudio && it.on })

        // Host applies audio config -> client finally sends SetAudio(true)
        conn.pushControl(
            ControlResponse.AudioConfigApplied(
                AudioStreamConfig(
                    profile = AudioProfile.PCM_LOSSLESS,
                    codec = AudioWireCodec.PCM_INT16_LE,
                    sampleRate = 48_000,
                    channels = 2,
                    frameDurationMs = 20,
                    bitrate = 1_536_000,
                    primingFrames = 0,
                    generation = 1u,
                    deliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
                    muteHostAudio = true,
                ),
            ),
        )
        runCurrent()

        val lastReq = ControlRequest.decode(conn.sentFrames.last().payload)
        assertEquals(ControlRequest.SetAudio(on = true), lastReq)

        // 0ms muteHostAudio hot toggle
        client.setMuteHostAudio(false)
        runCurrent()
        val toggleReq = ControlRequest.decode(conn.sentFrames.last().payload) as ControlRequest.SetAudioConfig
        assertEquals(false, toggleReq.muteHostAudio)
        assertEquals(false, client.state.value.muteHostAudio)

        client.disconnect()
        assertTrue(conn.closed)
    }

    @Test
    fun `monotonic launcherRevision clears vanished activeWindow and cancels quit reconcile on disconnect`() =
        runTest(StandardTestDispatcher()) {
            val conn = FakeConnection(hostKey)
            val client = makeClient(backgroundScope, conn)

            client.connectToHost(
                identity = Identity(NoHandle),
                hostKey = hostKey,
                addresses = listOf("192.168.1.10:5988"),
                displaySize = DisplaySize(1080, 2400),
            )
            advanceTimeBy(100)
            runCurrent()
            conn.pushControl(ControlResponse.Hello(HostInfo("Studio", HostPlatform.MACOS, HostFeature.baselineV1, null, null)))
            conn.pushControl(ControlResponse.SessionReady(DisplaySize(1080, 2400), VideoCodec.HEVC, AudioCodec.AAC_ELD))
            runCurrent()

            val win1 = LauncherWindow(100u, 501, "Doc", "Pages", "/Applications/Pages.app", 800.0, 600.0)
            val win2 = LauncherWindow(200u, 502, "Inbox", "Mail", "/System/Applications/Mail.app", 800.0, 600.0)
            conn.pushControl(
                ControlResponse.Launcher(
                    LauncherContents(
                        windows = listOf(win1, win2),
                        dock = listOf(DockApp("/Applications/Pages.app", "Pages", isRunning = true)),
                        apps = emptyList(),
                    ),
                ),
            )
            conn.pushControl(ControlResponse.MenuBarState(MenuBar(501, "Pages", listOf("Apple", "Pages"))))
            runCurrent()
            assertEquals(1L, client.state.value.launcherRevision)
            assertNotNull(client.state.value.menuBar)

            // Quit action skips loading HUD and schedules [250, 800, 1600]ms reconciliations
            client.pressDockMenuItem("/Applications/Pages.app", listOf(5), "退出 Pages")
            runCurrent()
            assertFalse(client.state.value.dockActionLoading)
            val fetchCountBefore = conn.sentFrames.count {
                it.channel == FfiChannel.CONTROL && ControlRequest.decode(it.payload) is ControlRequest.FetchLauncher
            }

            // At 250ms first reconcile fires
            advanceTimeBy(260)
            runCurrent()
            val fetchCountAfter250 = conn.sentFrames.count {
                it.channel == FfiChannel.CONTROL && ControlRequest.decode(it.payload) is ControlRequest.FetchLauncher
            }
            assertEquals(fetchCountBefore + 1, fetchCountAfter250)

            // Disconnect cancels remaining 800ms / 1600ms reconciles cleanly
            client.disconnect()
            advanceTimeBy(2_000)
            runCurrent()
            assertEquals(ConnectionState.Idle, client.state.value.connectionState)

            // Late stale launcher frame arriving after disconnect must be ignored
            conn.pushControl(
                ControlResponse.Launcher(LauncherContents(listOf(win2), emptyList(), emptyList())),
            )
            runCurrent()
            assertEquals(1L, client.state.value.launcherRevision)
        }

    @Test
    fun `singleApp desktop mode respects pending intent against stale response`() =
        runTest(StandardTestDispatcher()) {
            val conn = FakeConnection(hostKey)
            val client = makeClient(backgroundScope, conn)

            client.connectToHost(
                identity = Identity(NoHandle),
                hostKey = hostKey,
                addresses = listOf("192.168.1.10:5988"),
                displaySize = DisplaySize(1080, 2400),
            )
            advanceTimeBy(100)
            runCurrent()
            conn.pushControl(ControlResponse.Hello(HostInfo("Studio", HostPlatform.MACOS, HostFeature.baselineV1, null, null)))
            conn.pushControl(ControlResponse.SessionReady(DisplaySize(1080, 2400), VideoCodec.HEVC, AudioCodec.AAC_ELD))
            runCurrent()

            client.setDesktopMode(DesktopMode.FULL_DESKTOP)
            runCurrent()
            // Stale SINGLE_APP echo must not clobber pending FULL_DESKTOP intent
            conn.pushControl(ControlResponse.DesktopModeChanged(DesktopMode.SINGLE_APP, DisplaySize(1080, 2400)))
            runCurrent()
            assertEquals(DesktopMode.FULL_DESKTOP, client.state.value.lastRequestedDesktopMode)
            assertEquals(DesktopMode.SINGLE_APP, client.state.value.activeDesktopMode)

            // Matching FULL_DESKTOP confirmation updates activeDesktopMode
            conn.pushControl(ControlResponse.DesktopModeChanged(DesktopMode.FULL_DESKTOP, DisplaySize(2560, 1440)))
            runCurrent()
            assertEquals(DesktopMode.FULL_DESKTOP, client.state.value.activeDesktopMode)
            assertEquals(DisplaySize(2560, 1440), client.state.value.displaySize)

            // Active window lookup stays clean when emptied
            assertNull(client.state.value.activeWindow)
            client.disconnect()
        }

    @Test
    fun `three consecutive desktop mode round trips preserve preferred single-app window and menus`() =
        runTest(StandardTestDispatcher()) {
            val conn = FakeConnection(hostKey)
            val client = makeClient(backgroundScope, conn)
            val settledEvents = mutableListOf<Pair<DesktopMode, DisplaySize>>()
            client.onDesktopModeSettled = { mode, display, _ -> settledEvents.add(mode to display) }

            client.connectToHost(
                identity = Identity(NoHandle),
                hostKey = hostKey,
                addresses = listOf("192.168.1.10:5988"),
                displaySize = DisplaySize(1080, 2400),
                preferredDesktopMode = DesktopMode.SINGLE_APP,
            )
            advanceTimeBy(100)
            runCurrent()
            conn.pushControl(ControlResponse.Hello(HostInfo("Studio", HostPlatform.MACOS, HostFeature.baselineV1, null, null)))
            conn.pushBottle(VeilExtensions.encodeExtensionBottle(listOf(HostFeature.FULL_DESKTOP)))
            conn.pushControl(ControlResponse.SessionReady(DisplaySize(1080, 2400), VideoCodec.HEVC, AudioCodec.AAC_ELD))
            runCurrent()

            val safari = LauncherWindow(101u, 700, "Docs", "Safari", "/Applications/Safari.app", 1080.0, 2400.0)
            conn.pushControl(ControlResponse.Launcher(LauncherContents(listOf(safari), emptyList(), emptyList())))
            runCurrent()
            client.showWindow(safari.id, safari.pid)
            runCurrent()
            assertEquals(safari, client.state.value.activeWindow)
            assertEquals(safari, client.state.value.lastSingleAppWindow)

            repeat(3) {
                client.setDesktopMode(DesktopMode.FULL_DESKTOP, DisplaySize(1080, 2400))
                runCurrent()
                conn.pushControl(ControlResponse.DesktopModeChanged(DesktopMode.FULL_DESKTOP, DisplaySize(1152, 748)))
                runCurrent()
                assertEquals(DesktopMode.FULL_DESKTOP, client.state.value.activeDesktopMode)
                assertEquals(DisplaySize(1152, 748), client.state.value.displaySize)
                assertNull(client.state.value.activeWindow)
                assertEquals(safari, client.state.value.lastSingleAppWindow)

                client.setDesktopMode(DesktopMode.SINGLE_APP, DisplaySize(1080, 2400))
                runCurrent()
                conn.pushControl(ControlResponse.DesktopModeChanged(DesktopMode.SINGLE_APP, DisplaySize(1080, 2400)))
                runCurrent()
                assertEquals(DesktopMode.SINGLE_APP, client.state.value.activeDesktopMode)
                assertEquals(DisplaySize(1080, 2400), client.state.value.displaySize)
                assertEquals(safari, client.state.value.lastSingleAppWindow)
            }
            assertEquals(6, settledEvents.size)
            client.disconnect()
        }

    @Test
    fun `initial FULL_DESKTOP preference waits for SessionReady and explicitly requests SetDesktopMode`() =
        runTest(StandardTestDispatcher()) {
            val conn = FakeConnection(hostKey)
            val client = makeClient(backgroundScope, conn)

            client.connectToHost(
                identity = Identity(NoHandle),
                hostKey = hostKey,
                addresses = listOf("192.168.1.10:5988"),
                displaySize = DisplaySize(1080, 2400),
                preferredDesktopMode = DesktopMode.FULL_DESKTOP,
            )
            advanceTimeBy(100)
            runCurrent()
            // Before SessionReady, activeDesktopMode MUST stay SINGLE_APP (Host default)
            assertEquals(DesktopMode.SINGLE_APP, client.state.value.activeDesktopMode)

            conn.pushControl(ControlResponse.Hello(HostInfo("Studio", HostPlatform.MACOS, HostFeature.baselineV1, null, null)))
            conn.pushBottle(VeilExtensions.encodeExtensionBottle(listOf(HostFeature.FULL_DESKTOP)))
            conn.pushControl(ControlResponse.SessionReady(DisplaySize(1080, 2400), VideoCodec.HEVC, AudioCodec.AAC_ELD))
            runCurrent()

            val modeReqs = conn.sentFrames
                .filter { it.channel == FfiChannel.CONTROL }
                .map { ControlRequest.decode(it.payload) }
                .filterIsInstance<ControlRequest.SetDesktopMode>()
            assertEquals(1, modeReqs.size)
            assertEquals(DesktopMode.FULL_DESKTOP, modeReqs.first().mode)
            client.disconnect()
        }

    @Test
    fun `multi-menu cache retains fetched menus and clears on pid change`() =
        runTest(StandardTestDispatcher()) {
            val conn = FakeConnection(hostKey)
            val client = makeClient(backgroundScope, conn)
            client.connectToHost(
                identity = Identity(NoHandle),
                hostKey = hostKey,
                addresses = listOf("192.168.1.10:5988"),
                displaySize = DisplaySize(1080, 2400),
            )
            advanceTimeBy(100)
            runCurrent()
            conn.pushControl(ControlResponse.Hello(HostInfo("Studio", HostPlatform.MACOS, HostFeature.baselineV1, null, null)))
            conn.pushControl(ControlResponse.SessionReady(DisplaySize(1080, 2400), VideoCodec.HEVC, AudioCodec.AAC_ELD))
            conn.pushControl(ControlResponse.MenuBarState(MenuBar(501, "Safari", listOf("Apple", "Safari", "文件"))))
            runCurrent()

            client.fetchMenu(501, 0)
            client.fetchMenu(501, 2)
            runCurrent()
            assertTrue(0 in client.state.value.loadingMenuIndices && 2 in client.state.value.loadingMenuIndices)

            conn.pushControl(ControlResponse.Menu(501, 0, listOf(com.veil.protocol.MenuItem("关于本机"))))
            conn.pushControl(ControlResponse.Menu(501, 2, listOf(com.veil.protocol.MenuItem("新建窗口"))))
            runCurrent()
            assertEquals(2, client.state.value.fetchedMenus.size)
            assertTrue(client.state.value.loadingMenuIndices.isEmpty())

            // Switching foreground app resets cached menus
            conn.pushControl(ControlResponse.MenuBarState(MenuBar(502, "Finder", listOf("Apple", "访达", "文件"))))
            runCurrent()
            assertTrue(client.state.value.fetchedMenus.isEmpty())
            client.disconnect()
        }

    @Test
    fun `app library open fetches once without 2_5s poll storm and deduplicates identical launcher updates`() =
        runTest(StandardTestDispatcher()) {
            val conn = FakeConnection(hostKey)
            val client = makeClient(backgroundScope, conn)
            client.connectToHost(
                identity = Identity(NoHandle),
                hostKey = hostKey,
                addresses = listOf("192.168.1.10:5988"),
                displaySize = DisplaySize(1080, 2400),
            )
            advanceTimeBy(100)
            runCurrent()
            conn.pushControl(ControlResponse.Hello(HostInfo("Studio", HostPlatform.MACOS, HostFeature.baselineV1, null, null)))
            conn.pushControl(ControlResponse.SessionReady(DisplaySize(1080, 2400), VideoCodec.HEVC, AudioCodec.AAC_ELD))
            runCurrent()

            conn.sentFrames.clear()
            client.setAppLibraryOpen(true)
            runCurrent()
            val afterOpen = conn.sentFrames.count {
                it.channel == FfiChannel.CONTROL && ControlRequest.decode(it.payload) is ControlRequest.FetchLauncher
            }
            assertEquals(1, afterOpen)

            advanceTimeBy(10_000L)
            runCurrent()
            val after10s = conn.sentFrames.count {
                it.channel == FfiChannel.CONTROL && ControlRequest.decode(it.payload) is ControlRequest.FetchLauncher
            }
            assertEquals(1, after10s, "Drawer open must not trigger a 2.5s FetchLauncher poll storm")

            val contents = LauncherContents(
                windows = listOf(LauncherWindow(1u, 10, "Downloads", "Finder", "/System/Library/CoreServices/Finder.app", 900.0, 600.0)),
                dock = emptyList(),
                apps = emptyList(),
            )
            conn.pushControl(ControlResponse.Launcher(contents))
            runCurrent()
            val rev1 = client.state.value.launcherRevision
            conn.pushControl(ControlResponse.Launcher(contents))
            runCurrent()
            assertEquals(rev1, client.state.value.launcherRevision, "Unchanged LauncherContents must not churn revision")
            client.disconnect()
        }

    @Test
    fun `fetchLauncher toggles isFetchingLauncherThumbnails and clears after shimmer window`() =
        runTest(StandardTestDispatcher()) {
            val conn = FakeConnection(hostKey)
            val client = VeilSessionClient(
                transport = FakeTransport(conn),
                scope = backgroundScope,
                cachedIconPathsProvider = { emptyList() },
                hasCachedThumbnailProvider = { _, _ -> false },
            )
            client.connectToHost(
                identity = Identity(NoHandle),
                hostKey = hostKey,
                addresses = listOf("192.168.1.10:5988"),
                displaySize = DisplaySize(1080, 2400),
            )
            advanceTimeBy(100)
            runCurrent()
            conn.pushControl(ControlResponse.Hello(HostInfo("Studio", HostPlatform.MACOS, HostFeature.baselineV1, null, null)))
            conn.pushControl(ControlResponse.SessionReady(DisplaySize(1080, 2400), VideoCodec.HEVC, AudioCodec.AAC_ELD))
            runCurrent()

            client.setAppLibraryOpen(true)
            runCurrent()
            assertTrue(client.isFetchingLauncherThumbnails.value)

            advanceTimeBy(VeilSessionClient.LAUNCHER_FETCH_SHIMMER_MS + 100L)
            runCurrent()
            assertFalse(client.isFetchingLauncherThumbnails.value)
            client.disconnect()
        }
}
