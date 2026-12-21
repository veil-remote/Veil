package com.veil.android

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import com.veil.android.audio.VeilAudioPlayer
import com.veil.android.discovery.LanDiscoveryService
import com.veil.android.input.ShortcutExecutor
import com.veil.android.input.TouchscreenGestureEngine
import com.veil.android.input.TrackpadGestureEngine
import com.veil.android.network.CloudflareRemoteService
import com.veil.android.network.TailnetService
import com.veil.android.network.WakeOnLANService
import com.veil.android.network.WakeResult
import com.veil.android.session.ClipboardSyncMonitor
import com.veil.android.session.ForcedRouteMode
import com.veil.android.session.NetworkPathSignature
import com.veil.android.session.VeilSessionClient
import com.veil.android.storage.AppSettingsStore
import com.veil.android.storage.AudioQualityPreference
import com.veil.android.storage.DeviceIdentityStore
import com.veil.android.storage.DisplayPreset
import com.veil.android.storage.HostPasswordStore
import com.veil.android.storage.HostQualitySettings
import com.veil.android.storage.HostShortcutConfig
import com.veil.android.storage.InputMode
import com.veil.android.storage.LauncherAssetCache
import com.veil.android.storage.TrustedHost
import com.veil.android.storage.TrustedHostStore
import com.veil.android.storage.VideoScaleMode
import com.veil.android.video.HevcVideoDecoder
import com.veil.android.video.MaskDismissalEvidenceMachine
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.Blob
import com.veil.protocol.DesktopMode
import com.veil.protocol.DisplaySize
import com.veil.protocol.HostFeature
import com.veil.protocol.LauncherWindow
import com.veil.protocol.Relay
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.net.InetSocketAddress
import java.net.Socket

/**
 * Coordinates all Phase 2 engines (identity, password store, trusted hosts, settings, NSD discovery,
 * launcher cache, `VeilSessionClient`, `HevcVideoDecoder`, `MaskDismissalEvidenceMachine`,
 * `VeilAudioPlayer`, gesture & shortcut engines) for the Jetpack Compose UI layer.
 */
class VeilAppController(private val appContext: Context) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    val identityStore = DeviceIdentityStore(appContext)
    val passwordStore = HostPasswordStore(appContext)
    val hostStore = TrustedHostStore(appContext)
    val settingsStore = AppSettingsStore(appContext)
    val discovery = LanDiscoveryService(appContext)
    val assetCache = LauncherAssetCache(appContext)
    val audioPlayer = VeilAudioPlayer(appContext)
    val tailnetService = TailnetService(appContext)
    val cloudflareService = CloudflareRemoteService(appContext)
    val trackpadEngine = TrackpadGestureEngine()
    val touchscreenEngine = TouchscreenGestureEngine()
    val clipboardMonitor = ClipboardSyncMonitor(appContext) { text ->
        if (_inSession.value) {
            session.setClipboard(text)
        }
    }

    private val maskMachine = MaskDismissalEvidenceMachine()
    private var maskPollJob: Job? = null

    private val _inSession = MutableStateFlow(false)
    val inSession: StateFlow<Boolean> = _inSession.asStateFlow()

    private val _maskVisible = MutableStateFlow(false)
    val maskVisible: StateFlow<Boolean> = _maskVisible.asStateFlow()

    private val _videoDimensions = MutableStateFlow(1920 to 1080)
    val videoDimensions: StateFlow<Pair<Int, Int>> = _videoDimensions.asStateFlow()

    private val _activeConnectingHost = MutableStateFlow<TrustedHost?>(null)
    val activeConnectingHost: StateFlow<TrustedHost?> = _activeConnectingHost.asStateFlow()

    private val _pairingTargetAddress = MutableStateFlow<String?>(null)
    val pairingTargetAddress: StateFlow<String?> = _pairingTargetAddress.asStateFlow()

    private val _reachableHostKeys = MutableStateFlow<Set<String>>(emptySet())
    val reachableHostKeys: StateFlow<Set<String>> = _reachableHostKeys.asStateFlow()

    private val _openLibraryPromptSeq = MutableStateFlow(0L)
    val openLibraryPromptSeq: StateFlow<Long> = _openLibraryPromptSeq.asStateFlow()

    private val _openCloudflareSettingsSeq = MutableStateFlow(0L)
    val openCloudflareSettingsSeq: StateFlow<Long> = _openCloudflareSettingsSeq.asStateFlow()

    @Volatile var debugForcedRoute: ForcedRouteMode = ForcedRouteMode.NONE

    private val _lastSessionHostKey = MutableStateFlow<String?>(null)
    val lastSessionHostKey: StateFlow<String?> = _lastSessionHostKey.asStateFlow()

    private val _disconnectFrozenFrame = MutableStateFlow<Bitmap?>(null)
    val disconnectFrozenFrame: StateFlow<Bitmap?> = _disconnectFrozenFrame.asStateFlow()

    private val _reconnectBridgeFrame = MutableStateFlow<Bitmap?>(null)
    val reconnectBridgeFrame: StateFlow<Bitmap?> = _reconnectBridgeFrame.asStateFlow()

    @Volatile var captureDisconnectFrame: (() -> Bitmap?)? = null
    @Volatile private var pendingExplicitWindowSwitchAtMs: Long = 0L
    @Volatile private var lastSwitchRefreshAtMs: Long = 0L

    private var hostProbeJob: Job? = null
    private var singleAppRestoreJob: Job? = null
    private var inForeground: Boolean = false
    private var preferredViewportDisplaySize: DisplaySize? = null
    private var lastSentResizeSize: DisplaySize? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    val hasRenderedFirstFrame: StateFlow<Boolean> get() = videoDecoder.hasRenderedFirstFrame
    val hasRenderedFrameInConnection: StateFlow<Boolean> get() = videoDecoder.hasRenderedFrameInConnection

    var savePasswordConsent: Boolean = passwordStore.canUseBiometricAuth()
    var initialFullScreenLibrary: Boolean = false
        private set

    val session = VeilSessionClient(
        cachedIconPathsProvider = { hostKey -> assetCache.cachedIconPaths(hostKey) },
        hasCachedThumbnailProvider = { hostKey, windowId -> assetCache.hasCachedThumbnail(hostKey, windowId) },
    )

    val videoDecoder: HevcVideoDecoder = HevcVideoDecoder(
        onRequestKeyframe = { session.requestKeyframe() },
        onOutputDimensionsChanged = { w, h ->
            _videoDimensions.value = w to h
            maskMachine.noteDisplayEvent(DisplaySize(w, h))
        },
        onFrameRendered = { w, h, frameSeq ->
            session.noteVideoFrameRenderedInConnection()
            if (_reconnectBridgeFrame.value != null && videoDecoder.hasRenderedFrameInConnection.value) {
                _reconnectBridgeFrame.value = null
            }
            maskMachine.noteDecodedFrame(w, h, frameSeq = frameSeq)
            pollMaskState()
        },
        telemetry = session.videoTelemetry,
    )

    val shortcutExecutor = ShortcutExecutor(
        sendInput = session::sendInput,
        onToggleKeyboard = { /* Handled via SessionScreen accessory controls */ },
        onOpenAppLibrary = { session.setAppLibraryOpen(true) },
        onToggleHostMute = { setMuteHostAudio(!session.state.value.muteHostAudio) },
        onScreenshot = { /* Triggers remote Shift+Cmd+4 */ },
        onDisconnect = { disconnectSession() },
    )

    private var lastSyncedAudioMix: Boolean? = null
    private var lastSyncedClipboard: Boolean? = null
    private var lastSyncedMuteHost: Boolean? = null
    private var lastSyncedAudioProfile: AudioQualityPreference? = null
    private var lastSyncedDataSaver: Boolean? = null

    init {
        wireCallbacks()
        observeSettingsSync()
        scope.launch {
            videoDecoder.hasRenderedFrameInConnection.collect { rendered ->
                if (rendered) {
                    session.noteVideoFrameRenderedInConnection()
                    _reconnectBridgeFrame.value = null
                }
            }
        }
        registerNetworkPathMonitor()
        tailnetService.resumeIfPersisted()
        discovery.startDiscovery()
    }

    private fun observeSettingsSync() {
        scope.launch {
            settingsStore.settings.collect { s ->
                if (lastSyncedAudioMix != s.allowAudioMixWithOthers) {
                    lastSyncedAudioMix = s.allowAudioMixWithOthers
                    audioPlayer.setAllowMixWithOthers(s.allowAudioMixWithOthers)
                }
                if (lastSyncedClipboard != s.clipboardSyncEnabled) {
                    lastSyncedClipboard = s.clipboardSyncEnabled
                    clipboardMonitor.setEnabled(s.clipboardSyncEnabled)
                }
                if (lastSyncedMuteHost != null && lastSyncedMuteHost != s.muteHostAudio) {
                    session.setMuteHostAudio(s.muteHostAudio)
                }
                lastSyncedMuteHost = s.muteHostAudio
                if (lastSyncedAudioProfile != null && lastSyncedAudioProfile != s.preferredAudioProfile) {
                    session.setAudioProfile(s.preferredAudioProfile.profile)
                }
                lastSyncedAudioProfile = s.preferredAudioProfile
                if (lastSyncedDataSaver != null && lastSyncedDataSaver != s.adaptiveDataSaver && _inSession.value) {
                    val activeHost = currentTrustedHost()
                    val resolved = (activeHost?.qualitySettings ?: HostQualitySettings()).resolve(s.adaptiveDataSaver)
                    session.applyStreamQuality(resolved)
                }
                lastSyncedDataSaver = s.adaptiveDataSaver
            }
        }
    }

    private fun wireCallbacks() {
        session.onVideoPacket = { packet, _ ->
            videoDecoder.enqueuePacket(packet)
        }
        session.onAudioConfigApplied = { config ->
            if (session.state.value.audioEnabled) {
                audioPlayer.applyConfig(config)
            }
        }
        session.onAudioFrame = { raw ->
            audioPlayer.pushRawAudioFrame(raw)
        }
        session.onBlobReceived = { blob ->
            val hostKey = session.state.value.hostKey
            if (hostKey != null) {
                scope.launch(Dispatchers.IO) {
                    when (blob) {
                        is Blob.AppIcon -> assetCache.storeIconPng(hostKey, blob.path, blob.png)
                        is Blob.WindowThumbnail -> assetCache.storeWindowThumbnail(hostKey, blob.id, blob.jpeg)
                        is Blob.Preview -> assetCache.storeHostPreviewBytes(hostKey, blob.jpeg)
                        else -> Unit
                    }
                }
            }
        }
        session.onLauncherUpdated = { hostKey, contents ->
            scope.launch(Dispatchers.IO) {
                assetCache.clearMissingThumbKeys(hostKey)
                assetCache.storeLauncher(hostKey, contents)
                // Warm window thumbnails FIRST so drawer previews appear immediately without icon starvation.
                val winIds = contents.windows.map { it.id }
                val warmedThumbs = assetCache.warmWindowThumbnails(hostKey, winIds)
                Log.i(THUMBS_TAG, "onLauncherUpdated ${assetCache.formatThumbStats(hostKey, winIds)} warmed=$warmedThumbs")
                contents.dock.forEach { assetCache.getIconBitmap(hostKey, it.path) }
                contents.apps.take(48).forEach { assetCache.getIconBitmap(hostKey, it.path) }
            }
        }
        session.onPruneThumbnails = { hostKey, activeIds ->
            scope.launch(Dispatchers.IO) { assetCache.pruneThumbnails(hostKey, activeIds) }
        }
        session.onInvalidSavedPassword = { hostKey ->
            passwordStore.clearPassword(hostKey)
        }
        session.onClipboardText = { text ->
            clipboardMonitor.applyRemoteClipboard(text)
        }
        session.onHostPaired = { hostKey, hostName, address, passwordUsed ->
            scope.launch {
                val now = System.currentTimeMillis()
                val host = TrustedHost(
                    hostKey = hostKey,
                    name = hostName.ifBlank { address },
                    addresses = listOf(address),
                    lastConnectedAtMs = now,
                    muteHostAudio = true,
                )
                hostStore.upsert(host)
                if (savePasswordConsent && !passwordUsed.isNullOrEmpty()) {
                    // Save using app keystore fallback immediately after pairing (no second prompt interruption)
                    passwordStore.savePasswordAppFallback(hostKey, passwordUsed)
                }
                _pairingTargetAddress.value = null
                _activeConnectingHost.value = host
                _lastSessionHostKey.value = host.hostKey.trim().lowercase()
            }
        }
        session.onWindowLaunched = onLaunch@{ winId ->
            val nowMs = System.nanoTime() / 1_000_000L
            val wasExplicit = pendingExplicitWindowSwitchAtMs > 0L &&
                (nowMs - pendingExplicitWindowSwitchAtMs) <= EXPLICIT_SWITCH_WINDOW_MS
            if (wasExplicit) {
                pendingExplicitWindowSwitchAtMs = 0L
            }
            if (!maskMachine.isActive && !wasExplicit) {
                Log.i(FLICKER_TAG, "ignore unsolicited onWindowLaunched winId=$winId")
                return@onLaunch
            }
            if (maskMachine.isActive) {
                maskMachine.setMinimumQualifyingFrameSeq(videoDecoder.decodedFrameCount + 1L)
                maskMachine.markHostLaunchConfirmed(winId)
                scheduleMaskPoll()
            }
            if (nowMs - lastSwitchRefreshAtMs >= SWITCH_REFRESH_COOLDOWN_MS) {
                lastSwitchRefreshAtMs = nowMs
                videoDecoder.requestRefreshWithoutFlush("window_launched winId=$winId")
            }
            Log.i(
                FLICKER_TAG,
                "onWindowLaunched winId=$winId explicit=$wasExplicit maskActive=${maskMachine.isActive} decodedFrames=${videoDecoder.decodedFrameCount}",
            )
        }
        session.onWindowSettled = { id, w, h ->
            val dims = _videoDimensions.value
            val decodedSize = if (dims.first > 0 && dims.second > 0) DisplaySize(dims.first, dims.second) else null
            val accepted = maskMachine.noteHostWindowSettled(id, w, h, decodedSize)
            Log.i(FLICKER_TAG, "onWindowSettled id=$id size=${w}x${h} accepted=$accepted maskActive=${maskMachine.isActive}")
            pollMaskState()
        }
        session.onHostDisplayChanged = { display ->
            // NEVER overwrite preferredViewportDisplaySize with host-reported display size (e.g. 1152x748 FULL_DESKTOP).
            // NEVER force _maskVisible = true from host display events.
            Log.i(FLICKER_TAG, "onHostDisplayChanged display=${display.width}x${display.height} maskActive=${maskMachine.isActive}")
            maskMachine.noteDisplayEvent(display)
            pollMaskState()
        }
        session.onDesktopModeSettled = { mode, display, _ ->
            videoDecoder.requestRefreshWithoutFlush("desktop_mode_settled mode=$mode")
            session.requestKeyframe()
            maskMachine.noteDisplayEvent(display)
            pollMaskState()
            singleAppRestoreJob?.cancel()
            singleAppRestoreJob = null
            if (mode == DesktopMode.SINGLE_APP) {
                singleAppRestoreJob = scope.launch {
                    delay(180L)
                    val st = session.state.value
                    if (st.activeDesktopMode == DesktopMode.SINGLE_APP &&
                        !st.desktopModeTransitioning &&
                        (!st.showsWindow || st.activeWindow == null)
                    ) {
                        val windows = st.launcher?.windows.orEmpty()
                        val candidate = st.lastSingleAppWindow?.let { prev -> windows.firstOrNull { it.id == prev.id } }
                            ?: st.menuBar?.pid?.let { pid -> windows.firstOrNull { it.pid == pid } }
                            ?: windows.firstOrNull()
                        if (candidate != null) {
                            selectWindow(candidate)
                        } else {
                            _openLibraryPromptSeq.value = _openLibraryPromptSeq.value + 1L
                        }
                    }
                }
            }
        }
        session.onPrepareReconnect = {
            captureReconnectBridgeIfNeeded()
            videoDecoder.resetForReconnect()
        }
        session.onRecoverVideoPipeline = {
            videoDecoder.recoverPipelineAfterReconnect()
        }
        session.onSessionDisconnected = {
            audioPlayer.stop()
            videoDecoder.resetForNewSession()
            _reconnectBridgeFrame.value = null
            shortcutExecutor.releaseAllModifiers()
            maskMachine.reset()
            _maskVisible.value = false
            maskPollJob?.cancel()
            maskPollJob = null
            singleAppRestoreJob?.cancel()
            singleAppRestoreJob = null
            pendingExplicitWindowSwitchAtMs = 0L
            lastSwitchRefreshAtMs = 0L
            preferredViewportDisplaySize = null
            lastSentResizeSize = null
            clipboardMonitor.setSessionActive(false)
        }
    }

    fun onForeground() {
        inForeground = true
        discovery.startDiscovery()
        tailnetService.refreshSystemInterfaces()
        clipboardMonitor.onAppForeground()
        session.setAppInForeground(true)
        if (!_inSession.value) startHostReachabilityLoop()
    }

    fun onBackground() {
        inForeground = false
        stopHostReachabilityLoop()
        discovery.stopDiscovery()
        shortcutExecutor.releaseAllModifiers()
        session.setAppInForeground(false)
    }

    fun requestIconDecode(hostKey: String, path: String) {
        assetCache.requestIconDecode(hostKey, path, scope)
    }

    fun requestThumbnailDecode(hostKey: String, windowId: UInt) {
        assetCache.requestThumbnailDecode(hostKey, windowId, scope)
    }

    private fun startHostReachabilityLoop() {
        if (hostProbeJob?.isActive == true) return
        hostProbeJob = scope.launch {
            while (isActive && inForeground && !_inSession.value) {
                val snapshot = hostStore.hosts.value
                val reachable = withContext(Dispatchers.IO) {
                    val found = LinkedHashSet<String>()
                    snapshot.forEach { host ->
                        val ok = host.addresses.any { addr -> tcpProbe(addr, Relay.DEFAULT_PORT, 750) }
                        if (ok) found.add(host.hostKey.trim().lowercase())
                    }
                    found
                }
                _reachableHostKeys.value = reachable
                delay(if (snapshot.isEmpty()) 1_500L else 10_000L)
            }
        }
    }

    private fun stopHostReachabilityLoop() {
        hostProbeJob?.cancel()
        hostProbeJob = null
    }

    private fun tcpProbe(rawAddress: String, defaultPort: Int, timeoutMs: Int): Boolean {
        val (host, port) = parseHostPort(rawAddress, defaultPort) ?: return false
        return runCatching {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(host, port), timeoutMs)
            }
            true
        }.getOrDefault(false)
    }

    private fun parseHostPort(raw: String, defaultPort: Int): Pair<String, Int>? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.startsWith("[")) {
            val end = trimmed.indexOf(']')
            if (end <= 1) return null
            val host = trimmed.substring(1, end)
            val portPart = trimmed.substring(end + 1)
            val port = if (portPart.startsWith(":")) {
                portPart.substring(1).toIntOrNull()?.takeIf { it in 1..65535 } ?: defaultPort
            } else defaultPort
            return host to port
        }
        val colon = trimmed.lastIndexOf(':')
        return if (colon > 0 && trimmed.indexOf(':') == colon) {
            val host = trimmed.substring(0, colon).trim()
            val port = trimmed.substring(colon + 1).trim().toIntOrNull()?.takeIf { it in 1..65535 } ?: defaultPort
            if (host.isEmpty()) null else host to port
        } else {
            trimmed to defaultPort
        }
    }

    fun handleDeepLinkIntent(intent: Intent?) {
        val data = intent?.data ?: return
        val uriString = data.toString()
        if (!com.veil.android.network.CloudflareOAuth.isExpectedCallbackUri(uriString)) return
        Log.i("VeilCloudflare", "received OAuth callback deep link")
        _openCloudflareSettingsSeq.value = _openCloudflareSettingsSeq.value + 1L
        scope.launch {
            cloudflareService.handleOAuthCallback(uriString)
        }
    }

    fun connectToHost(host: TrustedHost, usableDisplaySize: DisplaySize? = null) {
        val currentSettings = settingsStore.settings.value
        val display = currentSettings.defaultDisplayPreset.fixedSize ?: usableDisplaySize ?: fallbackUsableDisplaySize()
        val resolvedQuality = host.qualitySettings.resolve(currentSettings.adaptiveDataSaver)
        val mergedAddresses = LinkedHashSet<String>().apply {
            addAll(host.addresses)
            addAll(cloudflareService.addressesForKey(host.hostKey))
        }.toList()
        val forced = debugForcedRoute
        preferredViewportDisplaySize = display
        lastSentResizeSize = display
        videoDecoder.resetForNewSession()
        _activeConnectingHost.value = host
        _lastSessionHostKey.value = host.hostKey.trim().lowercase()
        _disconnectFrozenFrame.value = null
        _reconnectBridgeFrame.value = null
        assetCache.resetThumbStats()
        scope.launch(Dispatchers.IO) {
            assetCache.preloadHostAssets(host.hostKey)
        }
        initialFullScreenLibrary = host.desktopModePreference == DesktopMode.SINGLE_APP
        scope.launch {
            hostStore.touchConnected(host.hostKey)
            val identity = identityStore.loadOrCreate()
            session.connectToHost(
                identity = identity,
                hostKey = host.hostKey,
                addresses = mergedAddresses,
                port = Relay.DEFAULT_PORT,
                displaySize = display,
                deviceName = android.os.Build.MODEL ?: "Android",
                deliveryMode = currentSettings.audioDeliveryMode,
                audioProfile = currentSettings.preferredAudioProfile.profile,
                quality = resolvedQuality,
                muteHostAudio = currentSettings.muteHostAudio,
                preferredDesktopMode = host.desktopModePreference,
                autoReconnectAfterReboot = host.autoReconnectAfterReboot,
                tailnetDialer = tailnetService::dial,
                cloudflareDialer = cloudflareService::dial,
                forcedRoute = forced,
            )
        }
    }

    fun startPairing(host: String, port: Int, usableDisplaySize: DisplaySize? = null) {
        val endpoint = "$host:$port"
        _pairingTargetAddress.value = endpoint
        savePasswordConsent = passwordStore.canUseBiometricAuth()
        val currentSettings = settingsStore.settings.value
        val display = currentSettings.defaultDisplayPreset.fixedSize ?: usableDisplaySize ?: fallbackUsableDisplaySize()
        preferredViewportDisplaySize = display
        lastSentResizeSize = display
        videoDecoder.resetForNewSession()
        scope.launch {
            val identity = identityStore.loadOrCreate()
            session.startPairing(
                identity = identity,
                host = host,
                port = port,
                displaySize = display,
                deviceName = android.os.Build.MODEL ?: "Android",
                deliveryMode = currentSettings.audioDeliveryMode,
                audioProfile = currentSettings.preferredAudioProfile.profile,
                muteHostAudio = currentSettings.muteHostAudio,
            )
        }
    }

    private fun fallbackUsableDisplaySize(): DisplaySize {
        val dm = appContext.resources.displayMetrics
        val density = dm.density.coerceAtLeast(1f)
        val isTablet = minOf(dm.widthPixels, dm.heightPixels) / density >= 600f
        val viewport = com.veil.android.ui.session.SessionViewportGeometry.computeUsableViewport(
            rootWidthPx = dm.widthPixels.toFloat(),
            rootHeightPx = dm.heightPixels.toFloat(),
            isLandscape = dm.widthPixels > dm.heightPixels,
            isTablet = isTablet,
            density = density,
        )
        return com.veil.android.ui.session.SessionViewportGeometry.evenProportionalDisplaySize(
            viewportWidthPx = viewport.widthPx,
            viewportHeightPx = viewport.heightPx,
            density = density,
            isTablet = isTablet,
        )
    }

    fun sendDelayedPointerRelease(x: Double, y: Double, delayMs: Long) {
        session.sendDelayedPointerRelease(x, y, delayMs)
    }

    suspend fun probeHost(host: String, port: Int): Boolean {
        val identity = identityStore.loadOrCreate()
        return session.probeReachability(identity, host, port)
    }

    fun cancelPairing() {
        _pairingTargetAddress.value = null
        session.disconnect()
    }

    fun enterSessionScreen() {
        stopHostReachabilityLoop()
        val hk = (_activeConnectingHost.value?.hostKey ?: session.state.value.hostKey)?.trim()?.lowercase()
        if (!hk.isNullOrEmpty()) {
            _lastSessionHostKey.value = hk
        }
        _disconnectFrozenFrame.value = null
        _activeConnectingHost.value = null
        _inSession.value = true
        clipboardMonitor.setSessionActive(true)
    }

    fun clearDisconnectFrozenFrame() {
        _disconnectFrozenFrame.value = null
    }

    fun disconnectSession(frozenFrame: Bitmap? = null) {
        val frame = frozenFrame ?: runCatching { captureDisconnectFrame?.invoke() }.getOrNull()
        _disconnectFrozenFrame.value = frame
        _reconnectBridgeFrame.value = null
        val previewHostKey = (session.state.value.hostKey ?: _lastSessionHostKey.value)?.trim()?.lowercase()
        if (frame != null && !previewHostKey.isNullOrEmpty()) {
            scope.launch(Dispatchers.IO) {
                assetCache.storeHostPreview(previewHostKey, frame)
            }
        }
        _activeConnectingHost.value = null
        _pairingTargetAddress.value = null
        _inSession.value = false
        clipboardMonitor.setSessionActive(false)
        session.disconnect()
        if (inForeground) startHostReachabilityLoop()
    }

    fun selectWindow(window: LauncherWindow) {
        singleAppRestoreJob?.cancel()
        singleAppRestoreJob = null
        val nowMs = System.nanoTime() / 1_000_000L
        pendingExplicitWindowSwitchAtMs = nowMs
        val hasFirstFrame = videoDecoder.hasRenderedFirstFrame.value
        Log.i(FLICKER_TAG, "selectWindow id=${window.id} app=${window.appName} hasFirstFrame=$hasFirstFrame")
        if (!hasFirstFrame) {
            maskMachine.beginWindowLaunch(window.id, hostConfirmed = false)
            _maskVisible.value = true
            scheduleMaskPoll()
        }
        session.showWindow(window.id, window.pid)
    }

    fun openApp(path: String) {
        singleAppRestoreJob?.cancel()
        singleAppRestoreJob = null
        val nowMs = System.nanoTime() / 1_000_000L
        pendingExplicitWindowSwitchAtMs = nowMs
        val hasFirstFrame = videoDecoder.hasRenderedFirstFrame.value
        Log.i(FLICKER_TAG, "openApp path=$path hasFirstFrame=$hasFirstFrame")
        if (!hasFirstFrame) {
            maskMachine.beginWindowLaunch(null, hostConfirmed = false)
            _maskVisible.value = true
            scheduleMaskPoll()
        }
        session.openApp(path)
    }

    fun logDrawerThumbStats(renderedWindowIds: Set<UInt>) {
        val st = session.state.value
        val hk = st.hostKey ?: return
        val winIds = st.launcher?.windows?.map { it.id }.orEmpty()
        Log.i(THUMBS_TAG, "${assetCache.formatThumbStats(hk, winIds)} renderedRealBitmapCount=${renderedWindowIds.size}")
    }

    fun unlockWithPassword(hostKey: String, password: String, saveConsent: Boolean, activity: FragmentActivity?) {
        if (saveConsent && password.isNotEmpty()) {
            persistPassword(hostKey, password, activity)
        }
        session.unlockScreen(password)
    }

    fun currentTrustedHost(hostKey: String? = session.state.value.hostKey ?: _activeConnectingHost.value?.hostKey): TrustedHost? {
        val key = hostKey?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        return hostStore.hosts.value.firstOrNull { it.hostKey == key }
    }

    fun effectiveInputMode(hostKey: String? = session.state.value.hostKey ?: _activeConnectingHost.value?.hostKey): InputMode {
        val hostOverride = currentTrustedHost(hostKey)?.interactionMode
        return hostOverride ?: settingsStore.settings.value.inputMode
    }

    fun toggleInputMode() {
        val activeHost = currentTrustedHost()
        val current = effectiveInputMode(activeHost?.hostKey)
        val next = if (current == InputMode.TRACKPAD) InputMode.TOUCHSCREEN else InputMode.TRACKPAD
        if (activeHost?.interactionMode != null) {
            scope.launch { hostStore.updateInteractionMode(activeHost.hostKey, next) }
        } else {
            scope.launch { settingsStore.setInputMode(next) }
        }
    }

    fun setInputMode(mode: InputMode) {
        scope.launch { settingsStore.setInputMode(mode) }
    }

    fun setHostInteractionMode(hostKey: String, mode: InputMode?) {
        scope.launch { hostStore.updateInteractionMode(hostKey, mode) }
    }

    fun setTrackpadSensitivity(value: Float) {
        scope.launch { settingsStore.setTrackpadSensitivity(value) }
    }

    fun setNaturalScrollingEnabled(enabled: Boolean) {
        scope.launch { settingsStore.setNaturalScrollingEnabled(enabled) }
    }

    fun setVideoScaleMode(mode: VideoScaleMode) {
        scope.launch { settingsStore.setVideoScaleMode(mode) }
    }

    fun setAudioDeliveryMode(mode: AudioDeliveryMode) {
        scope.launch { settingsStore.setAudioDeliveryMode(mode) }
        session.setAudioDeliveryMode(mode)
    }

    fun setPreferredAudioProfile(pref: AudioQualityPreference) {
        scope.launch { settingsStore.setPreferredAudioProfile(pref) }
        session.setAudioProfile(pref.profile)
    }

    fun setAllowAudioMixWithOthers(allow: Boolean) {
        scope.launch { settingsStore.setAllowAudioMixWithOthers(allow) }
        audioPlayer.setAllowMixWithOthers(allow)
    }

    fun setDefaultDisplayPreset(preset: DisplayPreset) {
        scope.launch { settingsStore.setDefaultDisplayPreset(preset) }
        val fixed = preset.fixedSize
        if (fixed != null && _inSession.value) {
            onAuthorizedResize(fixed.width, fixed.height)
        }
    }

    fun setAdaptiveDataSaver(enabled: Boolean) {
        scope.launch { settingsStore.setAdaptiveDataSaver(enabled) }
        if (_inSession.value) {
            val activeHost = currentTrustedHost()
            val resolved = (activeHost?.qualitySettings ?: HostQualitySettings()).resolve(enabled)
            session.applyStreamQuality(resolved)
        }
    }

    fun setAutoShowKeyboardOnTextInput(enabled: Boolean) {
        scope.launch { settingsStore.setAutoShowKeyboardOnTextInput(enabled) }
    }

    fun setClipboardSyncEnabled(enabled: Boolean) {
        scope.launch { settingsStore.setClipboardSyncEnabled(enabled) }
        clipboardMonitor.setEnabled(enabled)
    }

    fun setStreamQualityHudEnabled(enabled: Boolean) {
        scope.launch { settingsStore.setStreamQualityHudEnabled(enabled) }
    }

    fun setShowAudioDiagnosticsStrip(enabled: Boolean) {
        scope.launch { settingsStore.setShowAudioDiagnosticsStrip(enabled) }
    }

    fun setUseSurfaceViewFallback(enabled: Boolean) {
        scope.launch { settingsStore.setUseSurfaceViewFallback(enabled) }
    }

    fun toggleAudioEnabled() {
        val nextEnabled = !session.state.value.audioEnabled
        if (nextEnabled) {
            session.state.value.audioConfig?.let { audioPlayer.applyConfig(it) }
        } else {
            audioPlayer.stop()
        }
        session.setAudioEnabled(nextEnabled)
    }

    fun setMuteHostAudio(mute: Boolean) {
        scope.launch { settingsStore.setMuteHostAudio(mute) }
        session.setMuteHostAudio(mute)
        session.state.value.hostKey?.let { hk ->
            scope.launch { hostStore.updateMuteHostAudio(hk, mute) }
        }
    }

    fun triggerImmediateReconnect() {
        session.triggerImmediateReconnect()
    }

    suspend fun sendWakeOnLAN(host: TrustedHost): WakeResult {
        val mac = host.macAddress?.trim().orEmpty()
        val res = WakeOnLANService.sendWakePacket(
            macAddress = mac,
            hostAddresses = host.addresses,
            explicitBroadcast = host.broadcastSubnet,
        )
        if (res.isSuccess) {
            hostStore.recordWakeSent(host.hostKey)
        }
        return res
    }

    fun sendWakeOnLANForActiveHost() {
        val host = currentTrustedHost() ?: return
        scope.launch {
            sendWakeOnLAN(host)
        }
    }

    fun toggleDesktopMode() {
        if (HostFeature.FULL_DESKTOP !in session.state.value.hostFeatures) return
        val effectiveCurrent = session.state.value.lastRequestedDesktopMode ?: session.state.value.activeDesktopMode
        val next = if (effectiveCurrent == DesktopMode.FULL_DESKTOP) {
            DesktopMode.SINGLE_APP
        } else {
            DesktopMode.FULL_DESKTOP
        }
        val targetDisplay = preferredViewportDisplaySize ?: fallbackUsableDisplaySize()
        singleAppRestoreJob?.cancel()
        singleAppRestoreJob = null
        maskMachine.beginReconfiguration(
            targetDisplay,
            if (next == DesktopMode.SINGLE_APP) session.state.value.lastSingleAppWindow?.id else null,
        )
        _maskVisible.value = true
        scheduleMaskPoll()
        videoDecoder.requestRefreshWithoutFlush("toggle_desktop_mode target=$next")
        if (next == DesktopMode.SINGLE_APP) {
            lastSentResizeSize = targetDisplay
        }
        session.setDesktopMode(next, targetDisplay)
        session.state.value.hostKey?.let { hk ->
            scope.launch { hostStore.updateDesktopMode(hk, next) }
        }
    }

    fun updateHostShortcutConfig(hostKey: String, config: HostShortcutConfig) {
        scope.launch { hostStore.updateShortcutConfig(hostKey, config) }
    }

    fun saveHostEdits(
        hostKey: String,
        customName: String?,
        isPinned: Boolean,
        addresses: List<String>,
        qualitySettings: HostQualitySettings,
        shortcutConfig: HostShortcutConfig,
        interactionMode: InputMode?,
        biometricUnlockEnabled: Boolean,
        macAddress: String?,
        broadcastSubnet: String?,
        autoReconnectAfterReboot: Boolean,
        newPassword: String?,
        clearPassword: Boolean,
        activity: FragmentActivity?,
    ) {
        scope.launch {
            hostStore.updateHostConfig(
                hostKey = hostKey,
                customName = customName,
                isPinned = isPinned,
                addresses = addresses,
                qualitySettings = qualitySettings,
                shortcutConfig = shortcutConfig,
                interactionMode = interactionMode,
                macAddress = macAddress,
                broadcastSubnet = broadcastSubnet,
                autoReconnectAfterReboot = autoReconnectAfterReboot,
            )
            passwordStore.setBiometricUnlockEnabled(hostKey, biometricUnlockEnabled)
            if (clearPassword) {
                passwordStore.clearPassword(hostKey)
            } else if (!newPassword.isNullOrEmpty()) {
                persistPassword(hostKey, newPassword, activity)
            }
            if (_inSession.value && session.state.value.hostKey == hostKey.trim().lowercase()) {
                val resolved = qualitySettings.resolve(settingsStore.settings.value.adaptiveDataSaver)
                session.applyStreamQuality(resolved)
            }
        }
    }

    fun saveHostPassword(hostKey: String, password: String, activity: FragmentActivity?) {
        if (password.isNotEmpty()) {
            persistPassword(hostKey, password, activity)
        }
    }

    fun clearHostPassword(hostKey: String) {
        passwordStore.clearPassword(hostKey)
    }

    fun setHostBiometricUnlockEnabled(hostKey: String, enabled: Boolean) {
        passwordStore.setBiometricUnlockEnabled(hostKey, enabled)
    }

    fun togglePin(host: TrustedHost) {
        scope.launch { hostStore.updatePinned(host.hostKey, !host.isPinned) }
    }

    fun deleteHost(hostKey: String) {
        passwordStore.clearHostData(hostKey)
        scope.launch { hostStore.remove(hostKey) }
    }

    fun cachedPreviewForHost(hostKey: String): Bitmap? {
        val norm = hostKey.trim().lowercase()
        assetCache.getMemoryHostPreviewBitmap(norm)?.let { return it }
        assetCache.requestHostPreviewDecode(norm, scope)
        val windows = session.state.value.launcher?.takeIf { session.state.value.hostKey == norm }?.windows
        val firstWinId = windows?.firstOrNull()?.id ?: return null
        return assetCache.getMemoryThumbnailBitmap(norm, firstWinId) ?: run {
            assetCache.requestThumbnailDecode(norm, firstWinId, scope)
            null
        }
    }

    fun onVideoSurfaceCreated(surface: Surface, width: Int, height: Int) {
        val target = session.state.value.displaySize ?: DisplaySize(maxOf(720, width), maxOf(720, height))
        videoDecoder.start(surface, target.width, target.height)
    }

    fun onVideoSurfaceChanged(surface: Surface, width: Int, height: Int) {
        videoDecoder.setOutputSurface(surface)
    }

    fun onVideoSurfaceDestroyed() {
        videoDecoder.setOutputSurface(null)
    }

    fun onAuthorizedResize(widthPx: Int, heightPx: Int) {
        if (!_inSession.value || widthPx <= 0 || heightPx <= 0) return
        val target = DisplaySize(widthPx, heightPx)
        val prevViewport = preferredViewportDisplaySize
        preferredViewportDisplaySize = target

        val st = session.state.value
        val inFullDesktop = st.activeDesktopMode == DesktopMode.FULL_DESKTOP ||
            st.lastRequestedDesktopMode == DesktopMode.FULL_DESKTOP
        if (inFullDesktop) {
            // Do not fight Host's aspect-preserving FULL_DESKTOP physical display size unless phone viewport changed.
            if (prevViewport == null || !com.veil.android.ui.session.SessionViewportGeometry.isSignificantDisplayChange(prevViewport, target)) {
                return
            }
        } else {
            val previous = lastSentResizeSize ?: st.displaySize
            if (!com.veil.android.ui.session.SessionViewportGeometry.isSignificantDisplayChange(previous, target)) {
                return
            }
        }
        val previous = if (inFullDesktop) prevViewport else (lastSentResizeSize ?: st.displaySize)
        lastSentResizeSize = target
        Log.i(FLICKER_TAG, "onAuthorizedResize target=${target.width}x${target.height} prev=${previous?.width}x${previous?.height}")
        maskMachine.beginReconfiguration(target, st.activeWindow?.id)
        _maskVisible.value = true
        scheduleMaskPoll()
        session.resizeDisplay(target)
    }

    private fun persistPassword(hostKey: String, password: String, activity: FragmentActivity?) {
        val encCipher = passwordStore.createEncryptCipherForBiometric()
        if (encCipher != null && activity != null) {
            val executor = ContextCompat.getMainExecutor(activity)
            val prompt = BiometricPrompt(
                activity,
                executor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                        val outCipher = result.cryptoObject?.cipher ?: return
                        runCatching { passwordStore.saveWithBiometricCipher(hostKey, password, outCipher) }
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                        passwordStore.savePasswordAppFallback(hostKey, password)
                    }
                },
            )
            val info = BiometricPrompt.PromptInfo.Builder()
                .setTitle("保存 Mac 登录密码")
                .setSubtitle("验证身份以启用生物识别自动解锁")
                .setNegativeButtonText("使用应用级保护")
                .build()
            runCatching { prompt.authenticate(info, BiometricPrompt.CryptoObject(encCipher)) }
                .onFailure { passwordStore.savePasswordAppFallback(hostKey, password) }
        } else {
            passwordStore.savePasswordAppFallback(hostKey, password)
        }
    }

    private fun scheduleMaskPoll() {
        maskPollJob?.cancel()
        maskPollJob = scope.launch {
            while (maskMachine.isActive) {
                val wakeAt = maskMachine.nextWakeMs() ?: break
                val now = System.nanoTime() / 1_000_000L
                val waitMs = (wakeAt - now).coerceIn(16L, 100L)
                delay(waitMs)
                pollMaskState()
            }
        }
    }

    private fun pollMaskState() {
        val result = maskMachine.pollDueActions()
        if (result.requestKeyframe) {
            videoDecoder.requestKeyframeIfAllowed(force = true)
        }
        if (result.dismissRecord != null || !maskMachine.isActive) {
            result.dismissRecord?.let { rec ->
                Log.i(FLICKER_TAG, "maskDismissed reason=${rec.reason} frames=${rec.frames} elapsedMs=${rec.elapsedMs} winId=${rec.windowId}")
            }
            _maskVisible.value = false
        }
    }

    private fun captureReconnectBridgeIfNeeded() {
        if (_reconnectBridgeFrame.value != null) return
        val capture = {
            if (_reconnectBridgeFrame.value == null) {
                runCatching { captureDisconnectFrame?.invoke() }.getOrNull()?.let { snap ->
                    _reconnectBridgeFrame.value = snap
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            capture()
        } else {
            Handler(Looper.getMainLooper()).post { capture() }
        }
    }

    private fun buildNetworkPathSignature(cm: ConnectivityManager, network: Network?, caps: NetworkCapabilities?): NetworkPathSignature {
        val resolvedCaps = caps ?: network?.let { runCatching { cm.getNetworkCapabilities(it) }.getOrNull() }
        val activeCaps = resolvedCaps ?: cm.activeNetwork?.let { runCatching { cm.getNetworkCapabilities(it) }.getOrNull() }
        if (activeCaps == null) {
            return NetworkPathSignature(isSatisfied = false, transportSignature = "none")
        }
        val hasInternet = activeCaps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        val transports = ArrayList<String>(4).apply {
            if (activeCaps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) add("wifi")
            if (activeCaps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) add("cell")
            if (activeCaps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) add("eth")
            if (activeCaps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) add("vpn")
        }
        val validated = activeCaps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        val netHandle = network?.networkHandle ?: cm.activeNetwork?.networkHandle ?: 0L
        val sig = "${transports.joinToString("+").ifEmpty { "other" }}:v=${if (validated) 1 else 0}:h=$netHandle"
        return NetworkPathSignature(isSatisfied = hasInternet, transportSignature = sig)
    }

    private fun registerNetworkPathMonitor() {
        runCatching {
            val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            connectivityManager = cm
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    session.notifyNetworkPathChanged(buildNetworkPathSignature(cm, network, null))
                }

                override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                    session.notifyNetworkPathChanged(buildNetworkPathSignature(cm, network, networkCapabilities))
                }

                override fun onLost(network: Network) {
                    val active = cm.activeNetwork
                    if (active != null && active != network) {
                        session.notifyNetworkPathChanged(buildNetworkPathSignature(cm, active, null))
                    } else {
                        session.notifyNetworkPathChanged(
                            NetworkPathSignature(isSatisfied = false, transportSignature = "none"),
                        )
                    }
                }

                override fun onUnavailable() {
                    session.notifyNetworkPathChanged(
                        NetworkPathSignature(isSatisfied = false, transportSignature = "none"),
                    )
                }
            }
            networkCallback = callback
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                cm.registerDefaultNetworkCallback(callback)
            } else {
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                cm.registerNetworkCallback(req, callback)
            }
        }.onFailure {
            Log.w(TAG, "registerNetworkPathMonitor failed: ${it.message}")
        }
    }

    private fun unregisterNetworkPathMonitor() {
        val cm = connectivityManager ?: return
        val cb = networkCallback ?: return
        networkCallback = null
        runCatching { cm.unregisterNetworkCallback(cb) }
    }

    fun release() {
        unregisterNetworkPathMonitor()
        stopHostReachabilityLoop()
        discovery.stopDiscovery()
        clipboardMonitor.release()
        tailnetService.release()
        cloudflareService.release()
        maskPollJob?.cancel()
        videoDecoder.release()
        audioPlayer.release()
        session.release()
        scope.cancel()
    }

    companion object {
        private const val TAG = "VeilAppController"
        private const val FLICKER_TAG = "VeilFlicker"
        private const val THUMBS_TAG = "VeilThumbs"
        private const val EXPLICIT_SWITCH_WINDOW_MS = 2_500L
        private const val SWITCH_REFRESH_COOLDOWN_MS = 180L
    }
}
