package com.veil.android.session

import android.util.Log
import androidx.compose.runtime.Immutable
import com.veil.android.network.TailscaleAddressDetector
import com.veil.android.storage.HostQualitySettings
import com.veil.android.storage.ResolvedHostQuality
import com.veil.android.video.VideoPipelineTelemetry
import com.veil.protocol.AudioCodec
import com.veil.protocol.AudioDeliveryMode
import com.veil.protocol.AudioProfile
import com.veil.protocol.AudioStreamConfig
import com.veil.protocol.AuthenticationFailure
import com.veil.protocol.Blob
import com.veil.protocol.ClientInfo
import com.veil.protocol.ControlRequest
import com.veil.protocol.ControlResponse
import com.veil.protocol.Controller
import com.veil.protocol.CursorShape
import com.veil.protocol.DesktopMode
import com.veil.protocol.DeviceKind
import com.veil.protocol.DisplaySize
import com.veil.protocol.HostFeature
import com.veil.protocol.HostInfo
import com.veil.protocol.InputEvent
import com.veil.protocol.LauncherContents
import com.veil.protocol.LauncherWindow
import com.veil.protocol.MacUser
import com.veil.protocol.MenuBar
import com.veil.protocol.MenuItem
import com.veil.protocol.Pairing
import com.veil.protocol.Passkey
import com.veil.protocol.Relay
import com.veil.protocol.SessionOptions
import com.veil.protocol.SessionRole
import com.veil.protocol.StreamQuality
import com.veil.protocol.TextInputState
import com.veil.protocol.TouchBarItem
import com.veil.protocol.UnlockFailure
import com.veil.protocol.VeilExtensions
import com.veil.protocol.VideoCodec
import com.veil.protocol.VideoPacket
import com.veil.protocol.X11Keysyms
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import uniffi.pinnace_ffi.Carrier
import uniffi.pinnace_ffi.Channel as FfiChannel
import uniffi.pinnace_ffi.Frame
import uniffi.pinnace_ffi.Identity
import uniffi.pinnace_ffi.PathKind
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

@Immutable
sealed interface ConnectionState {
    data object Idle : ConnectionState
    data object Connecting : ConnectionState
    data object PairingCodeRequired : ConnectionState
    data object PairingVerifying : ConnectionState
    data class PasswordRequired(val user: MacUser) : ConnectionState
    data object StartingSession : ConnectionState
    data object Streaming : ConnectionState
    data object Reconnecting : ConnectionState
    data class Failed(val message: String) : ConnectionState
}

/**
 * Normalizes host or transport launch failures into user-facing Chinese messages.
 * 1:1 port of iOS `LaunchFailureFormatter` (`AppLibraryModel.swift:377-418`).
 */
object LaunchFailureFormatter {
    fun chineseMessage(rawMessage: String, appName: String): String {
        val trimmed = rawMessage.trim()
        if (trimmed.isEmpty()) {
            return if (appName.isNotEmpty()) {
                "无法打开「$appName」，请检查 Mac 端应用状态或辅助功能权限。"
            } else {
                "无法打开应用，请检查 Mac 端应用状态或辅助功能权限。"
            }
        }
        if (containsCjk(trimmed)) {
            return if (appName.isEmpty() || trimmed.contains(appName)) {
                trimmed
            } else {
                "无法打开「$appName」：$trimmed"
            }
        }
        val lower = trimmed.lowercase()
        return when {
            lower.contains("permission") || lower.contains("accessibility") || lower.contains("not trusted") ->
                "无法打开「$appName」：Mac 端缺少辅助功能权限，请在「系统设置 → 隐私与安全性 → 辅助功能」中允许 Pinnace Host。"
            lower.contains("no standard window") || lower.contains("no window") ->
                "「$appName」未打开可用窗口，可能是后台或状态栏应用。"
            lower.contains("window not found") || lower.contains("window closed") ||
                lower.contains("window is closed") || lower.contains("closed window") ->
                "「$appName」的该窗口已在 Mac 上关闭，已为你刷新窗口列表。"
            lower.contains("not found") || lower.contains("no such file") ->
                "Mac 上未找到「$appName」，可能已被移动或卸载。"
            lower.contains("not responding") ->
                "「$appName」暂时无响应，请在 Mac 上确认应用状态后重试。"
            lower.contains("cannot move") ->
                "无法将「$appName」窗口移动到会话虚拟屏。"
            else -> if (appName.isNotEmpty()) "无法打开「$appName」：$trimmed" else "无法打开：$trimmed"
        }
    }

    private fun containsCjk(text: String): Boolean =
        text.any { ch -> ch in '\u4E00'..'\u9FFF' }
}

@Immutable
data class RecoveryUiState(
    val attempt: Int = 1,
    val maxWindowSeconds: Int = 300,
    val elapsedSeconds: Int = 0,
    val nextRetryInSeconds: Int = 1,
    val isExhausted: Boolean = false,
    val lastError: String? = null,
)

enum class ActiveRouteSource(val displayName: String) {
    LAN("局域网直连"),
    SYSTEM_TAILSCALE("Tailscale"),
    EMBEDDED_TAILNET_DIRECT("Tailscale 直连"),
    EMBEDDED_TAILNET_RELAY("Tailscale 中继"),
    CLOUDFLARE_P2P("Cloudflare P2P"),
    CLOUDFLARE_RELAY("Cloudflare 中继"),
    DIRECT("直连"),
}

enum class ForcedRouteMode {
    NONE,
    CLOUDFLARE,
    CLOUDFLARE_RELAY,
}

enum class TextInputEventKind {
    NONE,
    FOCUS,
    MOVED,
}

@Immutable
data class NetworkPathSignature(
    val isSatisfied: Boolean,
    val transportSignature: String,
)

private enum class CandidateOrigin {
    CACHED,
    LAN,
    SYSTEM_TAILSCALE,
    DIRECT,
    EMBEDDED_TAILNET_DIRECT,
    EMBEDDED_TAILNET_RELAY,
    CLOUDFLARE,
}

private data class RacedConnection(
    val connection: TransportConnection,
    val origin: CandidateOrigin,
)

@Immutable
data class SessionUiState(
    val connectionState: ConnectionState = ConnectionState.Idle,
    val recovery: RecoveryUiState? = null,
    val hostKey: String? = null,
    val hostInfo: HostInfo? = null,
    val hostFeatures: Set<HostFeature> = emptySet(),
    val controller: Controller? = null,
    val showsWindow: Boolean = false,
    val lockedUser: MacUser? = null,
    val displaySize: DisplaySize? = null,
    val streamQuality: StreamQuality? = null,
    val activeDesktopMode: DesktopMode = DesktopMode.SINGLE_APP,
    val lastRequestedDesktopMode: DesktopMode? = null,
    val desktopModeTransitioning: Boolean = false,
    val launcher: LauncherContents? = null,
    val launcherRevision: Long = 0L,
    val activeWindow: LauncherWindow? = null,
    val lastSingleAppWindow: LauncherWindow? = null,
    val menuBar: MenuBar? = null,
    val fetchedMenus: Map<Int, List<MenuItem>> = emptyMap(),
    val loadingMenuIndices: Set<Int> = emptySet(),
    val menuError: String? = null,
    val touchBar: Pair<Int, List<TouchBarItem>>? = null,
    val textInputState: TextInputState? = null,
    val lastTextInputEventKind: TextInputEventKind = TextInputEventKind.NONE,
    val textInputEventSequence: Long = 0L,
    val dockMenu: Pair<String, List<MenuItem>>? = null,
    val dockActionLoading: Boolean = false,
    val cursorShape: CursorShape = CursorShape.ARROW,
    val audioConfig: AudioStreamConfig? = null,
    val audioEnabled: Boolean = true,
    val muteHostAudio: Boolean = true,
    val audioGeneration: UByte = 0u,
    val carrier: Carrier? = null,
    val pathKind: PathKind? = null,
    val routeSource: ActiveRouteSource? = null,
    val rttMs: Int = 0,
    val pairingError: String? = null,
    val unlockError: String? = null,
    val clipboardText: String? = null,
    val toastMessage: String? = null,
    val connectionEpoch: Long = 0L,
    val reconnectEpoch: Long = 0L,
)

/**
 * Core Android session state machine implementing all 8 blueprint TLA+ invariants and exact
 * Veil protocol handshakes (`hello` -> `"veil-ext/1"` -> `beginSession(audio=false, fullChroma=false)`
 * -> `sessionReady` -> `setAudioConfig` -> `audioConfigApplied` -> `setAudio(true)`).
 */
class VeilSessionClient(
    private val transport: SessionTransport = FfiSessionTransport,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val cachedIconPathsProvider: (hostKey: String) -> List<String> = { emptyList() },
    private val hasCachedThumbnailProvider: (hostKey: String, windowId: UInt) -> Boolean = { _, _ -> true },
) {
    private val _state = MutableStateFlow(SessionUiState())
    val state: StateFlow<SessionUiState> = _state.asStateFlow()

    private val _isFetchingLauncherThumbnails = MutableStateFlow(false)
    val isFetchingLauncherThumbnails: StateFlow<Boolean> = _isFetchingLauncherThumbnails.asStateFlow()

    // Isolated high-frequency cursor shape and RTT streams so changes never recompose SessionScreen/VeilAppRoot.
    private val _cursorShape = MutableStateFlow(CursorShape.ARROW)
    val cursorShape: StateFlow<CursorShape> = _cursorShape.asStateFlow()

    private val _rttMs = MutableStateFlow(0)
    val rttMs: StateFlow<Int> = _rttMs.asStateFlow()

    val receiverMetrics = ReceiverMetrics()
    val videoTelemetry = VideoPipelineTelemetry()

    // Media & event hooks wired by Video/Audio/Storage layers
    @Volatile var onVideoPacket: ((VideoPacket, UInt) -> Unit)? = null
    @Volatile var onAudioFrame: ((ByteArray) -> Unit)? = null
    @Volatile var onAudioConfigApplied: ((AudioStreamConfig) -> Unit)? = null
    @Volatile var onBlobReceived: ((Blob) -> Unit)? = null
    @Volatile var onLauncherUpdated: ((hostKey: String, LauncherContents) -> Unit)? = null
    @Volatile var onPruneThumbnails: ((hostKey: String, Set<UInt>) -> Unit)? = null
    @Volatile var onClipboardText: ((String?) -> Unit)? = null
    @Volatile var onInvalidSavedPassword: ((hostKey: String) -> Unit)? = null
    @Volatile var onHostPaired: ((hostKey: String, hostName: String, address: String, passwordUsed: String?) -> Unit)? = null
    @Volatile var onWindowLaunched: ((UInt?) -> Unit)? = null
    @Volatile var onWindowSettled: ((UInt, UInt, UInt) -> Unit)? = null
    @Volatile var onHostDisplayChanged: ((DisplaySize) -> Unit)? = null
    @Volatile var onDesktopModeSettled: ((DesktopMode, DisplaySize, Boolean) -> Unit)? = null
    @Volatile var onSessionDisconnected: (() -> Unit)? = null
    @Volatile var onPrepareReconnect: (() -> Unit)? = null
    @Volatile var onRecoverVideoPipeline: (() -> Unit)? = null

    private val sessionEpochGen = AtomicLong(0L)
    private val connectionEpochGen = AtomicLong(0L)
    private val launcherGen = AtomicLong(0L)
    private val dockMenuGen = AtomicLong(0L)
    private val dockReconcileGen = AtomicLong(0L)

    @Volatile private var activeSessionEpoch = 0L
    @Volatile private var activeConnectionEpoch = 0L
    @Volatile private var activeConnection: TransportConnection? = null
    @Volatile private var autoReconnectEnabled = false
    @Volatile private var appInForeground = true
    @Volatile private var appLibraryOpen = false
    @Volatile private var isRecoveringSession = false
    @Volatile private var needsRestoreDesktopModeAfterReconnect = false
    @Volatile private var hasReceivedVideoFrameInConnection = false
    @Volatile private var hasRenderedVideoFrameInConnection = false
    @Volatile private var reconnectBridgePreparedForCycle = false
    @Volatile private var lastObservedNetworkPath: NetworkPathSignature? = null

    @Volatile private var clientDisplaySize = DisplaySize(1080, 2400)
    @Volatile private var clientDeviceName = "Android"
    @Volatile private var preferredDeliveryMode = AudioDeliveryMode.QUALITY_PRIORITY
    @Volatile private var preferredAudioProfile = AudioProfile.AUTO
    @Volatile private var desiredStreamQuality = HostQualitySettings().resolve(adaptiveDataSaver = false)
    @Volatile private var preferredDesktopModeForSession = DesktopMode.SINGLE_APP
    @Volatile private var initialPreferredDesktopModeApplied = false
    @Volatile private var desiredMuteHostAudio = true
    @Volatile private var autoReconnectAfterReboot = true
    @Volatile private var pairingAddress: String? = null
    @Volatile private var lastAuthPasswordUsed: String? = null

    private data class ReconnectTarget(
        val identity: Identity,
        val hostKey: String,
        val addresses: List<Pair<String, Int>>,
        val tailnetDialer: (suspend (Identity, String, Boolean) -> TransportConnection?)?,
        val cloudflareDialer: (suspend (Identity, String, Boolean) -> TransportConnection?)?,
        val forcedRoute: ForcedRouteMode,
        val sEpoch: Long,
    )
    @Volatile private var reconnectTarget: ReconnectTarget? = null
    @Volatile private var hiFiAudioConfiguredForConnection = false
    @Volatile private var audioEnabledForConnection = false
    @Volatile private var dynamicStreamControlSentForConnection = false
    @Volatile private var sessionReadyReceived = false
    @Volatile private var extensionProbeSent = false
    @Volatile private var pendingAppSwitchWindowId: UInt? = null
    @Volatile private var pendingAppSwitchFenceRev: Long = 0L
    @Volatile private var lastLaunchedAppName: String? = null
    @Volatile private var activeDockMenuRequestGen: Long = 0L
    @Volatile private var pendingDesktopModeTarget: DesktopMode? = null
    @Volatile private var lastTakeControlRequestMs: Long = 0L
    @Volatile private var lastSentPointerButtons: Int = 0
    @Volatile private var lastLauncherFetchMs: Long = 0L
    @Volatile private var lastGapLauncherFetchMs: Long = 0L

    // Pairing 20-round passkey state
    private data class PasskeySession(
        val code: String,
        val ownKey: String,
        val peerKey: String,
        var round: Int = 0,
        var currentNonce: ByteArray? = null,
        var awaitingHostCommit: Boolean = false,
        var awaitingHostReveal: Boolean = false,
    )

    private var passkeySession: PasskeySession? = null

    private var dialJob: Job? = null
    private var reconnectJob: Job? = null
    private var networkPathDebounceJob: Job? = null
    private var postReconnectVideoWatchdogJob: Job? = null
    private var recvJob: Job? = null
    private var reportJob: Job? = null
    private var dockMenuTimeoutJob: Job? = null
    private var dockReconcileJob: Job? = null
    private var desktopModeWatchdogJob: Job? = null
    private var launcherFetchTimerJob: Job? = null
    private val menuTimeouts = HashMap<Pair<Int, Int>, Job>()

    private val dispatcher = OrderedControlDispatcher(scope) { epoch, error ->
        handleTransportFailure(epoch, error)
    }

    /** Connects to a paired host by racing `connectCached`, LAN/Tailscale candidates, embedded Tailnet, and Cloudflare ICE/TURN. */
    fun connectToHost(
        identity: Identity,
        hostKey: String,
        addresses: List<String>,
        port: Int = Relay.DEFAULT_PORT,
        displaySize: DisplaySize,
        deviceName: String = "Android",
        deliveryMode: AudioDeliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
        audioProfile: AudioProfile = AudioProfile.AUTO,
        quality: ResolvedHostQuality = HostQualitySettings().resolve(adaptiveDataSaver = false),
        muteHostAudio: Boolean = true,
        preferredDesktopMode: DesktopMode = DesktopMode.SINGLE_APP,
        autoReconnectAfterReboot: Boolean = true,
        tailnetDialer: (suspend (Identity, String, Boolean) -> TransportConnection?)? = null,
        cloudflareDialer: (suspend (Identity, String, Boolean) -> TransportConnection?)? = null,
        forcedRoute: ForcedRouteMode = ForcedRouteMode.NONE,
    ) {
        val normalizedKey = hostKey.trim().lowercase()
        val parsedEndpoints = addresses.map { parseHostPort(it, port) }
        val sEpoch = beginNewSession(
            hostKey = normalizedKey,
            displaySize = displaySize,
            deviceName = deviceName,
            deliveryMode = deliveryMode,
            audioProfile = audioProfile,
            quality = quality,
            muteHostAudio = muteHostAudio,
            preferredDesktopMode = preferredDesktopMode,
            autoReconnectAfterReboot = autoReconnectAfterReboot,
            allowReconnect = true,
            initialState = ConnectionState.Connecting,
        )
        if (forcedRoute == ForcedRouteMode.CLOUDFLARE_RELAY || forcedRoute == ForcedRouteMode.CLOUDFLARE) {
            _state.update {
                it.copy(
                    routeSource = if (forcedRoute == ForcedRouteMode.CLOUDFLARE_RELAY) {
                        ActiveRouteSource.CLOUDFLARE_RELAY
                    } else ActiveRouteSource.CLOUDFLARE_P2P,
                )
            }
        }
        reconnectTarget = ReconnectTarget(
            identity = identity,
            hostKey = normalizedKey,
            addresses = parsedEndpoints,
            tailnetDialer = tailnetDialer,
            cloudflareDialer = cloudflareDialer,
            forcedRoute = forcedRoute,
            sEpoch = sEpoch,
        )
        dialJob = scope.launch {
            val winner = raceConnections(
                identity = identity,
                addresses = parsedEndpoints,
                expectedHostKey = normalizedKey,
                tryCached = forcedRoute == ForcedRouteMode.NONE,
                tailnetDialer = tailnetDialer,
                cloudflareDialer = cloudflareDialer,
                forcedRoute = forcedRoute,
            )
            if (sEpoch != activeSessionEpoch) {
                winner?.connection?.close()
                return@launch
            }
            if (winner == null) {
                _state.update {
                    if (sEpoch == activeSessionEpoch) {
                        it.copy(connectionState = ConnectionState.Failed("无法连接到主机"))
                    } else it
                }
                return@launch
            }
            attachConnection(winner.connection, sEpoch, routeSource = resolveRouteSource(winner.origin, winner.connection.pathKind))
        }
    }

    /** Starts pairing with an unverified host (`hostKey = null`). */
    fun startPairing(
        identity: Identity,
        host: String,
        port: Int = Relay.DEFAULT_PORT,
        displaySize: DisplaySize = DisplaySize(1080, 2400),
        deviceName: String = "Android",
        deliveryMode: AudioDeliveryMode = AudioDeliveryMode.QUALITY_PRIORITY,
        audioProfile: AudioProfile = AudioProfile.AUTO,
        muteHostAudio: Boolean = true,
    ) {
        val endpoint = parseHostPort(host, port)
        pairingAddress = "${endpoint.first}:${endpoint.second}"
        val sEpoch = beginNewSession(
            hostKey = null,
            displaySize = displaySize,
            deviceName = deviceName,
            deliveryMode = deliveryMode,
            audioProfile = audioProfile,
            quality = HostQualitySettings().resolve(adaptiveDataSaver = false),
            muteHostAudio = muteHostAudio,
            preferredDesktopMode = DesktopMode.SINGLE_APP,
            autoReconnectAfterReboot = false,
            allowReconnect = false,
            initialState = ConnectionState.Connecting,
        )
        reconnectTarget = null
        dialJob = scope.launch {
            val conn = runCatching {
                transport.connect(identity, endpoint.first, endpoint.second, hostKey = null)
            }.getOrNull()
            if (sEpoch != activeSessionEpoch) {
                conn?.close()
                return@launch
            }
            if (conn == null) {
                _state.update {
                    if (sEpoch == activeSessionEpoch) {
                        it.copy(connectionState = ConnectionState.Failed("无法连接至配对主机"))
                    } else it
                }
                return@launch
            }
            attachConnection(conn, sEpoch, identityKey = identity.key())
        }
    }

    private var localIdentityKey: String = ""

    /** Submits the 6-digit PIN typed by the user and initiates round 0 of the 20-round passkey proof. */
    fun submitPairingCode(code: String) {
        val sanitized = code.trim()
        if (sanitized.length != 6 || !sanitized.all(Char::isDigit)) {
            _state.update { it.copy(pairingError = "请输入 6 位数字配对码") }
            return
        }
        val conn = activeConnection ?: return
        val cEpoch = activeConnectionEpoch
        val ownKey = localIdentityKey
        val peerKey = conn.peerKey().trim().lowercase()
        val session = PasskeySession(code = sanitized, ownKey = ownKey, peerKey = peerKey)
        passkeySession = session
        _state.update { it.copy(connectionState = ConnectionState.PairingVerifying, pairingError = null) }
        sendPasskeyCommitRound(session, cEpoch)
    }

    /** Answers `PasswordRequired` with the Mac login password (`ControlRequest.Authenticate`). */
    fun submitPassword(password: String) {
        val cEpoch = activeConnectionEpoch
        lastAuthPasswordUsed = password
        _state.update { it.copy(pairingError = null) }
        dispatcher.enqueueControl(
            ControlRequest.Authenticate(
                password = password,
                client = ClientInfo(name = clientDeviceName, kind = DeviceKind.ANDROID),
            ),
            cEpoch,
        )
    }

    /** Unlocks a locked Mac screen during an active session. */
    fun unlockScreen(password: String) {
        _state.update { it.copy(unlockError = null) }
        dispatcher.enqueueControl(ControlRequest.Unlock(password), activeConnectionEpoch)
    }

    /** Explicitly disconnects and disables auto-reconnect permanently until a new connect (TLA+ Invariant #4). */
    fun disconnect() {
        autoReconnectEnabled = false
        reconnectTarget = null
        networkPathDebounceJob?.cancel()
        networkPathDebounceJob = null
        postReconnectVideoWatchdogJob?.cancel()
        postReconnectVideoWatchdogJob = null
        lastObservedNetworkPath = null
        isRecoveringSession = false
        needsRestoreDesktopModeAfterReconnect = false
        reconnectBridgePreparedForCycle = false
        reconnectJob?.cancel()
        reconnectJob = null
        val newSessionEpoch = sessionEpochGen.incrementAndGet()
        activeSessionEpoch = newSessionEpoch
        val nextConnEpoch = connectionEpochGen.incrementAndGet()
        activeConnectionEpoch = nextConnEpoch
        cancelAuxiliaryJobs()
        dialJob?.cancel()
        dialJob = null
        recvJob?.cancel()
        recvJob = null
        dispatcher.detach(nextConnEpoch)
        val oldConn = activeConnection
        activeConnection = null
        oldConn?.close()
        passkeySession = null
        receiverMetrics.reset()
        videoTelemetry.reset()
        resetPerConnectionFlags()
        _state.update {
            it.copy(
                connectionState = ConnectionState.Idle,
                recovery = null,
                dockActionLoading = false,
                dockMenu = null,
            )
        }
        onSessionDisconnected?.invoke()
    }

    /** Cancels backoff wait and dials immediately while in `Reconnecting` or `Failed` state (also resets exhausted window). */
    fun triggerImmediateReconnect() {
        val target = reconnectTarget ?: return
        if (target.sEpoch != activeSessionEpoch) return
        if (_state.value.connectionState is ConnectionState.Failed) {
            retryFromMidSessionFailure()
            return
        }
        if (!autoReconnectEnabled) return
        val lastErr = _state.value.recovery?.lastError
        prepareReconnectVideoBridgeIfNeeded()
        reconnectJob?.cancel()
        reconnectJob = null
        startReconnectLoop(target, initialError = lastErr, startImmediate = true)
    }

    /** Allows explicit user retry from a mid-session `ConnectionState.Failed` bottom card. */
    fun retryFromMidSessionFailure() {
        val target = reconnectTarget ?: return
        if (target.sEpoch != activeSessionEpoch) return
        autoReconnectEnabled = true
        val lastErr = (_state.value.connectionState as? ConnectionState.Failed)?.message
            ?: _state.value.recovery?.lastError
        prepareReconnectVideoBridgeIfNeeded()
        reconnectJob?.cancel()
        reconnectJob = null
        startReconnectLoop(target, initialError = lastErr, startImmediate = true)
    }

    /** Called by video decoder when a frame in the active connection epoch renders to surface. */
    fun noteVideoFrameRenderedInConnection() {
        hasRenderedVideoFrameInConnection = true
        if (hasReceivedVideoFrameInConnection) {
            postReconnectVideoWatchdogJob?.cancel()
            postReconnectVideoWatchdogJob = null
        }
    }

    /**
     * Observes OS network path transitions (Wi-Fi <-> Cellular <-> VPN) with ~250ms debounce
     * so stalled QUIC sockets fail over immediately without waiting for idle keepalive expiry.
     */
    fun notifyNetworkPathChanged(signature: NetworkPathSignature, immediate: Boolean = false) {
        val previous = lastObservedNetworkPath
        if (previous == signature) return
        lastObservedNetworkPath = signature
        val currentState = _state.value.connectionState
        if (currentState == ConnectionState.Idle) return
        val target = reconnectTarget ?: return
        if (!autoReconnectEnabled || target.sEpoch != activeSessionEpoch) return

        // While already reconnecting, regaining a valid path immediately skips backoff wait.
        if (currentState == ConnectionState.Reconnecting) {
            if (signature.isSatisfied) {
                networkPathDebounceJob?.cancel()
                networkPathDebounceJob = null
                Log.i(TAG, "networkPath regained while Reconnecting sig=${signature.transportSignature} -> immediate dial")
                triggerImmediateReconnect()
            }
            return
        }

        if (currentState != ConnectionState.Streaming && currentState != ConnectionState.StartingSession) {
            return
        }

        // First baseline observation after session start shouldn't cause a spurious switchover.
        if (previous == null && signature.isSatisfied) {
            return
        }

        val sEpoch = target.sEpoch
        networkPathDebounceJob?.cancel()
        networkPathDebounceJob = scope.launch {
            if (!immediate) {
                delay(NETWORK_PATH_DEBOUNCE_MS)
            }
            if (!autoReconnectEnabled || activeSessionEpoch != sEpoch) return@launch
            val latestPath = lastObservedNetworkPath ?: return@launch
            val st = _state.value.connectionState
            if (st != ConnectionState.Streaming && st != ConnectionState.StartingSession) return@launch
            if (latestPath.isSatisfied) {
                Log.i(TAG, "networkPath switched sig=${latestPath.transportSignature} -> proactive reconnect")
                tearDownStaleConnectionForSwitch()
                startReconnectLoop(target, initialError = "网络已切换，正在恢复连接…", startImmediate = true)
            } else {
                Log.w(TAG, "networkPath lost -> entering reconnecting")
                tearDownStaleConnectionForSwitch()
                startReconnectLoop(target, initialError = "网络连接已断开，等待恢复…", startImmediate = false)
            }
        }
    }

    internal fun simulateMidSessionFailedForTesting(message: String = "连接已中断") {
        _state.update {
            it.copy(
                connectionState = ConnectionState.Failed(message),
                recovery = null,
            )
        }
    }

    fun setAppInForeground(foreground: Boolean) {
        appInForeground = foreground
        if (!foreground) {
            cancelDockReconciliation()
        }
    }

    fun setAppLibraryOpen(open: Boolean) {
        appLibraryOpen = open
        if (open && appInForeground && _state.value.connectionState == ConnectionState.Streaming) {
            // Host LauncherSyncMonitor is event-driven; fetch once on open without a 2.5s poll storm.
            fetchLauncher(force = true)
        }
    }

    fun setDesktopMode(mode: DesktopMode, display: DisplaySize? = null) {
        ensureControlForInteraction()
        desktopModeWatchdogJob?.cancel()
        pendingDesktopModeTarget = mode
        _state.update {
            it.copy(
                lastRequestedDesktopMode = mode,
                desktopModeTransitioning = true,
            )
        }
        val cEpoch = activeConnectionEpoch
        val sEpoch = activeSessionEpoch
        Log.i(TAG, "setDesktopMode target=$mode display=${display?.let { "${it.width}x${it.height}" } ?: "null"}")
        dispatcher.enqueueControl(ControlRequest.SetDesktopMode(mode, display), cEpoch)
        desktopModeWatchdogJob = scope.launch {
            delay(DESKTOP_MODE_TIMEOUT_MS)
            if (activeConnectionEpoch != cEpoch || activeSessionEpoch != sEpoch) return@launch
            if (pendingDesktopModeTarget == mode) {
                pendingDesktopModeTarget = null
                val settledMode = _state.value.activeDesktopMode
                val settledDisplay = _state.value.displaySize ?: display ?: clientDisplaySize
                Log.w(TAG, "setDesktopMode watchdog expired target=$mode fallback=$settledMode display=${settledDisplay.width}x${settledDisplay.height}")
                _state.update {
                    it.copy(
                        lastRequestedDesktopMode = settledMode,
                        desktopModeTransitioning = false,
                    )
                }
                requestKeyframe()
                fetchMenuBar()
                fetchLauncher(force = true)
                onDesktopModeSettled?.invoke(settledMode, settledDisplay, _state.value.showsWindow)
            }
        }
    }

    fun setMuteHostAudio(mute: Boolean) {
        desiredMuteHostAudio = mute
        val currentConfig = _state.value.audioConfig
        val profile = preferredAudioProfile
        val mode = currentConfig?.deliveryMode ?: preferredDeliveryMode
        _state.update { it.copy(muteHostAudio = mute) }
        if (HostFeature.HIGH_FIDELITY_AUDIO in _state.value.hostFeatures && sessionReadyReceived) {
            Log.i(TAG, "setMuteHostAudio mute=$mute profile=$profile mode=$mode")
            dispatcher.enqueueControl(
                ControlRequest.SetAudioConfig(
                    profile = profile,
                    bitrate = null,
                    deliveryMode = mode,
                    muteHostAudio = mute,
                ),
                activeConnectionEpoch,
            )
        }
    }

    fun setAudioDeliveryMode(mode: AudioDeliveryMode) {
        preferredDeliveryMode = mode
        if (HostFeature.HIGH_FIDELITY_AUDIO in _state.value.hostFeatures && sessionReadyReceived) {
            Log.i(TAG, "setAudioDeliveryMode mode=$mode profile=$preferredAudioProfile muteHost=$desiredMuteHostAudio")
            dispatcher.enqueueControl(
                ControlRequest.SetAudioConfig(
                    profile = preferredAudioProfile,
                    bitrate = null,
                    deliveryMode = mode,
                    muteHostAudio = desiredMuteHostAudio,
                ),
                activeConnectionEpoch,
            )
        }
    }

    fun setAudioProfile(profile: AudioProfile) {
        preferredAudioProfile = profile
        if (HostFeature.HIGH_FIDELITY_AUDIO in _state.value.hostFeatures && sessionReadyReceived) {
            Log.i(TAG, "setAudioProfile profile=$profile mode=$preferredDeliveryMode muteHost=$desiredMuteHostAudio")
            dispatcher.enqueueControl(
                ControlRequest.SetAudioConfig(
                    profile = profile,
                    bitrate = null,
                    deliveryMode = preferredDeliveryMode,
                    muteHostAudio = desiredMuteHostAudio,
                ),
                activeConnectionEpoch,
            )
        }
    }

    fun applyStreamQuality(quality: ResolvedHostQuality) {
        desiredStreamQuality = quality
        if (HostFeature.DYNAMIC_STREAM_CONTROL in _state.value.hostFeatures && sessionReadyReceived) {
            val cEpoch = activeConnectionEpoch
            Log.i(TAG, "applyStreamQuality maxBitrate=${quality.maxBitrateBps} maxFPS=${quality.maxFps} scale=${quality.scale}")
            dispatcher.enqueueControl(ControlRequest.SetMaxBitrate(quality.maxBitrateBps), cEpoch)
            dispatcher.enqueueControl(ControlRequest.SetMaxFPS(quality.maxFps), cEpoch)
            dispatcher.enqueueControl(ControlRequest.SetScale(quality.scale), cEpoch)
        }
    }

    fun resizeDisplay(display: DisplaySize) {
        clientDisplaySize = display
        videoTelemetry.updateRequestedDisplay(display)
        dispatcher.enqueueControl(ControlRequest.ResizeDisplay(display), activeConnectionEpoch)
    }

    fun requestKeyframe() {
        dispatcher.enqueueControl(ControlRequest.RequestKeyframe, activeConnectionEpoch)
    }

    fun fetchLauncher(force: Boolean = false) {
        val now = monotonicMs()
        if (!force && lastLauncherFetchMs > 0L && now - lastLauncherFetchMs < LAUNCHER_FETCH_MIN_INTERVAL_MS) {
            return
        }
        lastLauncherFetchMs = now
        val hostKey = _state.value.hostKey.orEmpty()
        val cached = if (hostKey.isNotEmpty()) cachedIconPathsProvider(hostKey) else emptyList()
        val cEpoch = activeConnectionEpoch
        val sEpoch = activeSessionEpoch
        _isFetchingLauncherThumbnails.value = true
        launcherFetchTimerJob?.cancel()
        launcherFetchTimerJob = scope.launch {
            delay(LAUNCHER_FETCH_SHIMMER_MS)
            if (activeConnectionEpoch == cEpoch && activeSessionEpoch == sEpoch) {
                _isFetchingLauncherThumbnails.value = false
            }
        }
        dispatcher.enqueueControl(ControlRequest.FetchLauncher(cached), cEpoch)
    }

    fun takeControl() {
        val cEpoch = activeConnectionEpoch
        lastTakeControlRequestMs = monotonicMs()
        val ok = dispatcher.enqueueControl(ControlRequest.TakeControl, cEpoch)
        Log.i(TAG, "takeControl sent=$ok prev=${_state.value.controller}")
    }

    private fun ensureControlForInteraction() {
        val current = _state.value
        if (current.connectionState != ConnectionState.Streaming) return
        if (current.controller == Controller.You) return
        val now = monotonicMs()
        if (now - lastTakeControlRequestMs < TAKE_CONTROL_THROTTLE_MS) return
        lastTakeControlRequestMs = now
        val ok = dispatcher.enqueueControl(ControlRequest.TakeControl, activeConnectionEpoch)
        Log.i(INPUT_TAG, "auto takeControl sent=$ok prev=${current.controller}")
    }

    private fun monotonicMs(): Long = System.nanoTime() / 1_000_000L

    fun openApp(path: String) {
        ensureControlForInteraction()
        pendingAppSwitchFenceRev = _state.value.launcherRevision
        pendingAppSwitchWindowId = null
        lastLaunchedAppName = _state.value.launcher?.apps?.firstOrNull { it.path == path }?.name
            ?: _state.value.launcher?.dock?.firstOrNull { it.path == path }?.name
            ?: path.substringAfterLast('/').removeSuffix(".app")
        dispatcher.enqueueControl(ControlRequest.OpenApp(path), activeConnectionEpoch)
    }

    fun showWindow(id: UInt, pid: Int) {
        ensureControlForInteraction()
        pendingAppSwitchFenceRev = _state.value.launcherRevision
        pendingAppSwitchWindowId = id
        val matched = _state.value.launcher?.windows?.firstOrNull { it.id == id }
        lastLaunchedAppName = matched?.appName
        _state.update {
            it.copy(
                activeWindow = matched ?: it.activeWindow,
                lastSingleAppWindow = matched ?: it.lastSingleAppWindow,
                dockActionLoading = true,
            )
        }
        dispatcher.enqueueControl(ControlRequest.ShowWindow(id, pid), activeConnectionEpoch)
    }

    fun closeWindow(id: UInt, pid: Int) {
        ensureControlForInteraction()
        dispatcher.enqueueControl(ControlRequest.CloseWindow(id, pid), activeConnectionEpoch)
        scheduleDockReconciliation(isQuit = false)
    }

    fun fetchDockMenu(path: String) {
        val reqGen = dockMenuGen.incrementAndGet()
        activeDockMenuRequestGen = reqGen
        dockMenuTimeoutJob?.cancel()
        dispatcher.enqueueControl(ControlRequest.FetchDockMenu(path), activeConnectionEpoch)
        val cEpoch = activeConnectionEpoch
        dockMenuTimeoutJob = scope.launch {
            delay(DOCK_MENU_TIMEOUT_MS)
            if (activeConnectionEpoch == cEpoch && activeDockMenuRequestGen == reqGen) {
                activeDockMenuRequestGen = 0L
                _state.update { it.copy(dockMenu = null) }
            }
        }
    }

    fun dismissDockMenu() {
        dockMenuTimeoutJob?.cancel()
        dockMenuTimeoutJob = null
        activeDockMenuRequestGen = 0L
        _state.update { it.copy(dockMenu = null) }
    }

    /**
     * Presses a Dock menu item. Multilingual quit items (`退出`/`强制退出`/`Quit`/`Force Quit`/`結束`/`終了`/`종료`)
     * intentionally skip the loading HUD and schedule cancellable `[250ms, 800ms, 1600ms]` reconciliation polls.
     */
    fun pressDockMenuItem(path: String, item: List<Int>, title: String) {
        val isQuit = isQuitMenuTitle(title)
        _state.update {
            it.copy(
                dockMenu = null,
                dockActionLoading = !isQuit,
            )
        }
        dockMenuTimeoutJob?.cancel()
        activeDockMenuRequestGen = 0L
        dispatcher.enqueueControl(ControlRequest.PressDockMenuItem(path, item), activeConnectionEpoch)
        fetchLauncher(force = true)
        scheduleDockReconciliation(isQuit = isQuit, targetAppPath = path)
    }

    fun sendInput(event: InputEvent) {
        ensureControlForInteraction()
        val ok = dispatcher.enqueueFrame(Frame(FfiChannel.INPUT, event.encode(), 0u), activeConnectionEpoch)
        when (event) {
            is InputEvent.Pointer -> {
                val prevButtons = lastSentPointerButtons
                lastSentPointerButtons = event.buttons
                if (event.buttons != 0 || prevButtons != 0 || !ok) {
                    Log.d(
                        INPUT_TAG,
                        "pointer x=${formatCoord(event.x)} y=${formatCoord(event.y)} buttons=${event.buttons} sent=$ok ctrl=${_state.value.controller}",
                    )
                }
            }
            is InputEvent.Key -> if (event.down || !ok) {
                Log.d(INPUT_TAG, "key sym=0x${event.keysym.toString(16)} down=${event.down} sent=$ok")
            }
            is InputEvent.Scroll -> if (!ok) {
                Log.w(INPUT_TAG, "scroll dropped phase=${event.phase}")
            }
            is InputEvent.Magnify -> if (!ok) {
                Log.w(INPUT_TAG, "magnify dropped phase=${event.phase}")
            }
            else -> Unit
        }
    }

    /**
     * Schedules a pointer button release on the session coroutine scope so recompositions or
     * orientation changes inside Compose never swallow the mouse-up event.
     */
    fun sendDelayedPointerRelease(x: Double, y: Double, delayMs: Long) {
        val cEpoch = activeConnectionEpoch
        val safeDelay = delayMs.coerceAtLeast(1L)
        scope.launch {
            delay(safeDelay)
            if (activeConnectionEpoch != cEpoch) return@launch
            val release = InputEvent.Pointer(x, y, com.veil.protocol.PointerButtons.NONE)
            val ok = dispatcher.enqueueFrame(Frame(FfiChannel.INPUT, release.encode(), 0u), cEpoch)
            lastSentPointerButtons = 0
            Log.d(
                INPUT_TAG,
                "pointerRelease x=${formatCoord(x)} y=${formatCoord(y)} after=${safeDelay}ms sent=$ok",
            )
        }
    }

    private fun formatCoord(value: Double): String =
        ((value * 1000.0).toInt() / 1000.0).toString()

    fun sendText(text: String) {
        dispatcher.enqueueControl(ControlRequest.Text(text), activeConnectionEpoch)
    }

    fun leaveTextInput() {
        dispatcher.enqueueControl(ControlRequest.LeaveTextInput, activeConnectionEpoch)
    }

    fun fetchMenuBar() {
        dispatcher.enqueueControl(ControlRequest.FetchMenuBar, activeConnectionEpoch)
    }

    fun fetchMenu(pid: Int, index: Int) {
        val cEpoch = activeConnectionEpoch
        val sEpoch = activeSessionEpoch
        val key = pid to index
        menuTimeouts.remove(key)?.cancel()
        _state.update {
            it.copy(
                loadingMenuIndices = it.loadingMenuIndices + index,
                menuError = null,
            )
        }
        dispatcher.enqueueControl(ControlRequest.FetchMenu(pid, index), cEpoch)
        menuTimeouts[key] = scope.launch {
            delay(MENU_FETCH_TIMEOUT_MS)
            if (activeConnectionEpoch != cEpoch || activeSessionEpoch != sEpoch) return@launch
            menuTimeouts.remove(key)
            _state.update { cur ->
                if (cur.menuBar?.pid == pid && index in cur.loadingMenuIndices) {
                    cur.copy(
                        loadingMenuIndices = cur.loadingMenuIndices - index,
                        menuError = if (index !in cur.fetchedMenus) "菜单加载超时，请重试" else cur.menuError,
                    )
                } else cur
            }
        }
    }

    fun pressMenuItem(pid: Int, path: List<Int>) {
        dispatcher.enqueueControl(ControlRequest.PressMenuItem(pid, path), activeConnectionEpoch)
    }

    fun setClipboard(text: String) {
        dispatcher.enqueueControl(ControlRequest.SetClipboard(text), activeConnectionEpoch)
    }

    fun setAudioEnabled(on: Boolean) {
        _state.update { it.copy(audioEnabled = on) }
        dispatcher.enqueueControl(ControlRequest.SetAudio(on), activeConnectionEpoch)
    }

    fun lockRemoteMac() {
        sendInput(InputEvent.Key(X11Keysyms.CONTROL_LEFT, down = true))
        sendInput(InputEvent.Key(X11Keysyms.COMMAND_LEFT, down = true))
        sendInput(InputEvent.Key(X11Keysyms.q, down = true))
        sendInput(InputEvent.Key(X11Keysyms.q, down = false))
        sendInput(InputEvent.Key(X11Keysyms.COMMAND_LEFT, down = false))
        sendInput(InputEvent.Key(X11Keysyms.CONTROL_LEFT, down = false))
    }

    fun fetchTouchBar() {
        dispatcher.enqueueControl(ControlRequest.FetchTouchBar, activeConnectionEpoch)
    }

    fun pressTouchBarItem(pid: Int, path: List<Int>) {
        dispatcher.enqueueControl(ControlRequest.PressTouchBarItem(pid, path), activeConnectionEpoch)
    }

    fun setTouchBarValue(pid: Int, path: List<Int>, value: Double) {
        dispatcher.enqueueControl(ControlRequest.SetTouchBarValue(pid, path, value), activeConnectionEpoch)
    }

    fun dismissTouchBar() {
        _state.update { it.copy(touchBar = null) }
    }

    fun dismissMenu() {
        cancelMenuTimeouts()
        _state.update {
            it.copy(
                fetchedMenus = emptyMap(),
                loadingMenuIndices = emptySet(),
                menuError = null,
            )
        }
    }

    fun clearToast() {
        _state.update { it.copy(toastMessage = null) }
    }

    suspend fun probeReachability(
        identity: Identity,
        host: String,
        port: Int,
        hostKey: String? = null,
    ): Boolean {
        val conn = withTimeoutOrNull(2_500L) {
            runCatching { transport.connect(identity, host, port, hostKey) }.getOrNull()
        } ?: return false
        runCatching { conn.close() }
        return true
    }

    fun release() {
        disconnect()
        dispatcher.close()
        scope.cancel()
    }

    // MARK: - Internal lifecycle & message routing

    private fun beginNewSession(
        hostKey: String?,
        displaySize: DisplaySize,
        deviceName: String,
        deliveryMode: AudioDeliveryMode,
        audioProfile: AudioProfile,
        quality: ResolvedHostQuality,
        muteHostAudio: Boolean,
        preferredDesktopMode: DesktopMode,
        autoReconnectAfterReboot: Boolean,
        allowReconnect: Boolean,
        initialState: ConnectionState,
    ): Long {
        val sEpoch = sessionEpochGen.incrementAndGet()
        activeSessionEpoch = sEpoch
        val nextConnEpoch = connectionEpochGen.incrementAndGet()
        activeConnectionEpoch = nextConnEpoch
        networkPathDebounceJob?.cancel()
        networkPathDebounceJob = null
        postReconnectVideoWatchdogJob?.cancel()
        postReconnectVideoWatchdogJob = null
        lastObservedNetworkPath = null
        isRecoveringSession = false
        needsRestoreDesktopModeAfterReconnect = false
        reconnectBridgePreparedForCycle = false
        cancelAuxiliaryJobs()
        dialJob?.cancel()
        reconnectJob?.cancel()
        reconnectJob = null
        recvJob?.cancel()
        dispatcher.detach(nextConnEpoch)
        activeConnection?.close()
        activeConnection = null
        passkeySession = null
        receiverMetrics.reset()
        videoTelemetry.reset()
        videoTelemetry.updateRequestedDisplay(displaySize)
        resetPerConnectionFlags()

        autoReconnectEnabled = allowReconnect
        this.autoReconnectAfterReboot = autoReconnectAfterReboot
        clientDisplaySize = displaySize
        clientDeviceName = Pairing.deviceName(deviceName).ifEmpty { "Android" }
        preferredDeliveryMode = deliveryMode
        preferredAudioProfile = audioProfile
        desiredStreamQuality = quality
        preferredDesktopModeForSession = preferredDesktopMode
        initialPreferredDesktopModeApplied = false
        desiredMuteHostAudio = muteHostAudio
        pendingDesktopModeTarget = null
        lastAuthPasswordUsed = null

        // Host always starts fresh sessions in SINGLE_APP (sending desktopMode on sessionReady only if already FULL_DESKTOP).
        _state.value = SessionUiState(
            connectionState = initialState,
            recovery = null,
            hostKey = hostKey,
            activeDesktopMode = DesktopMode.SINGLE_APP,
            lastRequestedDesktopMode = null,
            desktopModeTransitioning = false,
            muteHostAudio = muteHostAudio,
        )
        _cursorShape.value = CursorShape.ARROW
        return sEpoch
    }

    private fun resetPerConnectionFlags() {
        hiFiAudioConfiguredForConnection = false
        audioEnabledForConnection = false
        dynamicStreamControlSentForConnection = false
        sessionReadyReceived = false
        extensionProbeSent = false
        initialPreferredDesktopModeApplied = false
        hasReceivedVideoFrameInConnection = false
        hasRenderedVideoFrameInConnection = false
        pendingAppSwitchWindowId = null
        pendingAppSwitchFenceRev = 0L
        activeDockMenuRequestGen = 0L
        lastTakeControlRequestMs = 0L
        lastSentPointerButtons = 0
        lastLauncherFetchMs = 0L
        lastGapLauncherFetchMs = 0L
        _isFetchingLauncherThumbnails.value = false
        _cursorShape.value = CursorShape.ARROW
        _rttMs.value = 0
    }

    private suspend fun raceConnections(
        identity: Identity,
        addresses: List<Pair<String, Int>>,
        expectedHostKey: String,
        tryCached: Boolean,
        tailnetDialer: (suspend (Identity, String, Boolean) -> TransportConnection?)? = null,
        cloudflareDialer: (suspend (Identity, String, Boolean) -> TransportConnection?)? = null,
        forcedRoute: ForcedRouteMode = ForcedRouteMode.NONE,
    ): RacedConnection? {
        if (forcedRoute == ForcedRouteMode.CLOUDFLARE || forcedRoute == ForcedRouteMode.CLOUDFLARE_RELAY) {
            val dialer = cloudflareDialer ?: return null
            val forceRelay = forcedRoute == ForcedRouteMode.CLOUDFLARE_RELAY
            Log.i(TAG, "forcedRoute=$forcedRoute hostPrefix=${expectedHostKey.take(8)}")
            val conn = runCatching { dialer(identity, expectedHostKey, forceRelay) }
                .onFailure { Log.w(TAG, "forced Cloudflare dial failed: ${it.message}") }
                .getOrNull() ?: return null
            if (conn.peerKey().trim().lowercase() != expectedHostKey) {
                conn.close()
                return null
            }
            return RacedConnection(conn, CandidateOrigin.CLOUDFLARE)
        }

        val hasStage2Fallback = tailnetDialer != null || cloudflareDialer != null
        val stage1TimeoutMs = if (hasStage2Fallback) STAGE1_TIMEOUT_WITH_FALLBACK_MS else null

        val stage1Winner = raceStage1Direct(
            identity = identity,
            addresses = addresses,
            expectedHostKey = expectedHostKey,
            tryCached = tryCached,
            tailnetDialer = tailnetDialer,
            perAttemptTimeoutMs = stage1TimeoutMs,
        )
        if (stage1Winner != null) return stage1Winner

        // Stage 2a: Embedded Tailnet DERP relay.
        if (tailnetDialer != null) {
            _state.update { it.copy(routeSource = ActiveRouteSource.EMBEDDED_TAILNET_RELAY) }
            Log.i(TAG, "Stage2a embeddedDERP dial hostPrefix=${expectedHostKey.take(8)}")
            val conn = runCatching { tailnetDialer(identity, expectedHostKey, true) }
                .onFailure { Log.w(TAG, "Stage2a embeddedDERP failed: ${it.message}") }
                .getOrNull()
            if (conn != null) {
                if (conn.peerKey().trim().lowercase() == expectedHostKey) {
                    return RacedConnection(conn, CandidateOrigin.EMBEDDED_TAILNET_RELAY)
                }
                conn.close()
            }
        }

        // Stage 2b: Cloudflare D1 signaling + ICE P2P / Realtime TURN-over-TLS relay.
        if (cloudflareDialer != null) {
            _state.update { it.copy(routeSource = ActiveRouteSource.CLOUDFLARE_RELAY) }
            Log.i(TAG, "Stage2b cloudflare dial hostPrefix=${expectedHostKey.take(8)}")
            val conn = runCatching { cloudflareDialer(identity, expectedHostKey, false) }
                .onFailure { Log.w(TAG, "Stage2b cloudflare failed: ${it.message}") }
                .getOrNull()
            if (conn != null) {
                if (conn.peerKey().trim().lowercase() == expectedHostKey) {
                    return RacedConnection(conn, CandidateOrigin.CLOUDFLARE)
                }
                conn.close()
            }
        }

        return null
    }

    private suspend fun raceStage1Direct(
        identity: Identity,
        addresses: List<Pair<String, Int>>,
        expectedHostKey: String,
        tryCached: Boolean,
        tailnetDialer: (suspend (Identity, String, Boolean) -> TransportConnection?)?,
        perAttemptTimeoutMs: Long?,
    ): RacedConnection? {
        val jobs = ArrayList<Job>()
        val winner = CompletableDeferred<RacedConnection?>()
        val remaining = AtomicLong(0L)
        val finished = AtomicBoolean(false)

        fun launchCandidate(
            leadDelayMs: Long,
            origin: CandidateOrigin,
            block: suspend () -> TransportConnection?,
        ) {
            remaining.incrementAndGet()
            val job = scope.launch {
                if (leadDelayMs > 0) delay(leadDelayMs)
                val conn = runCatching {
                    if (perAttemptTimeoutMs != null) {
                        withTimeoutOrNull(perAttemptTimeoutMs) { block() }
                    } else {
                        block()
                    }
                }.getOrNull()
                if (conn != null) {
                    val peerMatches = conn.peerKey().trim().lowercase() == expectedHostKey
                    if (peerMatches && finished.compareAndSet(false, true)) {
                        winner.complete(RacedConnection(conn, origin))
                        return@launch
                    } else {
                        conn.close()
                    }
                }
                if (remaining.decrementAndGet() == 0L && finished.compareAndSet(false, true)) {
                    winner.complete(null)
                }
            }
            jobs.add(job)
        }

        if (tryCached) {
            launchCandidate(leadDelayMs = 0L, origin = CandidateOrigin.CACHED) {
                transport.connectCached(identity, expectedHostKey)
            }
        }
        addresses.forEachIndexed { idx, (host, port) ->
            val isTs = TailscaleAddressDetector.isTailscaleHostString(host)
            val isLan = TailscaleAddressDetector.isLanHostString(host)
            val origin = when {
                isTs -> CandidateOrigin.SYSTEM_TAILSCALE
                isLan -> CandidateOrigin.LAN
                else -> CandidateOrigin.DIRECT
            }
            val baseLead = if (tryCached) LAN_LEAD_MS else 0L
            val tsHeadStart = if (isTs) 100L else 0L
            launchCandidate(leadDelayMs = baseLead + tsHeadStart + idx * 10L, origin = origin) {
                transport.connect(identity, host, port, expectedHostKey)
            }
        }
        if (tailnetDialer != null) {
            launchCandidate(leadDelayMs = 220L, origin = CandidateOrigin.EMBEDDED_TAILNET_DIRECT) {
                tailnetDialer(identity, expectedHostKey, false)
            }
        }

        if (remaining.get() == 0L) return null
        val selected = winner.await()
        jobs.forEach { it.cancel() }
        return selected
    }

    private fun resolveRouteSource(origin: CandidateOrigin, pathKind: PathKind): ActiveRouteSource = when (origin) {
        CandidateOrigin.CLOUDFLARE -> if (pathKind == PathKind.RELAYED) {
            ActiveRouteSource.CLOUDFLARE_RELAY
        } else {
            ActiveRouteSource.CLOUDFLARE_P2P
        }
        CandidateOrigin.EMBEDDED_TAILNET_DIRECT, CandidateOrigin.EMBEDDED_TAILNET_RELAY ->
            if (pathKind == PathKind.RELAYED) ActiveRouteSource.EMBEDDED_TAILNET_RELAY
            else ActiveRouteSource.EMBEDDED_TAILNET_DIRECT
        CandidateOrigin.SYSTEM_TAILSCALE -> ActiveRouteSource.SYSTEM_TAILSCALE
        CandidateOrigin.LAN -> ActiveRouteSource.LAN
        CandidateOrigin.CACHED -> when (pathKind) {
            PathKind.RELAYED -> ActiveRouteSource.CLOUDFLARE_RELAY
            PathKind.PUNCHED -> ActiveRouteSource.CLOUDFLARE_P2P
            PathKind.LAN -> ActiveRouteSource.LAN
            else -> ActiveRouteSource.DIRECT
        }
        CandidateOrigin.DIRECT -> when (pathKind) {
            PathKind.LAN -> ActiveRouteSource.LAN
            else -> ActiveRouteSource.DIRECT
        }
    }

    private fun attachConnection(
        conn: TransportConnection,
        sEpoch: Long,
        identityKey: String = "",
        routeSource: ActiveRouteSource? = null,
    ) {
        if (sEpoch != activeSessionEpoch) {
            conn.close()
            return
        }
        val wasRecovering = _state.value.connectionState == ConnectionState.Reconnecting || isRecoveringSession
        val cEpoch = connectionEpochGen.incrementAndGet()
        activeConnectionEpoch = cEpoch
        activeConnection = conn
        if (identityKey.isNotEmpty()) localIdentityKey = identityKey.trim().lowercase()
        resetPerConnectionFlags()
        reconnectBridgePreparedForCycle = false
        isRecoveringSession = wasRecovering
        if (wasRecovering && _state.value.activeDesktopMode == DesktopMode.FULL_DESKTOP) {
            needsRestoreDesktopModeAfterReconnect = true
        }
        dispatcher.attach(conn, cEpoch)
        Log.i(
            TAG,
            "connected carrier=${conn.carrier} path=${conn.pathKind} route=$routeSource recovering=$wasRecovering pq=${conn.isPostQuantum} rttMs=${conn.rttMs()} host=${conn.peerIp()}",
        )

        val initialRtt = conn.rttMs().toInt()
        _rttMs.value = initialRtt
        _state.update {
            it.copy(
                hostKey = it.hostKey ?: conn.peerKey().trim().lowercase(),
                carrier = conn.carrier,
                pathKind = conn.pathKind,
                routeSource = routeSource ?: it.routeSource,
                rttMs = initialRtt,
                recovery = null,
                connectionEpoch = cEpoch,
                reconnectEpoch = if (wasRecovering) it.reconnectEpoch + 1L else it.reconnectEpoch,
            )
        }

        recvJob?.cancel()
        recvJob = scope.launch {
            try {
                while (activeConnectionEpoch == cEpoch && activeSessionEpoch == sEpoch) {
                    val frame = conn.recv()
                    if (activeConnectionEpoch != cEpoch || activeSessionEpoch != sEpoch) break
                    handleIncomingFrame(frame, cEpoch)
                }
            } catch (t: Throwable) {
                handleTransportFailure(cEpoch, t)
            }
        }
    }

    private fun handleIncomingFrame(frame: Frame, cEpoch: Long) {
        if (cEpoch != activeConnectionEpoch) return
        when (frame.channel) {
            FfiChannel.CONTROL -> {
                val response = runCatching { ControlResponse.decode(frame.payload) }
                    .onFailure { Log.w(TAG, "ControlResponse.decode failed bytes=${frame.payload.size}: ${it.message}") }
                    .getOrNull() ?: return
                handleControlResponse(response, cEpoch)
            }
            FfiChannel.BOTTLE -> {
                val ext = VeilExtensions.decodeExtensionBottle(frame.payload) ?: return
                mergeExtendedFeatures(ext, cEpoch)
            }
            FfiChannel.VIDEO -> {
                val packet = runCatching { VideoPacket.decode(frame.payload) }.getOrNull() ?: return
                hasReceivedVideoFrameInConnection = true
                if (hasRenderedVideoFrameInConnection) {
                    postReconnectVideoWatchdogJob?.cancel()
                    postReconnectVideoWatchdogJob = null
                }
                videoTelemetry.recordHostPush(frame.payload.size)
                receiverMetrics.recordVideoPacket(
                    sentAtUs = packet.sentAt,
                    payloadByteCount = frame.payload.size,
                    tookUs = frame.tookUs,
                )
                onVideoPacket?.invoke(packet, frame.tookUs)
            }
            FfiChannel.AUDIO -> {
                onAudioFrame?.invoke(frame.payload)
            }
            FfiChannel.BLOB -> {
                val blob = runCatching { Blob.decode(frame.payload) }.getOrNull() ?: return
                onBlobReceived?.invoke(blob)
            }
            else -> Unit
        }
    }

    private fun handleControlResponse(response: ControlResponse, cEpoch: Long) {
        if (cEpoch != activeConnectionEpoch) return
        when (response) {
            ControlResponse.PairingRequired -> {
                dispatcher.enqueueControl(
                    ControlRequest.RequestCode(ClientInfo(clientDeviceName, DeviceKind.ANDROID)),
                    cEpoch,
                )
            }
            ControlResponse.EnterCode -> {
                _state.update { it.copy(connectionState = ConnectionState.PairingCodeRequired, pairingError = null) }
            }
            is ControlResponse.PasskeyCommit -> handleHostPasskeyCommit(response, cEpoch)
            is ControlResponse.PasskeyReveal -> handleHostPasskeyReveal(response, cEpoch)
            is ControlResponse.CodeRejected -> {
                passkeySession = null
                _state.update {
                    it.copy(
                        connectionState = ConnectionState.PairingCodeRequired,
                        pairingError = "配对码错误或已过期，请重试",
                    )
                }
            }
            is ControlResponse.PasswordRequired -> {
                passkeySession = null
                _state.update { it.copy(connectionState = ConnectionState.PasswordRequired(response.user), pairingError = null) }
            }
            ControlResponse.PasswordRejected -> {
                _state.update { it.copy(pairingError = "Mac 登录密码错误") }
            }
            is ControlResponse.AuthenticationFailed -> {
                autoReconnectEnabled = false
                val msg = when (response.reason) {
                    AuthenticationFailure.PAIRING_CLOSED ->
                        "Mac 端未开启配对窗口，请在 Mac 打开 PinnaceHost「配对新设备」后重试"
                    AuthenticationFailure.WRONG_PASSWORD -> "Mac 登录密码错误"
                    AuthenticationFailure.DENIED -> "Mac 端拒绝了本次连接"
                    AuthenticationFailure.TOO_MANY_ATTEMPTS -> "尝试次数过多，请稍后再试"
                }
                Log.w(TAG, "authenticationFailed reason=${response.reason}")
                _state.update { it.copy(connectionState = ConnectionState.Failed(msg)) }
            }
            is ControlResponse.Hello -> {
                val hostKey = activeConnection?.peerKey()?.trim()?.lowercase().orEmpty()
                val baseFeatures = response.host.features.toSet()
                Log.i(
                    TAG,
                    "hello host=${response.host.computerName} platform=${response.host.platform} baseFeatures=${baseFeatures.map { it.rawValue }} locked=${response.host.locked != null}",
                )
                _state.update {
                    it.copy(
                        hostKey = hostKey.ifEmpty { it.hostKey },
                        hostInfo = response.host,
                        hostFeatures = it.hostFeatures + baseFeatures,
                        lockedUser = response.host.locked,
                        connectionState = ConnectionState.StartingSession,
                    )
                }
                if (pairingAddress != null && hostKey.isNotEmpty()) {
                    onHostPaired?.invoke(hostKey, response.host.computerName, pairingAddress!!, lastAuthPasswordUsed)
                    pairingAddress = null
                }
                // 1) Immediately send opt-in "veil-ext/1" probe on Bottle before/alongside BeginSession.
                if (!extensionProbeSent) {
                    extensionProbeSent = true
                    val probe = VeilExtensions.probeFrame()
                    dispatcher.enqueueFrame(Frame(FfiChannel.BOTTLE, probe.payload, 0u), cEpoch)
                }
                // 2) Safe Android v1 BeginSession: HEVC only, fullChroma=false, hdr=false, audioCodecs includes AAC_ELD, audio=false initially.
                val q = desiredStreamQuality
                val options = SessionOptions(
                    display = clientDisplaySize,
                    maxBitrate = q.maxBitrateBps,
                    fullChroma = false,
                    hdr = false,
                    maxFPS = q.maxFps,
                    fitsContent = true,
                    videoCodecs = listOf(VideoCodec.HEVC),
                    audioCodecs = listOf(AudioCodec.OPUS, AudioCodec.AAC_ELD),
                    audio = false,
                )
                videoTelemetry.updateRequestedDisplay(options.display)
                Log.i(
                    TAG,
                    "beginSession display=${options.display.width}x${options.display.height} maxBitrate=${options.maxBitrate} maxFPS=${options.maxFPS} video=${options.videoCodecs} audio=${options.audioCodecs} audioOn=${options.audio} fullChroma=${options.fullChroma}",
                )
                dispatcher.enqueueControl(ControlRequest.BeginSession(options, SessionRole.CONTROL), cEpoch)
            }
            is ControlResponse.SessionReady -> {
                sessionReadyReceived = true
                val wasRecovering = isRecoveringSession
                isRecoveringSession = false
                activeConnection?.enterSession()
                Log.i(
                    TAG,
                    "sessionReady recovering=$wasRecovering display=${response.display.width}x${response.display.height} video=${response.videoCodec} audio=${response.audioCodec} features=${_state.value.hostFeatures.map { it.rawValue }.sorted()}",
                )
                videoTelemetry.updateRequestedDisplay(response.display)
                val readyRtt = activeConnection?.rttMs()?.toInt() ?: _rttMs.value
                _rttMs.value = readyRtt
                _state.update {
                    it.copy(
                        connectionState = ConnectionState.Streaming,
                        displaySize = response.display,
                        rttMs = readyRtt,
                    )
                }
                startReceiverReportLoop(cEpoch)
                if (_state.value.controller != Controller.You) {
                    lastTakeControlRequestMs = monotonicMs()
                    dispatcher.enqueueControl(ControlRequest.TakeControl, cEpoch)
                    Log.i(INPUT_TAG, "takeControl sent on sessionReady")
                }
                dispatcher.enqueueControl(ControlRequest.RequestKeyframe, cEpoch)
                onHostDisplayChanged?.invoke(response.display)
                dispatcher.enqueueControl(ControlRequest.SubscribeWindowSettled, cEpoch)
                dispatcher.enqueueControl(ControlRequest.SubscribeClipboard, cEpoch)
                if (HostFeature.CURSOR_SHAPE in _state.value.hostFeatures) {
                    dispatcher.enqueueControl(ControlRequest.SubscribeCursorShape, cEpoch)
                }
                fetchLauncher(force = true)
                configureDynamicStreamControlIfReady(cEpoch)
                configureHiFiAudioIfReady(cEpoch)
                applyPreferredDesktopModeIfReady(cEpoch)
                if (wasRecovering) {
                    startPostReconnectVideoWatchdog(cEpoch, activeSessionEpoch)
                }
            }
            is ControlResponse.HostFeatures -> {
                mergeExtendedFeatures(response.features, cEpoch)
            }
            is ControlResponse.AudioConfigApplied -> {
                val config = response.config
                Log.i(
                    TAG,
                    "audioConfigApplied profile=${config.profile} codec=${config.codec} mode=${config.deliveryMode} rate=${config.sampleRate} frameMs=${config.frameDurationMs} gen=${config.generation} muteHost=${config.muteHostAudio}",
                )
                _state.update {
                    it.copy(
                        audioConfig = config,
                        audioGeneration = config.generation,
                        muteHostAudio = config.muteHostAudio ?: it.muteHostAudio,
                    )
                }
                onAudioConfigApplied?.invoke(config)
                if (!audioEnabledForConnection) {
                    audioEnabledForConnection = true
                    Log.i(TAG, "setAudio(true) after audioConfigApplied")
                    dispatcher.enqueueControl(ControlRequest.SetAudio(on = true), cEpoch)
                }
            }
            is ControlResponse.ControllerChanged -> {
                Log.i(INPUT_TAG, "controllerChanged controller=${response.controller} showsWindow=${response.showsWindow}")
                if (response.controller != Controller.You) {
                    lastTakeControlRequestMs = 0L
                }
                _state.update {
                    it.copy(
                        controller = response.controller,
                        showsWindow = response.showsWindow,
                        activeWindow = if (!response.showsWindow && it.activeDesktopMode == DesktopMode.SINGLE_APP) {
                            null
                        } else it.activeWindow,
                    )
                }
            }
            is ControlResponse.SessionFailed -> {
                // Terminal host failure — never auto-reconnect (TLA+ Invariant #4).
                autoReconnectEnabled = false
                _state.update { it.copy(connectionState = ConnectionState.Failed(response.message)) }
            }
            is ControlResponse.Display -> {
                Log.i(FLICKER_TAG, "display ${response.display.width}x${response.display.height}")
                videoTelemetry.updateRequestedDisplay(response.display)
                _state.update { it.copy(displaySize = response.display) }
                onHostDisplayChanged?.invoke(response.display)
            }
            is ControlResponse.Quality -> {
                videoTelemetry.updateHostQuality(response.quality)
                _state.update { it.copy(streamQuality = response.quality) }
            }
            is ControlResponse.MenuBarState -> {
                val current = _state.value.menuBar
                val changed = current == null ||
                    current.pid != response.menuBar.pid ||
                    current.titles != response.menuBar.titles
                if (changed) {
                    cancelMenuTimeouts()
                }
                _state.update {
                    if (changed) {
                        it.copy(
                            menuBar = response.menuBar,
                            fetchedMenus = emptyMap(),
                            loadingMenuIndices = emptySet(),
                            menuError = null,
                        )
                    } else {
                        it.copy(menuBar = response.menuBar)
                    }
                }
            }
            is ControlResponse.Menu -> {
                menuTimeouts.remove(response.pid to response.index)?.cancel()
                _state.update {
                    if (it.menuBar == null || it.menuBar.pid == response.pid) {
                        it.copy(
                            fetchedMenus = it.fetchedMenus + (response.index to response.items),
                            loadingMenuIndices = it.loadingMenuIndices - response.index,
                            menuError = null,
                        )
                    } else it
                }
            }
            is ControlResponse.TouchBar -> {
                _state.update { it.copy(touchBar = response.pid to response.items) }
            }
            is ControlResponse.TextInputFocus -> {
                val nextSeq = _state.value.textInputEventSequence + 1L
                Log.i(
                    INPUT_TAG,
                    "textInputFocus focused=${response.state != null} seq=$nextSeq frame=${response.state?.frame}",
                )
                _state.update {
                    it.copy(
                        textInputState = response.state,
                        lastTextInputEventKind = TextInputEventKind.FOCUS,
                        textInputEventSequence = nextSeq,
                    )
                }
            }
            is ControlResponse.TextInputMoved -> {
                val nextSeq = _state.value.textInputEventSequence + 1L
                _state.update {
                    it.copy(
                        textInputState = response.state,
                        lastTextInputEventKind = TextInputEventKind.MOVED,
                        textInputEventSequence = nextSeq,
                    )
                }
            }
            is ControlResponse.Launcher -> {
                applyLauncherUpdate(response.contents)
            }
            ControlResponse.Launched -> {
                Log.i(FLICKER_TAG, "launched pendingWinId=$pendingAppSwitchWindowId")
                _state.update { it.copy(dockActionLoading = false) }
                onWindowLaunched?.invoke(pendingAppSwitchWindowId)
                pendingAppSwitchWindowId = null
            }
            is ControlResponse.LaunchFailed -> {
                val msg = LaunchFailureFormatter.chineseMessage(response.message, lastLaunchedAppName.orEmpty())
                _state.update { it.copy(dockActionLoading = false, toastMessage = msg) }
                pendingAppSwitchWindowId = null
                fetchLauncher(force = true)
            }
            ControlResponse.NoWindowOpened -> {
                _state.update {
                    it.copy(
                        dockActionLoading = false,
                        toastMessage = "该应用未打开可用窗口，可能是后台或状态栏应用。",
                    )
                }
            }
            is ControlResponse.CloseFailed -> {
                _state.update {
                    it.copy(toastMessage = "窗口未能立即关闭，可能正在等待存储确认。")
                }
            }
            is ControlResponse.ScreenLocked -> {
                Log.i(TAG, "screenLocked user=${response.user.name}")
                _state.update { it.copy(lockedUser = response.user, unlockError = null) }
            }
            ControlResponse.ScreenUnlocked -> {
                Log.i(TAG, "screenUnlocked")
                _state.update { it.copy(lockedUser = null, unlockError = null) }
            }
            is ControlResponse.UnlockFailed -> {
                if (response.reason == UnlockFailure.WRONG_PASSWORD) {
                    _state.value.hostKey?.let { onInvalidSavedPassword?.invoke(it) }
                }
                _state.update {
                    it.copy(
                        unlockError = if (response.reason == UnlockFailure.WRONG_PASSWORD) {
                            "密码错误，请重新输入"
                        } else {
                            "尝试次数过多，请稍后再试"
                        },
                    )
                }
            }
            is ControlResponse.DockMenu -> {
                if (activeDockMenuRequestGen == 0L) return
                dockMenuTimeoutJob?.cancel()
                activeDockMenuRequestGen = 0L
                Log.i(TAG, "dockMenu path=${response.path} items=${response.items.size}")
                _state.update { it.copy(dockMenu = response.path to response.items) }
            }
            is ControlResponse.WindowSettled -> {
                Log.i(FLICKER_TAG, "windowSettled id=${response.id} size=${response.width}x${response.height}")
                onWindowSettled?.invoke(response.id, response.width, response.height)
            }
            is ControlResponse.Clipboard -> {
                _state.update { it.copy(clipboardText = response.text) }
                onClipboardText?.invoke(response.text)
            }
            is ControlResponse.CursorShapeChanged -> {
                _cursorShape.value = response.shape
            }
            is ControlResponse.DesktopModeChanged -> {
                // TLA+ Invariant #5: outdated response cannot clobber newer pending intent.
                val pending = pendingDesktopModeTarget
                Log.i(TAG, "desktopModeChanged mode=${response.mode} display=${response.display.width}x${response.display.height} pending=$pending")
                if (pending == null || pending == response.mode) {
                    desktopModeWatchdogJob?.cancel()
                    desktopModeWatchdogJob = null
                    pendingDesktopModeTarget = null
                    cancelMenuTimeouts()
                    videoTelemetry.updateRequestedDisplay(response.display)
                    _state.update {
                        it.copy(
                            activeDesktopMode = response.mode,
                            lastRequestedDesktopMode = response.mode,
                            desktopModeTransitioning = false,
                            displaySize = response.display,
                            activeWindow = if (response.mode == DesktopMode.FULL_DESKTOP) null else it.activeWindow,
                            fetchedMenus = emptyMap(),
                            loadingMenuIndices = emptySet(),
                            menuError = null,
                        )
                    }
                    requestKeyframe()
                    fetchMenuBar()
                    fetchLauncher(force = true)
                    onHostDisplayChanged?.invoke(response.display)
                    onDesktopModeSettled?.invoke(response.mode, response.display, _state.value.showsWindow)
                }
            }
            ControlResponse.WindowClosed -> {
                cancelMenuTimeouts()
                _state.update {
                    it.copy(
                        activeWindow = null,
                        menuBar = null,
                        fetchedMenus = emptyMap(),
                        loadingMenuIndices = emptySet(),
                        menuError = null,
                    )
                }
            }
            else -> Unit
        }
    }

    private fun mergeExtendedFeatures(features: List<HostFeature>, cEpoch: Long) {
        val hadCursor = HostFeature.CURSOR_SHAPE in _state.value.hostFeatures
        _state.update { it.copy(hostFeatures = it.hostFeatures + features) }
        Log.i(TAG, "extendedFeatures received=${features.map { "${it.name}(${it.rawValue})" }}")
        val nowHasCursor = HostFeature.CURSOR_SHAPE in _state.value.hostFeatures
        if (sessionReadyReceived) {
            if (!hadCursor && nowHasCursor) {
                dispatcher.enqueueControl(ControlRequest.SubscribeCursorShape, cEpoch)
            }
            configureDynamicStreamControlIfReady(cEpoch)
            configureHiFiAudioIfReady(cEpoch)
            applyPreferredDesktopModeIfReady(cEpoch)
        }
    }

    private fun applyPreferredDesktopModeIfReady(cEpoch: Long) {
        if (!sessionReadyReceived) return
        val shouldRestoreFullDesktop = needsRestoreDesktopModeAfterReconnect
        val shouldApplyInitialFullDesktop = !initialPreferredDesktopModeApplied &&
            preferredDesktopModeForSession == DesktopMode.FULL_DESKTOP
        if (!shouldRestoreFullDesktop && !shouldApplyInitialFullDesktop) return
        if (HostFeature.FULL_DESKTOP !in _state.value.hostFeatures) return
        initialPreferredDesktopModeApplied = true
        needsRestoreDesktopModeAfterReconnect = false
        if (shouldRestoreFullDesktop || _state.value.activeDesktopMode != DesktopMode.FULL_DESKTOP) {
            Log.i(TAG, "applying FULL_DESKTOP after sessionReady restore=$shouldRestoreFullDesktop")
            setDesktopMode(DesktopMode.FULL_DESKTOP, _state.value.displaySize)
        }
    }

    private fun configureDynamicStreamControlIfReady(cEpoch: Long) {
        if (dynamicStreamControlSentForConnection) return
        if (!sessionReadyReceived) return
        if (HostFeature.DYNAMIC_STREAM_CONTROL !in _state.value.hostFeatures) return
        dynamicStreamControlSentForConnection = true
        val q = desiredStreamQuality
        Log.i(
            TAG,
            "dynamicStreamControl setMaxBitrate=${q.maxBitrateBps} setMaxFPS=${q.maxFps} setScale=${q.scale}",
        )
        dispatcher.enqueueControl(ControlRequest.SetMaxBitrate(q.maxBitrateBps), cEpoch)
        dispatcher.enqueueControl(ControlRequest.SetMaxFPS(q.maxFps), cEpoch)
        dispatcher.enqueueControl(ControlRequest.SetScale(q.scale), cEpoch)
    }

    private fun configureHiFiAudioIfReady(cEpoch: Long) {
        if (hiFiAudioConfiguredForConnection) return
        if (!sessionReadyReceived) return
        if (HostFeature.HIGH_FIDELITY_AUDIO !in _state.value.hostFeatures) return
        hiFiAudioConfiguredForConnection = true
        Log.i(TAG, "setAudioConfig profile=$preferredAudioProfile mode=$preferredDeliveryMode muteHost=$desiredMuteHostAudio")
        dispatcher.enqueueControl(
            ControlRequest.SetAudioConfig(
                profile = preferredAudioProfile,
                bitrate = null,
                deliveryMode = preferredDeliveryMode,
                muteHostAudio = desiredMuteHostAudio,
            ),
            cEpoch,
        )
    }

    private fun applyLauncherUpdate(contents: LauncherContents) {
        val current = _state.value
        val activeIds = contents.windows.mapTo(HashSet()) { it.id }

        val refreshedExistingActive = current.activeWindow?.let { ex ->
            if (ex.id in activeIds) contents.windows.firstOrNull { it.id == ex.id } else null
        }
        val inferredActive = if (current.activeDesktopMode == DesktopMode.SINGLE_APP &&
            current.showsWindow &&
            refreshedExistingActive == null
        ) {
            pendingAppSwitchWindowId?.let { id -> contents.windows.firstOrNull { it.id == id } }
                ?: current.menuBar?.pid?.let { pid -> contents.windows.firstOrNull { it.pid == pid } }
        } else null

        val nextActiveWindow = refreshedExistingActive ?: inferredActive
        val nextLastSingleAppWindow = when {
            nextActiveWindow != null -> nextActiveWindow
            current.lastSingleAppWindow != null && current.lastSingleAppWindow.id in activeIds ->
                contents.windows.firstOrNull { it.id == current.lastSingleAppWindow.id }
            else -> null
        }
        val clearMenuBar = current.activeDesktopMode == DesktopMode.SINGLE_APP &&
            current.activeWindow != null &&
            nextActiveWindow == null

        if (contents == current.launcher &&
            nextActiveWindow == current.activeWindow &&
            nextLastSingleAppWindow == current.lastSingleAppWindow &&
            !clearMenuBar &&
            !current.dockActionLoading
        ) {
            return
        }

        val nextRev = launcherGen.incrementAndGet()
        Log.i(
            TAG,
            "launcher rev=$nextRev windows=${contents.windows.size} dock=${contents.dock.size} apps=${contents.apps.size}",
        )
        _state.update {
            it.copy(
                launcher = contents,
                launcherRevision = nextRev,
                activeWindow = nextActiveWindow,
                lastSingleAppWindow = nextLastSingleAppWindow,
                menuBar = if (clearMenuBar) null else it.menuBar,
                fetchedMenus = if (clearMenuBar) emptyMap() else it.fetchedMenus,
                loadingMenuIndices = if (clearMenuBar) emptySet() else it.loadingMenuIndices,
                menuError = if (clearMenuBar) null else it.menuError,
                dockActionLoading = if (nextRev > pendingAppSwitchFenceRev) false else it.dockActionLoading,
            )
        }
        current.hostKey?.let { hk ->
            onPruneThumbnails?.invoke(hk, activeIds)
            onLauncherUpdated?.invoke(hk, contents)
            if (appLibraryOpen && appInForeground && _state.value.connectionState == ConnectionState.Streaming) {
                val missingAny = contents.windows.any { !hasCachedThumbnailProvider(hk, it.id) }
                val now = monotonicMs()
                if (missingAny && (lastGapLauncherFetchMs == 0L || now - lastGapLauncherFetchMs >= LAUNCHER_GAP_FETCH_COOLDOWN_MS)) {
                    lastGapLauncherFetchMs = now
                    Log.i("VeilThumbs", "gap fetchLauncher triggered windows=${contents.windows.size}")
                    fetchLauncher(force = false)
                }
            }
        }
    }

    private fun sendPasskeyCommitRound(session: PasskeySession, cEpoch: Long) {
        val bit = Passkey.bit(session.round, session.code) ?: return
        val nonce = Pairing.random(Passkey.NONCE_LENGTH)
        val commitment = Passkey.commitment(
            role = Passkey.Role.PHONE,
            ownKey = session.ownKey,
            peerKey = session.peerKey,
            round = session.round,
            nonce = nonce,
            bit = bit,
        )
        session.currentNonce = nonce
        session.awaitingHostCommit = true
        session.awaitingHostReveal = false
        dispatcher.enqueueControl(ControlRequest.PasskeyCommit(session.round, commitment), cEpoch)
    }

    private fun handleHostPasskeyCommit(msg: ControlResponse.PasskeyCommit, cEpoch: Long) {
        val session = passkeySession ?: return
        if (!session.awaitingHostCommit || msg.round != session.round) return
        val nonce = session.currentNonce ?: return
        session.awaitingHostCommit = false
        session.awaitingHostReveal = true
        pendingHostCommitments[msg.round] = msg.commitment
        dispatcher.enqueueControl(ControlRequest.PasskeyReveal(session.round, nonce), cEpoch)
    }

    private val pendingHostCommitments = HashMap<Int, ByteArray>()

    private fun handleHostPasskeyReveal(msg: ControlResponse.PasskeyReveal, cEpoch: Long) {
        val session = passkeySession ?: return
        if (!session.awaitingHostReveal || msg.round != session.round) return
        val hostCommitment = pendingHostCommitments.remove(msg.round) ?: return
        val bit = Passkey.bit(msg.round, session.code) ?: return
        val ok = Passkey.opens(
            commitment = hostCommitment,
            by = Passkey.Role.HOST,
            ownKey = session.ownKey,
            peerKey = session.peerKey,
            round = msg.round,
            nonce = msg.nonce,
            bit = bit,
        )
        if (!ok) {
            passkeySession = null
            pendingHostCommitments.clear()
            _state.update {
                it.copy(
                    connectionState = ConnectionState.PairingCodeRequired,
                    pairingError = "配对码校验未通过，请重新输入",
                )
            }
            return
        }
        if (session.round + 1 < Passkey.ROUNDS) {
            session.round += 1
            sendPasskeyCommitRound(session, cEpoch)
        } else {
            session.awaitingHostReveal = false
            pendingHostCommitments.clear()
        }
    }

    private fun scheduleDockReconciliation(isQuit: Boolean, targetAppPath: String? = null) {
        cancelDockReconciliation()
        val gen = dockReconcileGen.incrementAndGet()
        val cEpoch = activeConnectionEpoch
        val sEpoch = activeSessionEpoch
        val baselineRunning = targetAppPath?.let { path ->
            _state.value.launcher?.dock?.any { it.path == path && it.isRunning } == true
        } ?: false
        dockReconcileJob = scope.launch {
            for (offsetMs in DOCK_RECONCILE_OFFSETS_MS) {
                delay(offsetMs)
                if (activeConnectionEpoch != cEpoch || activeSessionEpoch != sEpoch || dockReconcileGen.get() != gen) {
                    return@launch
                }
                if (!appInForeground || _state.value.connectionState != ConnectionState.Streaming) return@launch
                fetchLauncher(force = true)
                if (isQuit && targetAppPath != null && baselineRunning) {
                    val stillRunning = _state.value.launcher?.dock?.any { it.path == targetAppPath && it.isRunning } == true
                    if (!stillRunning) return@launch
                }
            }
        }
    }

    private fun cancelDockReconciliation() {
        dockReconcileGen.incrementAndGet()
        dockReconcileJob?.cancel()
        dockReconcileJob = null
    }

    private fun cancelMenuTimeouts() {
        menuTimeouts.values.forEach { it.cancel() }
        menuTimeouts.clear()
    }

    private fun startReceiverReportLoop(cEpoch: Long) {
        reportJob?.cancel()
        reportJob = scope.launch {
            while (activeConnectionEpoch == cEpoch && _state.value.connectionState == ConnectionState.Streaming) {
                delay(RECEIVER_REPORT_INTERVAL_MS)
                if (activeConnectionEpoch != cEpoch) break
                videoTelemetry.maybeEmitPerSecondLog()
                val report = receiverMetrics.drainReport() ?: continue
                dispatcher.enqueueFrame(Frame(FfiChannel.REPORT, report.encode(), 0u), cEpoch)
                activeConnection?.let { conn ->
                    _rttMs.value = conn.rttMs().toInt()
                }
            }
        }
    }

    private fun prepareReconnectVideoBridgeIfNeeded() {
        if (reconnectBridgePreparedForCycle) return
        reconnectBridgePreparedForCycle = true
        onPrepareReconnect?.invoke()
    }

    private fun tearDownStaleConnectionForSwitch() {
        prepareReconnectVideoBridgeIfNeeded()
        postReconnectVideoWatchdogJob?.cancel()
        postReconnectVideoWatchdogJob = null
        cancelAuxiliaryJobs()
        val nextConnEpoch = connectionEpochGen.incrementAndGet()
        activeConnectionEpoch = nextConnEpoch
        dispatcher.detach(nextConnEpoch)
        recvJob?.cancel()
        recvJob = null
        val oldConn = activeConnection
        activeConnection = null
        oldConn?.close()
    }

    private fun startPostReconnectVideoWatchdog(cEpoch: Long, sEpoch: Long) {
        postReconnectVideoWatchdogJob?.cancel()
        postReconnectVideoWatchdogJob = scope.launch {
            delay(WATCHDOG_KEYFRAME_DELAY_MS)
            if (activeConnectionEpoch != cEpoch || activeSessionEpoch != sEpoch) return@launch
            if (!hasReceivedVideoFrameInConnection || !hasRenderedVideoFrameInConnection) {
                Log.i(TAG, "post-reconnect watchdog stage1 -> requestKeyframe (rx=$hasReceivedVideoFrameInConnection rendered=$hasRenderedVideoFrameInConnection)")
                requestKeyframe()
            } else {
                return@launch
            }
            delay(WATCHDOG_PIPELINE_RECOVER_DELAY_MS - WATCHDOG_KEYFRAME_DELAY_MS)
            if (activeConnectionEpoch != cEpoch || activeSessionEpoch != sEpoch) return@launch
            if (!hasReceivedVideoFrameInConnection || !hasRenderedVideoFrameInConnection) {
                Log.w(TAG, "post-reconnect watchdog stage2 -> recoverPipelineAfterReconnect + requestKeyframe")
                onRecoverVideoPipeline?.invoke()
                requestKeyframe()
            } else {
                return@launch
            }
            delay(WATCHDOG_RECONNECT_DELAY_MS - WATCHDOG_PIPELINE_RECOVER_DELAY_MS)
            if (activeConnectionEpoch != cEpoch || activeSessionEpoch != sEpoch) return@launch
            if (!hasReceivedVideoFrameInConnection && autoReconnectEnabled) {
                val target = reconnectTarget ?: return@launch
                if (target.sEpoch != activeSessionEpoch) return@launch
                Log.w(TAG, "post-reconnect watchdog stage3 -> zero video frames arrived, proactive reconnect")
                tearDownStaleConnectionForSwitch()
                startReconnectLoop(target, initialError = "重连后画面未恢复，正在重新连接…", startImmediate = true)
            }
        }
    }

    private fun handleTransportFailure(cEpoch: Long, error: Throwable) {
        if (cEpoch != activeConnectionEpoch) return
        postReconnectVideoWatchdogJob?.cancel()
        postReconnectVideoWatchdogJob = null
        cancelAuxiliaryJobs()
        dispatcher.detach(cEpoch)
        val oldConn = activeConnection
        activeConnection = null
        oldConn?.close()
        val current = _state.value
        if (current.connectionState == ConnectionState.Idle || current.connectionState is ConnectionState.Failed) {
            return
        }
        val target = reconnectTarget
        if (autoReconnectEnabled && target != null && target.sEpoch == activeSessionEpoch) {
            prepareReconnectVideoBridgeIfNeeded()
            startReconnectLoop(target, initialError = error.message, startImmediate = false)
        } else {
            _state.update {
                it.copy(
                    connectionState = ConnectionState.Failed(error.message ?: "连接已断开"),
                    recovery = null,
                )
            }
        }
    }

    private fun startReconnectLoop(
        target: ReconnectTarget,
        initialError: String?,
        startImmediate: Boolean,
    ) {
        reconnectJob?.cancel()
        isRecoveringSession = true
        val maxWindowSec = recoveryWindowSeconds(autoReconnectAfterReboot)
        val startedAtMs = monotonicMs()
        _state.update {
            it.copy(
                connectionState = ConnectionState.Reconnecting,
                recovery = RecoveryUiState(
                    attempt = 1,
                    maxWindowSeconds = maxWindowSec,
                    elapsedSeconds = 0,
                    nextRetryInSeconds = if (startImmediate) 0 else RECONNECT_BACKOFF_SEC.first(),
                    isExhausted = false,
                    lastError = initialError,
                ),
            )
        }
        reconnectJob = scope.launch {
            var attempt = 1
            while (autoReconnectEnabled && target.sEpoch == activeSessionEpoch) {
                if (!(startImmediate && attempt == 1)) {
                    val waitSec = reconnectBackoffSeconds(attempt)
                    for (remaining in waitSec downTo 1) {
                        if (!autoReconnectEnabled || target.sEpoch != activeSessionEpoch) return@launch
                        val elapsed = ((monotonicMs() - startedAtMs) / 1_000L).toInt().coerceAtLeast(0)
                        if (elapsed >= maxWindowSec) {
                            _state.update {
                                it.copy(
                                    connectionState = ConnectionState.Reconnecting,
                                    recovery = RecoveryUiState(
                                        attempt = attempt,
                                        maxWindowSeconds = maxWindowSec,
                                        elapsedSeconds = elapsed,
                                        nextRetryInSeconds = 0,
                                        isExhausted = true,
                                        lastError = initialError ?: "超过自动重连时间窗口",
                                    ),
                                )
                            }
                            return@launch
                        }
                        _state.update {
                            it.copy(
                                connectionState = ConnectionState.Reconnecting,
                                recovery = RecoveryUiState(
                                    attempt = attempt,
                                    maxWindowSeconds = maxWindowSec,
                                    elapsedSeconds = elapsed,
                                    nextRetryInSeconds = remaining,
                                    isExhausted = false,
                                    lastError = initialError,
                                ),
                            )
                        }
                        delay(1_000L)
                    }
                }
                if (!autoReconnectEnabled || target.sEpoch != activeSessionEpoch) return@launch
                val elapsedNow = ((monotonicMs() - startedAtMs) / 1_000L).toInt().coerceAtLeast(0)
                _state.update {
                    it.copy(
                        connectionState = ConnectionState.Reconnecting,
                        recovery = RecoveryUiState(
                            attempt = attempt,
                            maxWindowSeconds = maxWindowSec,
                            elapsedSeconds = elapsedNow,
                            nextRetryInSeconds = 0,
                            isExhausted = false,
                            lastError = initialError,
                        ),
                    )
                }
                Log.i(TAG, "reconnect attempt=$attempt elapsed=${elapsedNow}s/${maxWindowSec}s")
                val winner = raceConnections(
                    identity = target.identity,
                    addresses = target.addresses,
                    expectedHostKey = target.hostKey,
                    tryCached = false,
                    tailnetDialer = target.tailnetDialer,
                    cloudflareDialer = target.cloudflareDialer,
                    forcedRoute = target.forcedRoute,
                )
                if (!autoReconnectEnabled || target.sEpoch != activeSessionEpoch) {
                    winner?.connection?.close()
                    return@launch
                }
                if (winner != null) {
                    val route = resolveRouteSource(winner.origin, winner.connection.pathKind)
                    Log.i(TAG, "reconnect succeeded on attempt=$attempt carrier=${winner.connection.carrier} route=$route")
                    attachConnection(winner.connection, target.sEpoch, routeSource = route)
                    return@launch
                }
                attempt++
                val elapsedAfter = ((monotonicMs() - startedAtMs) / 1_000L).toInt().coerceAtLeast(0)
                if (elapsedAfter >= maxWindowSec) {
                    _state.update {
                        it.copy(
                            connectionState = ConnectionState.Reconnecting,
                            recovery = RecoveryUiState(
                                attempt = attempt,
                                maxWindowSeconds = maxWindowSec,
                                elapsedSeconds = elapsedAfter,
                                nextRetryInSeconds = 0,
                                isExhausted = true,
                                lastError = initialError ?: "未能连接到 Mac",
                            ),
                        )
                    }
                    return@launch
                }
            }
        }
    }

    private fun cancelAuxiliaryJobs() {
        reportJob?.cancel()
        reportJob = null
        dockMenuTimeoutJob?.cancel()
        dockMenuTimeoutJob = null
        desktopModeWatchdogJob?.cancel()
        desktopModeWatchdogJob = null
        launcherFetchTimerJob?.cancel()
        launcherFetchTimerJob = null
        _isFetchingLauncherThumbnails.value = false
        cancelMenuTimeouts()
        cancelDockReconciliation()
    }

    internal fun parseHostPort(raw: String, defaultPort: Int): Pair<String, Int> {
        val trimmed = raw.trim()
        val lastColon = trimmed.lastIndexOf(':')
        if (lastColon > 0 && trimmed.indexOf(']') < lastColon) {
            val host = trimmed.substring(0, lastColon).trim('[', ']')
            val parsedPort = trimmed.substring(lastColon + 1).toIntOrNull()
            if (parsedPort != null && parsedPort in 1..65535) {
                return host to parsedPort
            }
        }
        return trimmed.trim('[', ']') to defaultPort
    }

    companion object {
        private const val TAG = "VeilSession"
        private const val INPUT_TAG = "VeilInput"
        private const val FLICKER_TAG = "VeilFlicker"
        const val NETWORK_PATH_DEBOUNCE_MS = 250L
        const val WATCHDOG_KEYFRAME_DELAY_MS = 800L
        const val WATCHDOG_PIPELINE_RECOVER_DELAY_MS = 2_200L
        const val WATCHDOG_RECONNECT_DELAY_MS = 4_800L
        const val TAKE_CONTROL_THROTTLE_MS = 500L
        const val LAUNCHER_FETCH_MIN_INTERVAL_MS = 1_000L
        const val LAUNCHER_GAP_FETCH_COOLDOWN_MS = 2_000L
        const val LAUNCHER_FETCH_SHIMMER_MS = 2_400L
        const val DEFAULT_MAX_BITRATE_BPS = 30_000_000
        const val DEFAULT_MAX_FPS = 60
        const val LAN_LEAD_MS = 50L
        const val STAGE1_TIMEOUT_WITH_FALLBACK_MS = 4_000L
        const val RECEIVER_REPORT_INTERVAL_MS = 250L
        const val DOCK_MENU_TIMEOUT_MS = 2_000L
        const val MENU_FETCH_TIMEOUT_MS = 5_000L
        const val DESKTOP_MODE_TIMEOUT_MS = 6_000L
        val DOCK_RECONCILE_OFFSETS_MS = longArrayOf(250L, 800L, 1_600L)
        val RECONNECT_BACKOFF_SEC = intArrayOf(1, 2, 3, 5, 8, 10, 12)
        const val REBOOT_RECOVERY_WINDOW_SEC = 300
        const val STANDARD_RECOVERY_WINDOW_SEC = 45

        fun recoveryWindowSeconds(autoReconnectAfterReboot: Boolean): Int =
            if (autoReconnectAfterReboot) REBOOT_RECOVERY_WINDOW_SEC else STANDARD_RECOVERY_WINDOW_SEC

        fun reconnectBackoffSeconds(attempt: Int): Int {
            val idx = (attempt - 1).coerceIn(0, RECONNECT_BACKOFF_SEC.lastIndex)
            return RECONNECT_BACKOFF_SEC[idx]
        }

        private val QUIT_KEYWORDS = listOf(
            "强制退出",
            "force quit",
            "退出",
            "quit",
            "結束",
            "終了",
            "종료",
        )

        fun isQuitMenuTitle(title: String): Boolean {
            val normalized = title.trim().lowercase()
            return QUIT_KEYWORDS.any { normalized.contains(it) }
        }
    }
}
