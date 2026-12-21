package com.veil.android

import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionLayout
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.fragment.app.FragmentActivity
import com.veil.android.core.CoreBridge
import com.veil.android.network.TailscaleAddressDetector
import com.veil.android.network.WakeOnLANService
import com.veil.android.session.ConnectionState
import com.veil.android.storage.HostShortcutConfig
import com.veil.android.storage.TrustedHost
import com.veil.android.ui.components.VeilConfirmBottomCard
import com.veil.android.ui.hosts.AddHostSheet
import com.veil.android.ui.hosts.ConnectionBottomCard
import com.veil.android.ui.hosts.HostEditSheet
import com.veil.android.ui.hosts.HostListScreen
import com.veil.android.ui.hosts.PairingSheet
import com.veil.android.ui.session.SessionScreen
import com.veil.android.ui.session.SessionViewportGeometry
import com.veil.android.ui.settings.SettingsSheet
import com.veil.android.ui.theme.VeilMotion
import com.veil.android.ui.theme.VeilTheme
import com.veil.protocol.DisplaySize
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

/**
 * Single-activity entry point extending [FragmentActivity] as required by AndroidX `BiometricPrompt`.
 * `android:configChanges` keeps the activity alive across rotation, keyboard, and UI-mode changes so
 * QUIC sessions and `MediaCodec` decoders never tear down.
 */
class MainActivity : FragmentActivity() {
    private lateinit var controller: VeilAppController

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        CoreBridge.initialize()
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
        )
        WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = false
            isAppearanceLightNavigationBars = false
        }
        controller = VeilAppController(applicationContext)
        controller.handleDeepLinkIntent(intent)
        VeilDebugHook.attach(controller, intent)

        setContent {
            VeilTheme {
                VeilAppRoot(
                    controller = controller,
                    activity = this,
                    modifier = Modifier.fillMaxSize(),
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        controller.handleDeepLinkIntent(intent)
        VeilDebugHook.handleNewIntent(controller, this, intent)
    }

    override fun onStart() {
        super.onStart()
        controller.onForeground()
    }

    override fun onStop() {
        controller.onBackground()
        super.onStop()
    }

    override fun onDestroy() {
        if (isFinishing) {
            VeilDebugHook.detach()
            controller.release()
        }
        super.onDestroy()
    }
}

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
private fun VeilAppRoot(
    controller: VeilAppController,
    activity: FragmentActivity,
    modifier: Modifier = Modifier,
) {
    val scope = rememberCoroutineScope()
    val hosts by controller.hostStore.hosts.collectAsState()
    val discoveredHosts by controller.discovery.discoveredHosts.collectAsState()
    val reachableHostKeys by controller.reachableHostKeys.collectAsState()
    val isScanning by controller.discovery.isScanning.collectAsState()
    val settings by controller.settingsStore.settings.collectAsState()
    val sessionState by controller.session.state.collectAsState()
    val inSession by controller.inSession.collectAsState()
    val maskVisible by controller.maskVisible.collectAsState()
    val hasRenderedFirstFrame by controller.hasRenderedFirstFrame.collectAsState()
    val hasRenderedFrameInConnection by controller.hasRenderedFrameInConnection.collectAsState()
    val videoDims by controller.videoDimensions.collectAsState()
    val activeConnectingHost by controller.activeConnectingHost.collectAsState()
    val pairingAddress by controller.pairingTargetAddress.collectAsState()
    val lastSessionHostKey by controller.lastSessionHostKey.collectAsState()
    val disconnectFrozenFrame by controller.disconnectFrozenFrame.collectAsState()
    val reconnectBridgeFrame by controller.reconnectBridgeFrame.collectAsState()
    val openCloudflareSeq by controller.openCloudflareSettingsSeq.collectAsState()

    var isGridView by rememberSaveable { mutableStateOf(true) }
    val hostGridState = rememberLazyGridState()
    val hostListState = rememberLazyListState()

    var showAddHost by remember { mutableStateOf(false) }
    var editingHost by remember { mutableStateOf<TrustedHost?>(null) }
    var pendingDeleteHost by remember { mutableStateOf<TrustedHost?>(null) }
    var showSettings by remember { mutableStateOf(false) }
    var openCloudflareOnShow by remember { mutableStateOf(false) }
    var deviceFingerprint by remember { mutableStateOf("") }

    LaunchedEffect(openCloudflareSeq) {
        if (openCloudflareSeq > 0L) {
            openCloudflareOnShow = true
            showSettings = true
        }
    }

    LaunchedEffect(Unit) {
        scope.launch(Dispatchers.IO) {
            runCatching { controller.identityStore.loadOrCreate().key() }
                .onSuccess { deviceFingerprint = it }
        }
    }

    val currentHost = hosts.firstOrNull { it.hostKey == (sessionState.hostKey ?: activeConnectingHost?.hostKey) }
        ?: activeConnectingHost
    val effectiveShortcutConfig = currentHost?.shortcutConfig ?: HostShortcutConfig()
    val isLockedMidSession = inSession && sessionState.lockedUser != null
    val showPreSessionConnectionCard = !inSession && activeConnectingHost != null && pairingAddress == null
    val preSessionHost = activeConnectingHost
    val liftedHostKey = if (showPreSessionConnectionCard) preSessionHost?.hostKey?.trim()?.lowercase() else null

    // Preserve host info while ConnectionBottomCard plays its exit transition.
    var lastPreSessionHost by remember { mutableStateOf<TrustedHost?>(null) }
    if (preSessionHost != null && preSessionHost != lastPreSessionHost) {
        SideEffect { lastPreSessionHost = preSessionHost }
    }
    val preSessionCardHost = preSessionHost ?: lastPreSessionHost
    val midSessionLockHost = if (isLockedMidSession) currentHost else null
    val routeCaptionForHost: (TrustedHost) -> String = { h ->
        sessionState.routeSource?.displayName
            ?: h.addresses.firstOrNull()?.let { TailscaleAddressDetector.classifyRouteLabel(it) }
            ?: "正在选择最佳通道"
    }

    SharedTransitionLayout(modifier = modifier.fillMaxSize()) {
        // Layer 1: Permanently mounted HostListScreen (keeps exact card slot coordinates for shared-element morphs)
        val hideHostListLayer = inSession && !this.isTransitionActive
        Box(
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer { alpha = if (hideHostListLayer) 0f else 1f }
                .then(
                    if (inSession) {
                        Modifier.pointerInput(Unit) {
                            awaitPointerEventScope {
                                while (true) {
                                    awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() }
                                }
                            }
                        }
                    } else Modifier,
                ),
        ) {
            HostListScreen(
                hosts = hosts,
                discoveredHosts = discoveredHosts,
                reachableHostKeys = reachableHostKeys,
                activeHostKey = activeConnectingHost?.hostKey ?: sessionState.hostKey,
                lastSessionHostKey = lastSessionHostKey,
                liftedHostKey = liftedHostKey,
                inSession = inSession,
                isConnecting = sessionState.connectionState == ConnectionState.Connecting ||
                    sessionState.connectionState == ConnectionState.StartingSession,
                isStreaming = sessionState.connectionState == ConnectionState.Streaming,
                lockedHostKey = if (sessionState.lockedUser != null) sessionState.hostKey else null,
                errorHostKey = if (sessionState.connectionState is ConnectionState.Failed) {
                    activeConnectingHost?.hostKey ?: sessionState.hostKey
                } else null,
                errorMessage = (sessionState.connectionState as? ConnectionState.Failed)?.message,
                hideBottomBar = activeConnectingHost != null || pairingAddress != null || inSession,
                isGridView = isGridView,
                onToggleViewMode = { isGridView = !isGridView },
                gridState = hostGridState,
                listState = hostListState,
                assetVersionFlow = if (inSession) null else controller.assetCache.assetVersion,
                previewForHost = { host -> controller.cachedPreviewForHost(host.hostKey) },
                onConnectHost = { host -> controller.connectToHost(host, currentUsableDisplaySize(activity)) },
                onPairDiscovered = { discovered ->
                    controller.startPairing(discovered.address, discovered.port, currentUsableDisplaySize(activity))
                },
                onEditHost = { host -> editingHost = host },
                onTogglePin = { host -> controller.togglePin(host) },
                onDeleteHost = { host -> pendingDeleteHost = host },
                onOpenAddHost = { showAddHost = true },
                onOpenSettings = { showSettings = true },
                sharedTransitionScope = this@SharedTransitionLayout,
                modifier = Modifier.fillMaxSize(),
            )
        }

        // Layer 2: Pre-Session ConnectionBottomCard (shares host-card/thumb/title with HostListCard!)
        AnimatedVisibility(
            visible = showPreSessionConnectionCard && preSessionCardHost != null,
            enter = fadeIn(VeilMotion.interactiveSpring),
            exit = fadeOut(VeilMotion.dismissSpring),
            modifier = Modifier.fillMaxSize(),
        ) {
            preSessionCardHost?.let { targetHost ->
                val latestHost = hosts.firstOrNull { it.hostKey == targetHost.hostKey } ?: targetHost
                ConnectionBottomCard(
                    host = latestHost,
                    routeCaption = routeCaptionForHost(latestHost),
                    sessionState = sessionState,
                    passwordStore = controller.passwordStore,
                    activity = activity,
                    assetVersionFlow = controller.assetCache.assetVersion,
                    lookupPreview = { controller.cachedPreviewForHost(latestHost.hostKey) },
                    onUnlockPassword = { pwd, save ->
                        controller.unlockWithPassword(latestHost.hostKey, pwd, save, activity)
                    },
                    onUnlockBiometricSuccess = { pwd ->
                        controller.session.unlockScreen(pwd)
                    },
                    onEnteredSession = controller::enterSessionScreen,
                    onRetry = { controller.connectToHost(latestHost, currentUsableDisplaySize(activity)) },
                    onEditHost = { editingHost = latestHost },
                    onSendWakeOnLAN = if (!latestHost.macAddress.isNullOrBlank()) {
                        { scope.launch { controller.sendWakeOnLAN(latestHost) } }
                    } else null,
                    onCancel = { controller.disconnectSession() },
                    sharedTransitionScope = this@SharedTransitionLayout,
                    sharedAnimatedVisibilityScope = this@AnimatedVisibility,
                )
            }
        }

        // Layer 3: Active Session Screen (shares host-card-$key with ConnectionBottomCard / HostListCard)
        AnimatedVisibility(
            visible = inSession,
            enter = fadeIn(VeilMotion.sessionRouteEnterSpring),
            exit = fadeOut(VeilMotion.sessionRouteExitSpring),
            modifier = Modifier.fillMaxSize(),
        ) {
            val effectiveSessionHostKey = (sessionState.hostKey ?: lastSessionHostKey)?.trim()?.lowercase()
            val initialHostPreview = remember(effectiveSessionHostKey) {
                effectiveSessionHostKey?.let { controller.cachedPreviewForHost(it) }
            }
            val thumbnailForWindow = remember(sessionState.hostKey) {
                val hk = sessionState.hostKey
                { winId: UInt ->
                    hk?.let {
                        controller.assetCache.getMemoryThumbnailBitmap(it, winId)
                            ?: run {
                                controller.requestThumbnailDecode(it, winId)
                                null
                            }
                    }
                }
            }
            val isThumbnailRejected = remember(sessionState.hostKey) {
                val hk = sessionState.hostKey
                { winId: UInt -> hk != null && controller.assetCache.isThumbnailRejected(hk, winId) }
            }
            val iconForPath = remember(sessionState.hostKey) {
                val hk = sessionState.hostKey
                { path: String ->
                    hk?.let {
                        controller.assetCache.getMemoryIconBitmap(it, path)
                            ?: run {
                                controller.requestIconDecode(it, path)
                                null
                            }
                    }
                }
            }
            val sessionRouteCaption = currentHost?.let(routeCaptionForHost) ?: sessionState.routeSource?.displayName.orEmpty()
            SessionScreen(
                hostName = currentHost?.displayName ?: sessionState.hostInfo?.computerName ?: "Mac",
                sessionHostKey = effectiveSessionHostKey,
                routeCaption = sessionRouteCaption,
                hasHostMacAddress = !currentHost?.macAddress.isNullOrBlank(),
                effectiveInputMode = controller.effectiveInputMode(effectiveSessionHostKey),
                disconnectFrozenFrame = disconnectFrozenFrame,
                reconnectBridgeFrame = reconnectBridgeFrame,
                initialHostPreview = initialHostPreview,
                sessionState = sessionState,
                settings = settings,
                shortcutConfig = effectiveShortcutConfig,
                audioTelemetryFlow = controller.audioPlayer.telemetry,
                videoFpsFlow = controller.videoDecoder.videoFps,
                videoTelemetry = controller.session.videoTelemetry,
                rttMsFlow = controller.session.rttMs,
                cursorShapeFlow = controller.session.cursorShape,
                openLibraryPromptSeq = controller.openLibraryPromptSeq,
                assetVersionFlow = controller.assetCache.assetVersion,
                isFetchingThumbnailsFlow = controller.session.isFetchingLauncherThumbnails,
                videoWidth = videoDims.first,
                videoHeight = videoDims.second,
                maskVisible = maskVisible,
                hasRenderedFirstFrame = hasRenderedFirstFrame,
                hasRenderedFrameInConnection = hasRenderedFrameInConnection,
                isActiveSession = inSession,
                initialFullScreenLibrary = controller.initialFullScreenLibrary,
                trackpadEngine = controller.trackpadEngine,
                touchscreenEngine = controller.touchscreenEngine,
                onSurfaceCreated = controller::onVideoSurfaceCreated,
                onSurfaceChanged = controller::onVideoSurfaceChanged,
                onSurfaceDestroyed = controller::onVideoSurfaceDestroyed,
                thumbnailForWindow = thumbnailForWindow,
                isThumbnailRejected = isThumbnailRejected,
                iconForPath = iconForPath,
                onDrawerThumbStats = controller::logDrawerThumbStats,
                onSendInput = controller.session::sendInput,
                onSendDelayedPointerRelease = controller::sendDelayedPointerRelease,
                onSendKeyCombo = controller.shortcutExecutor::executeKeyCombo,
                onSendText = controller.session::sendText,
                onLeaveTextInput = controller.session::leaveTextInput,
                onToggleInputMode = controller::toggleInputMode,
                onToggleAudio = controller::toggleAudioEnabled,
                onToggleMuteHostAudio = controller::setMuteHostAudio,
                onToggleAutoShowKeyboard = {
                    controller.setAutoShowKeyboardOnTextInput(!settings.autoShowKeyboardOnTextInput)
                },
                onToggleDesktopMode = controller::toggleDesktopMode,
                onLockMac = controller.session::lockRemoteMac,
                onRefreshFrame = controller.session::requestKeyframe,
                onOpenSettings = { showSettings = true },
                onImmediateReconnect = controller::triggerImmediateReconnect,
                onSendWakeOnLAN = controller::sendWakeOnLANForActiveHost,
                onDisconnect = { frozen -> controller.disconnectSession(frozen) },
                onRegisterDisconnectSnapshotProvider = { provider ->
                    controller.captureDisconnectFrame = provider
                },
                onSessionTransitionDisposed = { controller.clearDisconnectFrozenFrame() },
                onSelectWindow = controller::selectWindow,
                onCloseWindow = { win -> controller.session.closeWindow(win.id, win.pid) },
                onOpenApp = controller::openApp,
                onLongPressDock = { dock -> controller.session.fetchDockMenu(dock.path) },
                onPressDockMenuItem = controller.session::pressDockMenuItem,
                onDismissDockMenu = controller.session::dismissDockMenu,
                onFetchMenuBar = controller.session::fetchMenuBar,
                onFetchMenu = controller.session::fetchMenu,
                onPressMenuItem = controller.session::pressMenuItem,
                onFetchTouchBar = controller.session::fetchTouchBar,
                onPressTouchBarItem = controller.session::pressTouchBarItem,
                onSetTouchBarValue = controller.session::setTouchBarValue,
                onSetClipboard = controller.session::setClipboard,
                onLibraryOpenChanged = controller.session::setAppLibraryOpen,
                onUpdateShortcutConfig = { cfg ->
                    sessionState.hostKey?.let { controller.updateHostShortcutConfig(it, cfg) }
                },
                onExecuteShortcut = controller.shortcutExecutor::execute,
                onClearToast = controller.session::clearToast,
                onAuthorizedResize = controller::onAuthorizedResize,
                rootSharedTransitionScope = this@SharedTransitionLayout,
                rootAnimatedVisibilityScope = this@AnimatedVisibility,
                modifier = Modifier.fillMaxSize(),
            )
        }

        // Layer 4: Mid-session Mac Lock Unlock Card (pure bottom spring slide, NO shared-key clash)
        AnimatedVisibility(
            visible = midSessionLockHost != null,
            enter = fadeIn(VeilMotion.interactiveSpring),
            exit = fadeOut(VeilMotion.dismissSpring),
            modifier = Modifier.fillMaxSize(),
        ) {
            midSessionLockHost?.let { targetHost ->
                ConnectionBottomCard(
                    host = targetHost,
                    routeCaption = routeCaptionForHost(targetHost),
                    sessionState = sessionState,
                    passwordStore = controller.passwordStore,
                    activity = activity,
                    onUnlockPassword = { pwd, save ->
                        controller.unlockWithPassword(targetHost.hostKey, pwd, save, activity)
                    },
                    onUnlockBiometricSuccess = { pwd ->
                        controller.session.unlockScreen(pwd)
                    },
                    onEnteredSession = {},
                    onCancel = { controller.disconnectSession() },
                    sharedTransitionScope = null,
                    sharedAnimatedVisibilityScope = this@AnimatedVisibility,
                )
            }
        }
    }

    // Add Host Bottom Card
    AddHostSheet(
        visible = showAddHost,
        discoveredHosts = discoveredHosts,
        isScanning = isScanning,
        onProbeHost = { host, port -> controller.probeHost(host, port) },
        onPairAddress = { host, port ->
            showAddHost = false
            controller.startPairing(host, port, currentUsableDisplaySize(activity))
        },
        onPairDiscovered = { discovered ->
            showAddHost = false
            controller.startPairing(discovered.address, discovered.port, currentUsableDisplaySize(activity))
        },
        onDismiss = { showAddHost = false },
    )

    // Pairing Bottom Card (non-swipe-dismissible)
    PairingSheet(
        visible = pairingAddress != null,
        targetAddress = pairingAddress.orEmpty(),
        connectionState = sessionState.connectionState,
        pairingError = sessionState.pairingError,
        canUseBiometric = controller.passwordStore.canUseBiometricAuth(),
        savePasswordConsent = controller.savePasswordConsent,
        onSavePasswordConsentChange = { controller.savePasswordConsent = it },
        onSubmitCode = controller.session::submitPairingCode,
        onSubmitPassword = controller.session::submitPassword,
        onCancel = controller::cancelPairing,
    )

    // Host Edit Bottom Card
    val hostToEdit = editingHost
    if (hostToEdit != null) {
        HostEditSheet(
            visible = true,
            host = hostToEdit,
            globalInputMode = settings.inputMode,
            adaptiveDataSaver = settings.adaptiveDataSaver,
            hasSavedPassword = controller.passwordStore.hasSavedPassword(hostToEdit.hostKey),
            initialBiometricUnlockEnabled = controller.passwordStore.isBiometricUnlockEnabled(hostToEdit.hostKey),
            biometryLabel = controller.passwordStore.biometryDisplayName(),
            onSendWakeOnLAN = { mac, addrs, broadcast ->
                WakeOnLANService.sendWakePacket(
                    macAddress = mac,
                    hostAddresses = addrs,
                    explicitBroadcast = broadcast,
                )
            },
            onSave = { customName, pinned, addresses, quality, shortcutCfg, mode, bioEnabled, mac, broadcast, autoReconnect, newPwd, clearPwd ->
                controller.saveHostEdits(
                    hostKey = hostToEdit.hostKey,
                    customName = customName,
                    isPinned = pinned,
                    addresses = addresses,
                    qualitySettings = quality,
                    shortcutConfig = shortcutCfg,
                    interactionMode = mode,
                    biometricUnlockEnabled = bioEnabled,
                    macAddress = mac,
                    broadcastSubnet = broadcast,
                    autoReconnectAfterReboot = autoReconnect,
                    newPassword = newPwd,
                    clearPassword = clearPwd,
                    activity = activity,
                )
                editingHost = null
            },
            onDelete = {
                controller.deleteHost(hostToEdit.hostKey)
                editingHost = null
            },
            onDismiss = { editingHost = null },
        )
    }

    // Delete Host Confirmation Bottom Card (from HostList context menu)
    pendingDeleteHost?.let { target ->
        VeilConfirmBottomCard(
            visible = true,
            title = "移除「${target.displayName}」？",
            message = "将从本机删除该 Mac 的配对记录、画质与快捷键设置，以及已保存的登录密码。",
            confirmLabel = "移除设备",
            destructive = true,
            onConfirm = {
                controller.deleteHost(target.hostKey)
                pendingDeleteHost = null
            },
            onDismiss = { pendingDeleteHost = null },
        )
    }

    // Full iOS-Parity Settings Bottom Card
    SettingsSheet(
        visible = showSettings,
        settings = settings,
        hosts = hosts,
        deviceFingerprint = deviceFingerprint,
        tailnetService = controller.tailnetService,
        cloudflareService = controller.cloudflareService,
        openCloudflareSeq = openCloudflareSeq,
        initialOpenCloudflare = openCloudflareOnShow,
        onSetInputMode = controller::setInputMode,
        onSetTrackpadSensitivity = controller::setTrackpadSensitivity,
        onSetNaturalScrolling = controller::setNaturalScrollingEnabled,
        onSetVideoScaleMode = controller::setVideoScaleMode,
        onSetMuteHostAudio = controller::setMuteHostAudio,
        onSetAudioDeliveryMode = controller::setAudioDeliveryMode,
        onSetPreferredAudioProfile = controller::setPreferredAudioProfile,
        onSetAllowAudioMixWithOthers = controller::setAllowAudioMixWithOthers,
        onSetDefaultDisplayPreset = controller::setDefaultDisplayPreset,
        onSetAdaptiveDataSaver = controller::setAdaptiveDataSaver,
        onSetAutoShowKeyboard = controller::setAutoShowKeyboardOnTextInput,
        onSetClipboardSync = controller::setClipboardSyncEnabled,
        onSetHostInteractionMode = controller::setHostInteractionMode,
        onSetStreamQualityHud = controller::setStreamQualityHudEnabled,
        onSetAudioDiagnosticsStrip = controller::setShowAudioDiagnosticsStrip,
        onSetSurfaceViewFallback = controller::setUseSurfaceViewFallback,
        onDismiss = {
            showSettings = false
            openCloudflareOnShow = false
        },
    )
}

private fun currentUsableDisplaySize(activity: FragmentActivity): DisplaySize {
    val decor = activity.window?.decorView
    val dm = activity.resources.displayMetrics
    val widthPx = (decor?.width?.takeIf { it > 0 } ?: dm.widthPixels).toFloat()
    val heightPx = (decor?.height?.takeIf { it > 0 } ?: dm.heightPixels).toFloat()
    val density = dm.density.coerceAtLeast(1f)
    val insets = decor?.let { ViewCompat.getRootWindowInsets(it) }
    val statusTop = (insets?.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.statusBars())?.top ?: 0).toFloat()
    val navBottom = (insets?.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.navigationBars())?.bottom ?: 0).toFloat()
    val cutout = insets?.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.displayCutout())
    val isTablet = minOf(widthPx, heightPx) / density >= 600f
    val viewport = SessionViewportGeometry.computeUsableViewport(
        rootWidthPx = widthPx,
        rootHeightPx = heightPx,
        isLandscape = widthPx > heightPx,
        isTablet = isTablet,
        density = density,
        statusBarTopPx = statusTop,
        navBarBottomPx = navBottom,
        cutoutLeftPx = (cutout?.left ?: 0).toFloat(),
        cutoutRightPx = (cutout?.right ?: 0).toFloat(),
        cutoutTopPx = (cutout?.top ?: 0).toFloat(),
        cutoutBottomPx = (cutout?.bottom ?: 0).toFloat(),
    )
    return SessionViewportGeometry.evenProportionalDisplaySize(
        viewportWidthPx = viewport.widthPx,
        viewportHeightPx = viewport.heightPx,
        density = density,
        isTablet = isTablet,
    )
}
