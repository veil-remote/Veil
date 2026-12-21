package com.veil.android.ui.session

import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.SurfaceTexture
import android.util.Log
import android.view.Surface
import android.view.TextureView
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.AndroidExternalSurface
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.mandatorySystemGestures
import androidx.compose.foundation.layout.navigationBarsIgnoringVisibility
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsIgnoringVisibility
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.veil.android.audio.AudioTelemetry
import com.veil.android.input.AutoKeyboardFocusStateMachine
import com.veil.android.input.TouchscreenGestureEngine
import com.veil.android.input.TrackpadGestureEngine
import com.veil.android.session.ConnectionState
import com.veil.android.session.SessionUiState
import com.veil.android.storage.AppSettings
import com.veil.android.storage.HostShortcutConfig
import com.veil.android.storage.InputMode
import com.veil.android.storage.ShortcutAction
import com.veil.android.storage.ShortcutSlot
import com.veil.android.storage.VideoScaleMode
import com.veil.android.ui.components.VeilBottomCardOverlay
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.rememberCachedImageBitmap
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.library.LandscapeAppLibraryDrawer
import com.veil.android.ui.library.PortraitAppLibraryDrawer
import com.veil.android.ui.library.PortraitDrawerDetent
import com.veil.android.ui.library.PortraitDrawerSafeArea
import com.veil.android.ui.shortcuts.ShortcutSlotEditorSheet
import com.veil.android.ui.shortcuts.SideShortcutSlotsOverlay
import com.veil.android.ui.shortcuts.rememberSideShortcutGeometry
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.android.ui.theme.VeilSpringPhysics
import com.veil.android.video.VideoPipelineTelemetry
import com.veil.protocol.AudioWireCodec
import com.veil.protocol.CursorShape
import com.veil.protocol.DesktopMode
import com.veil.protocol.DockApp
import com.veil.protocol.HostFeature
import com.veil.protocol.InputEvent
import com.veil.protocol.LauncherWindow
import com.veil.protocol.PointerButtons
import com.veil.protocol.X11Keysyms
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.max
import kotlin.math.roundToInt

private enum class ActivePopover {
    NONE,
    MENU_BAR,
    TOUCH_BAR,
    CONTROL_CENTER,
}

/**
 * Full-screen remote Mac session screen engineered for 120Hz zero-jank motion:
 * - Standalone [SharedTransitionLayout] powering `⊞ / bottom capsule <-> AppLibraryDrawer` and
 *   `••• <-> ControlCenterPopover` morphs with zero double-mounts
 * - Permanent `.hazeSource` on the video container + Haze guardrail skipping `hazeEffect` when
 *   drawer coverage exceeds `85%`
 * - ALL per-frame animated values (`videoScale`, `videoTranslateX`, `videoRadius`, `videoDimAlpha`,
 *   `imeOffsetY`, `drawerOffset`, `scrimAlpha`) read strictly inside `graphicsLayer` / `offset` /
 *   `drawBehind` — **zero recomposition** during drags or spring settlements
 * - Isolated telemetry flows (`videoFpsFlow`, `audioTelemetryFlow`, `cursorShapeFlow`, `assetVersionFlow`)
 * - Full VelocityTracker release velocity inheritance & mid-flight interruption on all gestures.
 */
@OptIn(ExperimentalSharedTransitionApi::class, ExperimentalLayoutApi::class)
@Composable
fun SessionScreen(
    hostName: String,
    sessionHostKey: String? = null,
    hasHostMacAddress: Boolean = false,
    effectiveInputMode: InputMode? = null,
    disconnectFrozenFrame: Bitmap? = null,
    initialHostPreview: Bitmap? = null,
    sessionState: SessionUiState,
    settings: AppSettings,
    shortcutConfig: HostShortcutConfig,
    audioTelemetryFlow: StateFlow<AudioTelemetry>,
    videoFpsFlow: StateFlow<Double>,
    videoTelemetry: VideoPipelineTelemetry? = null,
    cursorShapeFlow: StateFlow<CursorShape>,
    rttMsFlow: StateFlow<Int> = remember { MutableStateFlow(sessionState.rttMs) },
    openLibraryPromptSeq: StateFlow<Long> = remember { MutableStateFlow(0L) },
    assetVersionFlow: StateFlow<Long>? = null,
    isFetchingThumbnailsFlow: StateFlow<Boolean>? = null,
    videoWidth: Int,
    videoHeight: Int,
    maskVisible: Boolean,
    hasRenderedFirstFrame: Boolean = true,
    isActiveSession: Boolean = true,
    initialFullScreenLibrary: Boolean,
    trackpadEngine: TrackpadGestureEngine,
    touchscreenEngine: TouchscreenGestureEngine,
    onSurfaceCreated: (Surface, Int, Int) -> Unit,
    onSurfaceChanged: (Surface, Int, Int) -> Unit,
    onSurfaceDestroyed: () -> Unit,
    thumbnailForWindow: (UInt) -> Bitmap?,
    isThumbnailRejected: (UInt) -> Boolean = { false },
    iconForPath: (String) -> Bitmap?,
    onDrawerThumbStats: (Set<UInt>) -> Unit = {},
    onSendInput: (InputEvent) -> Unit,
    onSendDelayedPointerRelease: (x: Double, y: Double, delayMs: Long) -> Unit = { x, y, _ ->
        onSendInput(InputEvent.Pointer(x, y, PointerButtons.NONE))
    },
    onSendKeyCombo: (List<UInt>, UInt) -> Unit,
    onSendText: (String) -> Unit,
    onLeaveTextInput: () -> Unit,
    onToggleInputMode: () -> Unit,
    onToggleAudio: () -> Unit,
    onToggleMuteHostAudio: (Boolean) -> Unit,
    onToggleAutoShowKeyboard: () -> Unit = {},
    onToggleDesktopMode: () -> Unit,
    onLockMac: () -> Unit,
    onRefreshFrame: () -> Unit,
    onOpenSettings: () -> Unit,
    onImmediateReconnect: () -> Unit = {},
    onSendWakeOnLAN: () -> Unit = {},
    onDisconnect: (Bitmap?) -> Unit,
    onRegisterDisconnectSnapshotProvider: ((() -> Bitmap?)?) -> Unit = {},
    onSessionTransitionDisposed: () -> Unit = {},
    onSelectWindow: (LauncherWindow) -> Unit,
    onCloseWindow: (LauncherWindow) -> Unit,
    onOpenApp: (String) -> Unit,
    onLongPressDock: (DockApp) -> Unit,
    onPressDockMenuItem: (path: String, item: List<Int>, title: String) -> Unit,
    onDismissDockMenu: () -> Unit,
    onFetchMenuBar: () -> Unit,
    onFetchMenu: (Int, Int) -> Unit,
    onPressMenuItem: (Int, List<Int>) -> Unit,
    onFetchTouchBar: () -> Unit,
    onPressTouchBarItem: (Int, List<Int>) -> Unit,
    onSetTouchBarValue: (Int, List<Int>, Double) -> Unit,
    onSetClipboard: (String) -> Unit,
    onLibraryOpenChanged: (Boolean) -> Unit,
    onUpdateShortcutConfig: (HostShortcutConfig) -> Unit,
    onExecuteShortcut: (ShortcutAction) -> Unit,
    onClearToast: () -> Unit,
    onAuthorizedResize: (Int, Int) -> Unit = { _, _ -> },
    rootSharedTransitionScope: SharedTransitionScope? = null,
    rootAnimatedVisibilityScope: AnimatedVisibilityScope? = null,
    modifier: Modifier = Modifier,
) {
    val hazeState = remember { HazeState() }
    val density = LocalDensity.current
    val view = LocalView.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()

    var textureViewRef by remember { mutableStateOf<TextureView?>(null) }
    var createdSurface by remember { mutableStateOf<Surface?>(null) }
    val renderedThumbnailIds = remember { ConcurrentHashMap.newKeySet<UInt>() }
    val onRenderedThumbnailChanged = remember {
        { id: UInt, rendered: Boolean ->
            if (rendered) renderedThumbnailIds.add(id) else renderedThumbnailIds.remove(id)
            Unit
        }
    }
    val currentOnSurfaceCreated by rememberUpdatedState(onSurfaceCreated)
    val currentOnSurfaceChanged by rememberUpdatedState(onSurfaceChanged)
    val currentOnSurfaceDestroyed by rememberUpdatedState(onSurfaceDestroyed)
    val currentOnDisconnect by rememberUpdatedState(onDisconnect)
    val currentOnDrawerThumbStats by rememberUpdatedState(onDrawerThumbStats)

    fun performDisconnect() {
        val frozen = captureTextureViewSnapshot(textureViewRef)
        currentOnDisconnect(frozen)
    }

    DisposableEffect(Unit) {
        onRegisterDisconnectSnapshotProvider { captureTextureViewSnapshot(textureViewRef) }
        onDispose {
            onRegisterDisconnectSnapshotProvider(null)
            createdSurface?.release()
            createdSurface = null
            textureViewRef = null
            onSessionTransitionDisposed()
        }
    }

    val resolvedInputMode = effectiveInputMode ?: settings.inputMode
    val cursorPositionState = remember { mutableStateOf(Offset(0.5f, 0.5f)) }
    val cursorVisibleState = remember { mutableStateOf(resolvedInputMode == InputMode.TRACKPAD) }
    val clickFeedbackState = remember { ClickFeedbackState() }
    var recentTapNormY by remember { mutableStateOf<Float?>(null) }
    var recentTapAtMs by remember { mutableLongStateOf(0L) }

    var activePopover by remember { mutableStateOf(ActivePopover.NONE) }
    var menuNavState by remember { mutableStateOf(MenuBarNavigationState()) }
    var controlCenterSwipeDismissing by remember { mutableStateOf(false) }
    val controlCenterDismissProgress = remember { mutableFloatStateOf(0f) }

    LaunchedEffect(activePopover, sessionState.menuBar?.pid) {
        if (activePopover != ActivePopover.MENU_BAR) {
            menuNavState = MenuBarNavigationState()
        } else {
            menuNavState = MenuBarNavigationState()
        }
    }

    var keyboardVisible by remember { mutableStateOf(false) }
    val autoKbMachine = remember { AutoKeyboardFocusStateMachine() }
    val blurHideJobHolder = remember { arrayOfNulls<kotlinx.coroutines.Job>(1) }
    val viewportZoom = remember { ViewportZoomController() }
    val configuration = LocalConfiguration.current
    val hardwareKeyboardAttached = configuration.keyboard != Configuration.KEYBOARD_NOKEYS &&
        configuration.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO
    var prevImeBottomPx by remember { mutableIntStateOf(0) }
    var latchedModifiers by remember { mutableStateOf<Set<UInt>>(emptySet()) }
    var searchQuery by remember { mutableStateOf("") }
    var landscapeSearchExpanded by remember { mutableStateOf(false) }
    var focusSearchTrigger by remember { mutableIntStateOf(0) }
    var editingSlot by remember { mutableStateOf<ShortcutSlot?>(null) }

    var portraitDetent by remember {
        mutableStateOf(if (initialFullScreenLibrary) PortraitDrawerDetent.FULL_SCREEN_ENTRY else PortraitDrawerDetent.CLOSED)
    }
    var landscapeDrawerOpen by remember { mutableStateOf(initialFullScreenLibrary) }
    var landscapeSwipeDismissing by remember { mutableStateOf(false) }
    var portraitSwipeDismissing by remember { mutableStateOf(false) }
    var portraitGrabberDragging by remember { mutableStateOf(false) }
    var portraitGrabberSettlingClosed by remember { mutableStateOf(false) }

    var isDraggingDrawer by remember { mutableStateOf(false) }
    var isDraggingLandscapeDrawer by remember { mutableStateOf(false) }
    var rawLandscapeDragX by remember { mutableFloatStateOf(0f) }
    var rawPortraitDragY by remember { mutableFloatStateOf(0f) }

    val drawerTranslationY = remember { Animatable(0f) }
    val landscapeDragOffsetX = remember { Animatable(0f) }
    val landscapeBackdropProgress = remember { Animatable(if (initialFullScreenLibrary) 1f else 0f) }

    LaunchedEffect(resolvedInputMode) {
        cursorVisibleState.value = resolvedInputMode == InputMode.TRACKPAD
    }

    val supportsFullDesktop = HostFeature.FULL_DESKTOP in sessionState.hostFeatures
    val supportsHiFiAudio = HostFeature.HIGH_FIDELITY_AUDIO in sessionState.hostFeatures
    val hasTouchBar = !sessionState.touchBar?.second.isNullOrEmpty()
    val useRealtimeBlur = !settings.useSurfaceViewFallback

    // Auto-clear toast after 2200ms
    LaunchedEffect(sessionState.toastMessage) {
        if (sessionState.toastMessage != null) {
            delay(VeilMotion.TOAST_DURATION_MS)
            onClearToast()
        }
    }

    // Track keyboard visibility & grace period suppressing non-authorized masks/resizes
    val imeBottomPx = WindowInsets.ime.getBottom(density)
    var suppressMaskUntilMs by remember { mutableLongStateOf(0L) }
    LaunchedEffect(imeBottomPx, keyboardVisible) {
        if (imeBottomPx > 0 || keyboardVisible) {
            suppressMaskUntilMs = Long.MAX_VALUE
        } else if (suppressMaskUntilMs == Long.MAX_VALUE) {
            suppressMaskUntilMs = System.currentTimeMillis() + VeilMotion.KEYBOARD_SUPPRESS_GRACE_MS
        }
    }

    var visualExpanded by remember { mutableStateOf(false) }
    LaunchedEffect(isActiveSession) {
        visualExpanded = isActiveSession
    }
    val sharedCornerDp by animateDpAsState(
        targetValue = if (visualExpanded && isActiveSession) 0.dp else 16.dp,
        animationSpec = VeilMotion.interactive(0.5.dp),
        label = "sessionSharedCorner",
    )
    val clampedSharedCornerDp = sharedCornerDp.coerceAtLeast(0.dp)
    val normalizedSessionHostKey = sessionHostKey?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
    val sharedScope = rootSharedTransitionScope
    val rootSharedCardMod = if (
        normalizedSessionHostKey != null &&
        sharedScope != null &&
        rootAnimatedVisibilityScope != null
    ) {
        with(sharedScope) {
            Modifier.sharedBounds(
                sharedContentState = rememberSharedContentState("host-card-$normalizedSessionHostKey"),
                animatedVisibilityScope = rootAnimatedVisibilityScope,
                boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                    contentScale = ContentScale.Crop,
                    alignment = Alignment.Center,
                ),
                clipInOverlayDuringTransition = OverlayClip(RoundedCornerShape(clampedSharedCornerDp)),
                zIndexInOverlay = 4f,
            )
        }
    } else Modifier

    Box(
        modifier = modifier
            .fillMaxSize()
            .then(rootSharedCardMod)
            .clip(RoundedCornerShape(clampedSharedCornerDp))
            .background(VeilColors.PureBlack),
    ) {
        BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
            val screenW = maxWidth
            val screenH = maxHeight
            val isLandscape = screenW > screenH
            val isTablet = minOf(screenW, screenH) >= 600.dp || screenW >= 1000.dp
            val screenWPx = with(density) { screenW.toPx() }
            val screenHPx = with(density) { screenH.toPx() }
            val peekTopY = screenHPx * 0.55f
            val closedTopY = screenHPx

            // Coordinated portrait detent animation — prevents LaunchedEffect from clobbering initialVelocity!
            fun targetYForDetent(detent: PortraitDrawerDetent): Float = when (detent) {
                PortraitDrawerDetent.CLOSED -> closedTopY
                PortraitDrawerDetent.PEEK -> peekTopY
                PortraitDrawerDetent.LARGE, PortraitDrawerDetent.FULL_SCREEN_ENTRY -> 0f
            }

            fun animatePortraitTo(
                target: PortraitDrawerDetent,
                initialVelocity: Float = 0f,
                swipeDismiss: Boolean = false,
            ) {
                val targetY = targetYForDetent(target)
                val spec: SpringSpec<Float> = when {
                    target == PortraitDrawerDetent.CLOSED -> VeilMotion.dismissPixelSpring
                    drawerTranslationY.value < 0f -> VeilMotion.rubberReturnSpring
                    else -> VeilMotion.interactivePixelSpring
                }
                if (target != PortraitDrawerDetent.CLOSED) {
                    portraitSwipeDismissing = false
                    portraitGrabberSettlingClosed = false
                } else {
                    portraitGrabberSettlingClosed = true
                    if (swipeDismiss) {
                        portraitSwipeDismissing = true
                    }
                }
                portraitDetent = target
                landscapeDrawerOpen = target != PortraitDrawerDetent.CLOSED
                if (target == PortraitDrawerDetent.CLOSED) {
                    landscapeSearchExpanded = false
                    searchQuery = ""
                }
                scope.launch {
                    try {
                        drawerTranslationY.animateTo(
                            targetValue = targetY,
                            animationSpec = spec,
                            initialVelocity = initialVelocity,
                        )
                    } finally {
                        if (target == PortraitDrawerDetent.CLOSED && portraitDetent == PortraitDrawerDetent.CLOSED) {
                            portraitGrabberSettlingClosed = false
                        }
                    }
                }
            }

            fun setLandscapeDrawerSynced(open: Boolean, swipeDismiss: Boolean = false) {
                landscapeSwipeDismissing = swipeDismiss
                landscapeDrawerOpen = open
                portraitDetent = if (open) PortraitDrawerDetent.PEEK else PortraitDrawerDetent.CLOSED
                if (!open) {
                    landscapeSearchExpanded = false
                    searchQuery = ""
                }
                if (open) {
                    scope.launch {
                        landscapeDragOffsetX.snapTo(0f)
                        landscapeBackdropProgress.animateTo(1f, VeilMotion.interactiveSpring)
                    }
                } else if (!swipeDismiss) {
                    scope.launch {
                        landscapeBackdropProgress.animateTo(0f, VeilMotion.dismissSpring)
                    }
                }
            }

            // Initialize drawer position strictly on orientation/screen-size changes (never mid-drag!)
            var lastLayoutSignature by remember { mutableStateOf<Pair<Boolean, Int>?>(null) }
            val currentSig = isLandscape to screenHPx.toInt()
            LaunchedEffect(currentSig) {
                if (lastLayoutSignature != currentSig) {
                    lastLayoutSignature = currentSig
                    if (!isLandscape && !isDraggingDrawer) {
                        drawerTranslationY.snapTo(targetYForDetent(portraitDetent))
                    } else if (isLandscape && !isDraggingLandscapeDrawer) {
                        landscapeDragOffsetX.snapTo(0f)
                        landscapeBackdropProgress.snapTo(if (landscapeDrawerOpen) 1f else 0f)
                    }
                }
            }

            // Reactive Compose WindowInsets so rotating into/out of landscape updates cutouts & bars immediately.
            val layoutDirection = LocalLayoutDirection.current
            val cutoutLeftPx = WindowInsets.displayCutout.getLeft(density, layoutDirection).toFloat()
            val cutoutRightPx = WindowInsets.displayCutout.getRight(density, layoutDirection).toFloat()
            val cutoutTopPx = WindowInsets.displayCutout.getTop(density).toFloat()
            val cutoutBottomPx = WindowInsets.displayCutout.getBottom(density).toFloat()
            val statusBarTopPx = if (!isLandscape) {
                WindowInsets.statusBarsIgnoringVisibility.getTop(density).toFloat()
            } else 0f
            val mandatoryGesturesTopPx = if (!isLandscape) {
                WindowInsets.mandatorySystemGestures.getTop(density).toFloat()
            } else 0f
            val navBarBottomPx = if (!isLandscape) {
                WindowInsets.navigationBarsIgnoringVisibility.getBottom(density).toFloat()
            } else 0f
            val navBarBottomDp = with(density) { navBarBottomPx.toDp() }
            val portraitDockBottomPad = if (navBarBottomDp > 0.dp) navBarBottomDp + 6.dp else 12.dp
            val portraitDrawerTopSafeInsetDp = PortraitDrawerSafeArea.computeTopSafeInsetDp(
                statusBarTopDp = with(density) { statusBarTopPx.toDp().value },
                cutoutTopDp = with(density) { cutoutTopPx.toDp().value },
                mandatoryGesturesTopDp = with(density) { mandatoryGesturesTopPx.toDp().value },
            ).dp
            val grabberDragStartTopY = (closedTopY - with(density) { (portraitDockBottomPad + 72.dp).toPx() })
                .coerceIn(peekTopY, closedTopY)

            val usableViewport = SessionViewportGeometry.computeUsableViewport(
                rootWidthPx = screenWPx,
                rootHeightPx = screenHPx,
                isLandscape = isLandscape,
                isTablet = isTablet,
                density = density.density,
                statusBarTopPx = statusBarTopPx,
                navBarBottomPx = navBarBottomPx,
                cutoutLeftPx = cutoutLeftPx,
                cutoutRightPx = cutoutRightPx,
                cutoutTopPx = cutoutTopPx,
                cutoutBottomPx = cutoutBottomPx,
            )
            val targetDisplaySize = SessionViewportGeometry.resolveSessionDisplaySize(
                viewport = usableViewport,
                density = density.density,
                isTablet = isTablet,
                preset = settings.defaultDisplayPreset,
            )

            val lastAuthorizedSize = remember { mutableStateOf<com.veil.protocol.DisplaySize?>(null) }
            LaunchedEffect(targetDisplaySize.width, targetDisplaySize.height, isActiveSession, sharedScope?.isTransitionActive) {
                if (!isActiveSession || sharedScope?.isTransitionActive == true || imeBottomPx > 0 || keyboardVisible) {
                    return@LaunchedEffect
                }
                val prev = lastAuthorizedSize.value
                if (prev == null) {
                    lastAuthorizedSize.value = targetDisplaySize
                    if (SessionViewportGeometry.isSignificantDisplayChange(sessionState.displaySize, targetDisplaySize)) {
                        onAuthorizedResize(targetDisplaySize.width, targetDisplaySize.height)
                    }
                    return@LaunchedEffect
                }
                if (SessionViewportGeometry.isSignificantDisplayChange(prev, targetDisplaySize)) {
                    delay(120L)
                    lastAuthorizedSize.value = targetDisplaySize
                    onAuthorizedResize(targetDisplaySize.width, targetDisplaySize.height)
                }
            }

            val drawerOpen = if (isLandscape) {
                landscapeDrawerOpen
            } else {
                portraitDetent != PortraitDrawerDetent.CLOSED
            }
            val portraitDrawerVisible = !isLandscape && (
                portraitDetent != PortraitDrawerDetent.CLOSED ||
                    portraitGrabberDragging ||
                    portraitGrabberSettlingClosed
                )

            LaunchedEffect(drawerOpen) {
                onLibraryOpenChanged(drawerOpen)
                if (drawerOpen) {
                    controlCenterSwipeDismissing = false
                    controlCenterDismissProgress.floatValue = 0f
                    activePopover = ActivePopover.NONE
                    if (keyboardVisible) {
                        blurHideJobHolder[0]?.cancel()
                        keyboardVisible = false
                        latchedModifiers = emptySet()
                        onLeaveTextInput()
                    }
                }
            }

            var prevDesktopMode by remember { mutableStateOf(sessionState.activeDesktopMode) }
            LaunchedEffect(sessionState.activeDesktopMode) {
                if (prevDesktopMode != sessionState.activeDesktopMode) {
                    prevDesktopMode = sessionState.activeDesktopMode
                    if (sessionState.activeDesktopMode == DesktopMode.FULL_DESKTOP) {
                        if (isLandscape && landscapeDrawerOpen) {
                            setLandscapeDrawerSynced(false)
                        } else if (!isLandscape && portraitDetent != PortraitDrawerDetent.CLOSED) {
                            animatePortraitTo(PortraitDrawerDetent.CLOSED)
                        }
                    }
                }
            }

            val localViewportZoomEnabled = sessionState.activeDesktopMode == DesktopMode.FULL_DESKTOP &&
                !settings.useSurfaceViewFallback
            val isViewportZoomed by remember(viewportZoom, localViewportZoomEnabled) {
                derivedStateOf { localViewportZoomEnabled && viewportZoom.isZoomed }
            }
            LaunchedEffect(
                localViewportZoomEnabled,
                isLandscape,
                usableViewport,
                sessionState.connectionEpoch,
                isActiveSession,
            ) {
                viewportZoom.resetImmediate()
            }

            LaunchedEffect(drawerOpen, sessionState.launcherRevision, isActiveSession) {
                if (drawerOpen && isActiveSession) {
                    delay(2_200L)
                    currentOnDrawerThumbStats(renderedThumbnailIds.toSet())
                }
            }

            var lastPromptSeq by remember { mutableLongStateOf(openLibraryPromptSeq.value) }
            LaunchedEffect(openLibraryPromptSeq) {
                openLibraryPromptSeq.collect { seq ->
                    if (seq > lastPromptSeq) {
                        lastPromptSeq = seq
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        if (isLandscape) {
                            setLandscapeDrawerSynced(true)
                        } else {
                            animatePortraitTo(PortraitDrawerDetent.PEEK)
                        }
                    }
                }
            }

            // System back priority chain (gated by isActiveSession so exiting route never captures back)
            BackHandler(enabled = isActiveSession) {
                when {
                    editingSlot != null -> editingSlot = null
                    activePopover == ActivePopover.MENU_BAR && !menuNavState.isAtRoot -> {
                        menuNavState = menuNavState.pop()
                    }
                    activePopover != ActivePopover.NONE -> {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                    }
                    isLandscape && landscapeSearchExpanded -> {
                        landscapeSearchExpanded = false
                        searchQuery = ""
                    }
                    drawerOpen -> {
                        if (isLandscape) {
                            setLandscapeDrawerSynced(false)
                        } else {
                            animatePortraitTo(PortraitDrawerDetent.CLOSED)
                        }
                    }
                    keyboardVisible -> {
                        blurHideJobHolder[0]?.cancel()
                        autoKbMachine.noteManualKeyboardDismiss(sessionState.textInputState, System.currentTimeMillis())
                        keyboardVisible = false
                        latchedModifiers = emptySet()
                        onLeaveTextInput()
                    }
                    else -> performDisconnect()
                }
            }

            // Orientation & system bars policy (allow sensor rotation throughout session; hide bars in landscape)
            SessionSystemChrome(
                inSession = true,
                isLandscape = isLandscape,
                desktopMode = sessionState.activeDesktopMode,
            )

            // Side cutout / dynamic island equivalent geometry
            val shortcutGeometry = rememberSideShortcutGeometry(screenW = screenW, screenH = screenH)
            val safeRightInset = with(density) { cutoutRightPx.toDp() }
            val railEndMargin = shortcutGeometry?.trailingRailEndMargin(safeRightInset)
                ?: maxOf(10.dp, safeRightInset + 4.dp)
            val railSize = if (isTablet) 48.dp else 44.dp
            val rightRailClearance = railEndMargin + railSize + 10.dp

            // Non-recomposing progress lambdas evaluated ONLY in layer/draw phase
            val portraitPeekProgress: () -> Float = {
                if (peekTopY > 1f) ((peekTopY - drawerTranslationY.value) / peekTopY).coerceIn(0f, 1f) else 0f
            }
            val portraitOpenFactor: () -> Float = {
                if (closedTopY > 1f) ((closedTopY - drawerTranslationY.value) / closedTopY).coerceIn(0f, 1f) else 0f
            }
            val drawerCoversBackdrop by remember(isLandscape, peekTopY, closedTopY) {
                derivedStateOf {
                    val coverage = if (isLandscape) {
                        landscapeBackdropProgress.value
                    } else {
                        ((closedTopY - drawerTranslationY.value) / closedTopY.coerceAtLeast(1f)).coerceIn(0f, 1f)
                    }
                    coverage > 0.85f
                }
            }
            val effectiveBlurEnabled = useRealtimeBlur && !drawerCoversBackdrop

            val targetVideoAlpha = if (!isLandscape && portraitDetent == PortraitDrawerDetent.FULL_SCREEN_ENTRY) 0f else 1f
            val videoAlphaState = animateFloatAsState(
                targetValue = targetVideoAlpha,
                animationSpec = VeilMotion.dismissSpring,
                label = "videoAlpha",
            )

            // Compute rendered remote frame rectangle obeying `settings.videoScaleMode` (`ASPECT_FIT` / `ASPECT_FILL`)
            val fittedVideoRect = SessionViewportGeometry.computeVideoRect(
                viewport = usableViewport,
                videoWidthPx = videoWidth,
                videoHeightPx = videoHeight,
                scaleMode = settings.videoScaleMode,
            )
            val fittedSize = Size(fittedVideoRect.width, fittedVideoRect.height)
            val fittedOrigin = Offset(fittedVideoRect.left, fittedVideoRect.top)
            val fittedWidthDp = with(density) { fittedSize.width.toDp() }
            val fittedHeightDp = with(density) { fittedSize.height.toDp() }
            val viewportWidthDp = with(density) { usableViewport.widthPx.toDp() }
            val viewportHeightDp = with(density) { usableViewport.heightPx.toDp() }

            // Keyboard focus avoidance offset — deferred into graphicsLayer / drawBehind!
            val breathingGapPx = with(density) { (if (isLandscape && screenH <= 450.dp) 10.dp else 18.dp).toPx() }
            val imeKbHeightPx = imeBottomPx.toFloat() + if (keyboardVisible) with(density) { 46.dp.toPx() } else 0f
            val imeTargetRect = if (imeKbHeightPx > 0f && localViewportZoomEnabled) {
                viewportZoom.currentActiveRect(fittedVideoRect, 0f)
            } else {
                fittedVideoRect
            }
            val imeAvoidY = computeKeyboardAvoidanceOffsetPx(
                keyboardHeightPx = imeKbHeightPx,
                viewportHeightPx = screenHPx,
                breathingGapPx = breathingGapPx,
                textInputState = sessionState.textInputState,
                recentTapNormalizedY = recentTapNormY,
                recentTapAgeMs = System.currentTimeMillis() - recentTapAtMs,
                videoTopPx = imeTargetRect.top,
                videoHeightPx = imeTargetRect.height,
            )
            val animatedImeOffsetYState = animateFloatAsState(
                targetValue = imeAvoidY,
                animationSpec = VeilMotion.controlPixelSpring,
                label = "imeAvoidY",
            )
            val imeOffsetProvider: () -> Float = { animatedImeOffsetYState.value }
            val activeVideoRectProvider: () -> VideoRectPx = {
                if (localViewportZoomEnabled) {
                    viewportZoom.currentActiveRect(fittedVideoRect, imeOffsetProvider())
                } else {
                    VideoRectPx(
                        left = fittedOrigin.x,
                        top = fittedOrigin.y + imeOffsetProvider(),
                        width = fittedSize.width,
                        height = fittedSize.height,
                    )
                }
            }

            val showReconnectingCard = isActiveSession && (
                sessionState.connectionState == ConnectionState.Reconnecting ||
                    sessionState.connectionState is ConnectionState.Failed
                )
            val anyInputBlockingOverlay = drawerOpen || portraitGrabberDragging ||
                activePopover != ActivePopover.NONE || editingSlot != null || showReconnectingCard

            // Sync system-back / swipe-down IME dismissal cleanly into AutoKeyboardFocusStateMachine.
            LaunchedEffect(imeBottomPx) {
                if (prevImeBottomPx > 0 && imeBottomPx == 0 && keyboardVisible) {
                    Log.d("VeilAutoKb", "system IME dismissed -> syncing keyboardVisible=false")
                    blurHideJobHolder[0]?.cancel()
                    autoKbMachine.noteManualKeyboardDismiss(sessionState.textInputState, System.currentTimeMillis())
                    keyboardVisible = false
                    latchedModifiers = emptySet()
                    onLeaveTextInput()
                }
                prevImeBottomPx = imeBottomPx
            }

            // Never let keyboardVisible stay stuck true when IME fails to open, hiding the bottom bar without an IME.
            LaunchedEffect(keyboardVisible, imeBottomPx, hardwareKeyboardAttached, editingSlot) {
                if (SessionDockKeyboardPolicy.shouldAwaitImeAttachment(
                        keyboardVisible = keyboardVisible,
                        imeBottomPx = imeBottomPx,
                        hardwareKeyboardAttached = hardwareKeyboardAttached,
                        editingShortcutSlot = editingSlot != null,
                    )
                ) {
                    delay(SessionDockKeyboardPolicy.IME_ATTACH_RECOVERY_TIMEOUT_MS)
                    if (SessionDockKeyboardPolicy.shouldAwaitImeAttachment(
                            keyboardVisible = keyboardVisible,
                            imeBottomPx = imeBottomPx,
                            hardwareKeyboardAttached = hardwareKeyboardAttached,
                            editingShortcutSlot = editingSlot != null,
                        )
                    ) {
                        Log.d("VeilAutoKb", "IME failed to attach within timeout -> resetting keyboardVisible=false")
                        blurHideJobHolder[0]?.cancel()
                        keyboardVisible = false
                        latchedModifiers = emptySet()
                    }
                }
            }

            LaunchedEffect(isActiveSession, drawerOpen, portraitGrabberDragging, showReconnectingCard, editingSlot) {
                if (SessionDockKeyboardPolicy.shouldDismissKeyboardForOverlay(
                        isActiveSession = isActiveSession,
                        drawerOpen = drawerOpen,
                        portraitGrabberDragging = portraitGrabberDragging,
                        showReconnectingCard = showReconnectingCard,
                        editingShortcutSlot = editingSlot != null,
                    ) && keyboardVisible
                ) {
                    blurHideJobHolder[0]?.cancel()
                    keyboardVisible = false
                    latchedModifiers = emptySet()
                    if (isActiveSession && editingSlot == null) {
                        onLeaveTextInput()
                    }
                }
            }

            LaunchedEffect(settings.autoShowKeyboardOnTextInput) {
                autoKbMachine.noteAutoShowSettingChanged(settings.autoShowKeyboardOnTextInput)
                if (!settings.autoShowKeyboardOnTextInput) {
                    blurHideJobHolder[0]?.cancel()
                }
            }

            LaunchedEffect(isActiveSession, sessionState.connectionEpoch) {
                if (!isActiveSession) {
                    blurHideJobHolder[0]?.cancel()
                    keyboardVisible = false
                    latchedModifiers = emptySet()
                    autoKbMachine.reset()
                }
            }

            // Auto show/hide keyboard following remote Mac text focus (`autoShowKeyboardOnTextInput`)
            LaunchedEffect(
                sessionState.textInputEventSequence,
                settings.autoShowKeyboardOnTextInput,
                anyInputBlockingOverlay,
                isActiveSession,
                hardwareKeyboardAttached,
            ) {
                if (!isActiveSession) return@LaunchedEffect
                if (anyInputBlockingOverlay) {
                    blurHideJobHolder[0]?.cancel()
                    autoKbMachine.noteOverlayOrLockBlocked()
                    return@LaunchedEffect
                }
                val decision = autoKbMachine.evaluateTextInputEvent(
                    sequence = sessionState.textInputEventSequence,
                    kind = sessionState.lastTextInputEventKind,
                    textInputState = sessionState.textInputState,
                    keyboardVisible = keyboardVisible,
                    autoShowEnabled = settings.autoShowKeyboardOnTextInput,
                    blockedByOverlayOrLock = false,
                    hardwareKeyboardAttached = hardwareKeyboardAttached,
                    nowMs = System.currentTimeMillis(),
                )
                if (sessionState.textInputEventSequence > 0L) {
                    Log.d(
                        "VeilAutoKb",
                        "seq=${sessionState.textInputEventSequence} kind=${sessionState.lastTextInputEventKind} focused=${sessionState.textInputState != null} action=${decision.action} skip=${decision.reason}",
                    )
                }
                when (decision.action) {
                    AutoKeyboardFocusStateMachine.Action.SHOW -> {
                        blurHideJobHolder[0]?.cancel()
                        keyboardVisible = true
                    }
                    AutoKeyboardFocusStateMachine.Action.CANCEL_SCHEDULED_HIDE -> {
                        blurHideJobHolder[0]?.cancel()
                    }
                    AutoKeyboardFocusStateMachine.Action.SCHEDULE_HIDE -> {
                        blurHideJobHolder[0]?.cancel()
                        blurHideJobHolder[0] = scope.launch {
                            delay(autoKbMachine.blurDebounceMs)
                            val shouldHide = autoKbMachine.commitScheduledBlurHide(
                                textInputState = sessionState.textInputState,
                                keyboardVisible = keyboardVisible,
                                autoShowEnabled = settings.autoShowKeyboardOnTextInput,
                            )
                            if (shouldHide) {
                                Log.d("VeilAutoKb", "blur debounce elapsed -> hiding IME")
                                keyboardVisible = false
                                latchedModifiers = emptySet()
                            }
                        }
                    }
                    AutoKeyboardFocusStateMachine.Action.NONE -> Unit
                }
            }

            // 1) Video Container wrapped PERMANENTLY in hazeSource (clipped to usableViewport so ASPECT_FILL stays clean)
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .hazeSource(state = hazeState)
                    .graphicsLayer {
                        val lsP = landscapeBackdropProgress.value.coerceIn(0f, 1.04f)
                        val pFactor = portraitOpenFactor()
                        val pProgress = portraitPeekProgress()
                        val isFullEntry = !isLandscape && portraitDetent == PortraitDrawerDetent.FULL_SCREEN_ENTRY

                        val vScale = when {
                            isLandscape -> (1f - 0.06f * lsP).coerceIn(0.92f, 1f)
                            isFullEntry -> 1f
                            pFactor > 0.01f -> (1f - 0.06f * (pFactor.coerceAtMost(0.55f) / 0.55f) - 0.06f * pProgress).coerceIn(0.88f, 1f)
                            else -> 1f
                        }
                        val vRadiusDp = when {
                            isLandscape -> (18f * lsP).coerceAtLeast(0f)
                            isFullEntry -> 0f
                            pFactor > 0.01f -> 20f * pFactor
                            else -> 0f
                        }
                        scaleX = vScale
                        scaleY = vScale
                        translationX = if (isLandscape) (-8f * lsP).dp.toPx() else 0f
                        translationY = animatedImeOffsetYState.value
                        alpha = videoAlphaState.value
                        clip = vRadiusDp > 0.5f
                        shape = RoundedCornerShape(vRadiusDp.dp)
                    },
            ) {
                Box(
                    modifier = Modifier
                        .offset { IntOffset(usableViewport.leftPx.roundToInt(), usableViewport.topPx.roundToInt()) }
                        .size(width = viewportWidthDp, height = viewportHeightDp)
                        .clipToBounds(),
                    contentAlignment = Alignment.Center,
                ) {
                    val surfaceModifier = Modifier
                        .requiredSize(width = fittedWidthDp, height = fittedHeightDp)
                if (!isActiveSession) {
                    val frozenBitmap = remember(disconnectFrozenFrame) { disconnectFrozenFrame?.asImageBitmap() }
                    if (frozenBitmap != null) {
                        Image(
                            bitmap = frozenBitmap,
                            contentDescription = null,
                            contentScale = ContentScale.Crop,
                            modifier = surfaceModifier,
                        )
                    }
                } else {
                    if (!hasRenderedFirstFrame && initialHostPreview != null) {
                        val previewBitmap = remember(initialHostPreview) { initialHostPreview.asImageBitmap() }
                        Image(
                            bitmap = previewBitmap,
                            contentDescription = null,
                            contentScale = ContentScale.Crop,
                            modifier = surfaceModifier,
                        )
                    }
                    if (settings.useSurfaceViewFallback) {
                        AndroidExternalSurface(modifier = surfaceModifier) {
                            onSurface { surface, width, height ->
                                currentOnSurfaceCreated(surface, width, height)
                                surface.onChanged { w, h -> currentOnSurfaceChanged(this, w, h) }
                                surface.onDestroyed { currentOnSurfaceDestroyed() }
                            }
                        }
                    } else {
                        AndroidView(
                            modifier = surfaceModifier.graphicsLayer {
                                if (localViewportZoomEnabled) {
                                    scaleX = viewportZoom.scale
                                    scaleY = viewportZoom.scale
                                    translationX = viewportZoom.panX
                                    translationY = viewportZoom.panY
                                } else {
                                    scaleX = 1f
                                    scaleY = 1f
                                    translationX = 0f
                                    translationY = 0f
                                }
                            },
                            factory = { ctx ->
                                TextureView(ctx).apply {
                                    isOpaque = true
                                    surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                                        override fun onSurfaceTextureAvailable(
                                            surfaceTexture: SurfaceTexture,
                                            width: Int,
                                            height: Int,
                                        ) {
                                            createdSurface?.release()
                                            val surf = Surface(surfaceTexture)
                                            createdSurface = surf
                                            currentOnSurfaceCreated(surf, width, height)
                                        }

                                        override fun onSurfaceTextureSizeChanged(
                                            surfaceTexture: SurfaceTexture,
                                            width: Int,
                                            height: Int,
                                        ) {
                                            val surf = createdSurface ?: Surface(surfaceTexture).also { createdSurface = it }
                                            currentOnSurfaceChanged(surf, width, height)
                                        }

                                        override fun onSurfaceTextureDestroyed(surfaceTexture: SurfaceTexture): Boolean {
                                            currentOnSurfaceDestroyed()
                                            createdSurface?.release()
                                            createdSurface = null
                                            return true
                                        }

                                        override fun onSurfaceTextureUpdated(surfaceTexture: SurfaceTexture) = Unit
                                    }
                                    textureViewRef = this
                                }
                            },
                            update = { view ->
                                if (textureViewRef !== view) textureViewRef = view
                            },
                        )
                    }
                }
                }

                // Zero-recomposition dim overlay drawn strictly in draw phase
                Spacer(
                    modifier = Modifier
                        .fillMaxSize()
                        .drawBehind {
                            val dimAlpha = when {
                                isLandscape -> (0.18f * landscapeBackdropProgress.value.coerceIn(0f, 1f))
                                portraitDetent == PortraitDrawerDetent.FULL_SCREEN_ENTRY -> 0f
                                else -> {
                                    val pFactor = portraitOpenFactor()
                                    if (pFactor > 0.01f) {
                                        (0.22f * (pFactor / 0.55f).coerceAtMost(1f) + 0.20f * portraitPeekProgress()).coerceIn(0f, 0.42f)
                                    } else 0f
                                }
                            }
                            if (dimAlpha > 0.005f) {
                                drawRect(Color.Black.copy(alpha = dimAlpha))
                            }
                        },
                )
            }

            // 2) Input Canvas (Trackpad / Touchscreen — pointerInput(Unit) preserved intact!)
            SessionInputCanvas(
                inputMode = resolvedInputMode,
                trackpadSensitivity = settings.trackpadSensitivity,
                naturalScrolling = settings.isNaturalScrollingEnabled,
                videoSize = fittedSize,
                videoOrigin = fittedOrigin,
                imeOffsetYProvider = imeOffsetProvider,
                activeVideoRectProvider = activeVideoRectProvider,
                localViewportZoomEnabled = localViewportZoomEnabled,
                isViewportZoomedProvider = { localViewportZoomEnabled && viewportZoom.isZoomed },
                onLocalZoomPinch = { prevCent, newCent, scaleFactor ->
                    viewportZoom.applyPinchAndPan(
                        baseRect = fittedVideoRect,
                        viewport = usableViewport,
                        prevCentroid = prevCent,
                        newCentroid = newCent,
                        scaleFactor = scaleFactor,
                        imeOffsetY = imeOffsetProvider(),
                    )
                },
                onLocalZoomPan = { dx, dy ->
                    viewportZoom.applyPan(
                        baseRect = fittedVideoRect,
                        viewport = usableViewport,
                        deltaX = dx,
                        deltaY = dy,
                    )
                },
                onLocalZoomGestureEnd = {
                    viewportZoom.onGestureEnd(scope)
                },
                onTrackpadCursorUpdated = { norm ->
                    viewportZoom.applyTrackpadEdgeFollow(
                        baseRect = fittedVideoRect,
                        viewport = usableViewport,
                        cursorNorm = norm,
                        imeOffsetY = imeOffsetProvider(),
                    )
                },
                blocked = anyInputBlockingOverlay || !isActiveSession || sharedScope?.isTransitionActive == true,
                cursorPositionState = cursorPositionState,
                cursorVisibleState = cursorVisibleState,
                trackpadEngine = trackpadEngine,
                touchscreenEngine = touchscreenEngine,
                onSendInput = onSendInput,
                onSendDelayedPointerRelease = onSendDelayedPointerRelease,
                onSendKeyCombo = onSendKeyCombo,
                onRecentTap = { pt ->
                    recentTapNormY = pt.y
                    recentTapAtMs = System.currentTimeMillis()
                    autoKbMachine.noteUserCanvasTap()
                },
                onClickFeedback = { nx, ny, kind ->
                    clickFeedbackState.emit(nx, ny, kind)
                },
                modifier = Modifier.fillMaxSize(),
            )

            // 2.5) Zero-recomposition touchscreen / trackpad click dot feedback overlay
            if (!drawerOpen) {
                ClickFeedbackOverlay(
                    state = clickFeedbackState,
                    videoRect = fittedSize,
                    videoOrigin = fittedOrigin,
                    imeOffsetYProvider = imeOffsetProvider,
                    activeVideoRectProvider = activeVideoRectProvider,
                    modifier = Modifier.fillMaxSize(),
                )
            }

            // 3) 120Hz Zero-Recomposition Vector Mac Cursor (isolated cursorShapeFlow!)
            if (!drawerOpen) {
                MacCursorOverlay(
                    normalizedPosition = cursorPositionState,
                    visible = cursorVisibleState,
                    cursorShapeFlow = cursorShapeFlow,
                    videoRect = fittedSize,
                    videoOrigin = fittedOrigin,
                    imeOffsetYProvider = imeOffsetProvider,
                    activeVideoRectProvider = activeVideoRectProvider,
                )
            }

            // 4) Hidden IME Keyboard Bridge
            HiddenKeyboardBridge(
                active = keyboardVisible && editingSlot == null,
                onCommitText = { text ->
                    if (latchedModifiers.isNotEmpty() && text.length == 1) {
                        val ch = text[0].lowercaseChar().code.toUInt()
                        onSendKeyCombo(latchedModifiers.toList(), ch)
                        latchedModifiers = emptySet()
                    } else {
                        onSendText(text)
                    }
                },
                onSendKey = { key ->
                    if (latchedModifiers.isNotEmpty()) {
                        onSendKeyCombo(latchedModifiers.toList(), key)
                        latchedModifiers = emptySet()
                    } else {
                        onSendKeyCombo(emptyList(), key)
                    }
                },
            )

            // 5) First-frame loading veil & Anti-flicker Resize/Window-Switch Mask (pure spring!)
            val showFirstFrameVeil = isActiveSession && !hasRenderedFirstFrame && !drawerOpen
            val allowMask = (isActiveSession && maskVisible && !isDraggingDrawer && !isDraggingLandscapeDrawer && !drawerOpen && System.currentTimeMillis() > suppressMaskUntilMs) || showFirstFrameVeil
            AnimatedVisibility(
                visible = allowMask,
                enter = fadeIn(VeilMotion.controlSpring),
                exit = fadeOut(VeilMotion.dismissSpring),
            ) {
                val activeAppPath = sessionState.activeWindow?.appPath
                val activeIcon = rememberCachedImageBitmap(
                    key = activeAppPath,
                    assetVersionFlow = assetVersionFlow,
                    keepObservingAfterHit = false,
                    lookup = { activeAppPath?.let(iconForPath) },
                )
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(VeilColors.MaskBackdrop),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        if (activeIcon != null) {
                            Image(
                                bitmap = activeIcon,
                                contentDescription = null,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier
                                    .size(56.dp)
                                    .clip(RoundedCornerShape(13.5.dp))
                                    .graphicsLayer { alpha = 0.88f },
                            )
                        } else {
                            Icon(
                                imageVector = Icons.Rounded.DesktopMac,
                                contentDescription = null,
                                tint = VeilColors.PrimaryTitle.copy(alpha = 0.88f),
                                modifier = Modifier.size(48.dp),
                            )
                        }
                        if (showFirstFrameVeil) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(18.dp),
                                strokeWidth = 2.dp,
                                color = VeilColors.PrimaryTitle.copy(alpha = 0.72f),
                            )
                            Text(
                                text = "正在接收画面…",
                                color = VeilColors.SecondaryText,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                            )
                        }
                    }
                }
            }

            // 7) Side Cutout / Dynamic Island Equivalent Shortcut Slots (compact landscape phone)
            if (shortcutGeometry != null && isLandscape) {
                SideShortcutSlotsOverlay(
                    geometry = shortcutGeometry,
                    config = shortcutConfig,
                    muteHostAudio = sessionState.muteHostAudio,
                    hazeState = hazeState,
                    blurEnabled = false,
                    hiddenForDrawer = drawerOpen,
                    onExecute = onExecuteShortcut,
                    onUpdateConfig = onUpdateShortcutConfig,
                    onOpenCustomEditor = { slot -> editingSlot = slot },
                )
            }

            // 8) App Library Drawer (`.trailing` 3-col landscape / `.bottom` portrait with sharedBounds!)
            if (isLandscape) {
                val leftExpose = when {
                    isTablet -> 36.dp
                    shortcutGeometry?.isTrailing == true -> 94.dp
                    else -> 112.dp
                }
                val drawerWidthDp = (screenW - leftExpose).coerceAtLeast(240.dp)
                val drawerWidthPx = with(density) { drawerWidthDp.toPx().coerceAtLeast(1f) }

                if (landscapeDrawerOpen) {
                    Box(
                        modifier = Modifier
                            .align(Alignment.CenterStart)
                            .width(leftExpose)
                            .fillMaxSize()
                            .clickable(
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null,
                            ) { setLandscapeDrawerSynced(false) },
                    )
                }

                AnimatedVisibility(
                    visible = landscapeDrawerOpen,
                    enter = fadeIn(VeilMotion.interactiveSpring),
                    exit = fadeOut(VeilMotion.dismissSpring),
                    modifier = Modifier
                        .align(Alignment.CenterEnd)
                        .width(drawerWidthDp),
                ) {
                    val sharedDrawerMod = if (!landscapeSwipeDismissing && sharedScope != null) {
                        with(sharedScope) {
                            Modifier.sharedBounds(
                                sharedContentState = rememberSharedContentState("landscape_app_library"),
                                animatedVisibilityScope = this@AnimatedVisibility,
                                boundsTransform = { _, _ -> VeilMotion.sharedElementSpring },
                                resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                                    contentScale = ContentScale.Crop,
                                    alignment = Alignment.CenterEnd,
                                ),
                                clipInOverlayDuringTransition = OverlayClip(
                                    RoundedCornerShape(topStart = 24.dp, bottomStart = 24.dp),
                                ),
                                zIndexInOverlay = 1f,
                            )
                        }
                    } else Modifier

                    LandscapeAppLibraryDrawer(
                        launcher = sessionState.launcher,
                        activeWindowId = sessionState.activeWindow?.id,
                        isTablet = isTablet,
                        rightRailClearance = rightRailClearance,
                        dockMenu = sessionState.dockMenu,
                        searchExpanded = landscapeSearchExpanded,
                        searchQuery = searchQuery,
                        focusSearchTrigger = focusSearchTrigger,
                        assetVersionFlow = assetVersionFlow,
                        isFetchingThumbnailsFlow = isFetchingThumbnailsFlow,
                        onSearchQueryChange = { searchQuery = it },
                        thumbnailForWindow = thumbnailForWindow,
                        isThumbnailRejected = isThumbnailRejected,
                        iconForPath = iconForPath,
                        onRenderedThumbnailChanged = onRenderedThumbnailChanged,
                        onSelectWindow = { win ->
                            blurHideJobHolder[0]?.cancel()
                            keyboardVisible = false
                            latchedModifiers = emptySet()
                            setLandscapeDrawerSynced(false)
                            onSelectWindow(win)
                        },
                        onCloseWindow = onCloseWindow,
                        onOpenApp = { path ->
                            blurHideJobHolder[0]?.cancel()
                            keyboardVisible = false
                            latchedModifiers = emptySet()
                            setLandscapeDrawerSynced(false)
                            onOpenApp(path)
                        },
                        onLongPressDock = onLongPressDock,
                        onPressDockMenuItem = onPressDockMenuItem,
                        onDismissDockMenu = onDismissDockMenu,
                        onDragStartX = {
                            isDraggingLandscapeDrawer = true
                            rawLandscapeDragX = landscapeDragOffsetX.value
                            scope.launch {
                                landscapeDragOffsetX.stop()
                                landscapeBackdropProgress.stop()
                            }
                        },
                        onDragDeltaX = { deltaPx ->
                            rawLandscapeDragX += deltaPx
                            val mapped = if (rawLandscapeDragX < 0f) {
                                VeilSpringPhysics.rubberBand(rawLandscapeDragX, drawerWidthPx)
                            } else {
                                rawLandscapeDragX.coerceAtMost(drawerWidthPx)
                            }
                            scope.launch {
                                landscapeDragOffsetX.snapTo(mapped)
                                landscapeBackdropProgress.snapTo((1f - mapped / drawerWidthPx).coerceIn(0f, 1.04f))
                            }
                        },
                        onDragEndX = { velocityPxPerSec ->
                            isDraggingLandscapeDrawer = false
                            val currentOffset = landscapeDragOffsetX.value
                            rawLandscapeDragX = 0f
                            val dismissVel = with(density) { 800.dp.toPx() }
                            val rejectVel = with(density) { -450.dp.toPx() }
                            val keepOpen = VeilSpringPhysics.settleLandscapeDrawerOpen(
                                currentOffsetX = currentOffset,
                                velocityXPxPerSec = velocityPxPerSec,
                                drawerWidthPx = drawerWidthPx,
                                dismissVelocityThresholdPx = dismissVel,
                                rejectVelocityThresholdPx = rejectVel,
                            )
                            if (keepOpen) {
                                scope.launch {
                                    landscapeDragOffsetX.animateTo(
                                        targetValue = 0f,
                                        animationSpec = if (currentOffset < 0f) {
                                            VeilMotion.rubberReturnSpring
                                        } else {
                                            VeilMotion.interactivePixelSpring
                                        },
                                        initialVelocity = velocityPxPerSec,
                                    )
                                }
                                scope.launch {
                                    landscapeBackdropProgress.animateTo(1f, VeilMotion.interactiveSpring)
                                }
                            } else {
                                landscapeSwipeDismissing = true
                                scope.launch {
                                    launch {
                                        landscapeBackdropProgress.animateTo(0f, VeilMotion.dismissSpring)
                                    }
                                    landscapeDragOffsetX.animateTo(
                                        targetValue = drawerWidthPx,
                                        animationSpec = VeilMotion.dismissPixelSpring,
                                        initialVelocity = velocityPxPerSec.coerceAtLeast(0f),
                                    )
                                    setLandscapeDrawerSynced(false, swipeDismiss = true)
                                    // Keep landscapeSwipeDismissing = true until next tap-open so exit AnimatedVisibility
                                    // never re-enables sharedBounds mid-exit and stretches the rail icon.
                                    landscapeDragOffsetX.snapTo(0f)
                                }
                            }
                        },
                        modifier = sharedDrawerMod
                            .graphicsLayer { translationX = landscapeDragOffsetX.value },
                    )
                }
            } else {
                // Keep PortraitAppLibraryDrawer permanently mounted (warm) while closed so upward
                // grabber drags track 1:1 with zero cold-composition frame stall on the main thread.
                PortraitAppLibraryDrawer(
                    launcher = sessionState.launcher,
                    activeWindowId = sessionState.activeWindow?.id,
                    progressProvider = portraitPeekProgress,
                    fullScreenEntry = portraitDetent == PortraitDrawerDetent.FULL_SCREEN_ENTRY,
                    translationYProvider = { drawerTranslationY.value },
                    isDragging = isDraggingDrawer,
                    topSafeInsetDp = portraitDrawerTopSafeInsetDp,
                    dockMenu = sessionState.dockMenu,
                    searchQuery = searchQuery,
                    controlCenterOpen = activePopover == ActivePopover.CONTROL_CENTER,
                    hazeState = hazeState,
                    sharedTransitionScope = if (drawerOpen && !isLandscape) sharedScope else null,
                    assetVersionFlow = if (portraitDrawerVisible) assetVersionFlow else null,
                    isFetchingThumbnailsFlow = isFetchingThumbnailsFlow,
                    onSearchQueryChange = { searchQuery = it },
                    thumbnailForWindow = thumbnailForWindow,
                    isThumbnailRejected = isThumbnailRejected,
                    iconForPath = iconForPath,
                    onRenderedThumbnailChanged = onRenderedThumbnailChanged,
                    onSelectWindow = { win ->
                        blurHideJobHolder[0]?.cancel()
                        keyboardVisible = false
                        latchedModifiers = emptySet()
                        animatePortraitTo(PortraitDrawerDetent.CLOSED)
                        onSelectWindow(win)
                    },
                    onCloseWindow = onCloseWindow,
                    onOpenApp = { path ->
                        blurHideJobHolder[0]?.cancel()
                        keyboardVisible = false
                        latchedModifiers = emptySet()
                        animatePortraitTo(PortraitDrawerDetent.CLOSED)
                        onOpenApp(path)
                    },
                    onLongPressDock = onLongPressDock,
                    onPressDockMenuItem = onPressDockMenuItem,
                    onDismissDockMenu = onDismissDockMenu,
                    onToggleControlCenter = {
                        controlCenterSwipeDismissing = false
                        controlCenterDismissProgress.floatValue = 0f
                        activePopover = if (activePopover == ActivePopover.CONTROL_CENTER) {
                            ActivePopover.NONE
                        } else {
                            ActivePopover.CONTROL_CENTER
                        }
                    },
                    onToggleDetent = {
                        animatePortraitTo(
                            if (portraitDetent == PortraitDrawerDetent.LARGE) {
                                PortraitDrawerDetent.PEEK
                            } else {
                                PortraitDrawerDetent.LARGE
                            },
                        )
                    },
                    onDragStart = {
                        isDraggingDrawer = true
                        rawPortraitDragY = drawerTranslationY.value
                        scope.launch(start = CoroutineStart.UNDISPATCHED) { drawerTranslationY.stop() }
                    },
                    onDragDelta = { delta ->
                        rawPortraitDragY += delta
                        val mapped = if (rawPortraitDragY < 0f) {
                            VeilSpringPhysics.rubberBand(rawPortraitDragY, screenHPx)
                        } else {
                            rawPortraitDragY.coerceAtMost(closedTopY)
                        }
                        scope.launch(start = CoroutineStart.UNDISPATCHED) { drawerTranslationY.snapTo(mapped) }
                    },
                    onDragEnd = { velocityPxPerSec ->
                        isDraggingDrawer = false
                        val currentY = drawerTranslationY.value
                        rawPortraitDragY = 0f
                        val dismissVel = with(density) { 800.dp.toPx() }
                        val rejectVel = with(density) { -450.dp.toPx() }
                        val next = VeilSpringPhysics.settlePortraitDrawerDetent(
                            currentY = currentY,
                            velocityYPxPerSec = velocityPxPerSec,
                            peekTopY = peekTopY,
                            closedTopY = closedTopY,
                            dismissVelocityThresholdPx = dismissVel,
                            rejectVelocityThresholdPx = rejectVel,
                        )
                        animatePortraitTo(
                            target = next,
                            initialVelocity = velocityPxPerSec,
                            swipeDismiss = next == PortraitDrawerDetent.CLOSED,
                        )
                    },
                    modifier = Modifier
                        .fillMaxSize()
                        .graphicsLayer { alpha = if (portraitDrawerVisible) 1f else 0f },
                )
            }

            // 8.5) Scrim dismissing active popover — placed ABOVE AppLibraryDrawer so tapping outside closes CC over the drawer!
            if (activePopover != ActivePopover.NONE) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .drawBehind {
                            if (activePopover == ActivePopover.CONTROL_CENTER) {
                                val fade = (1f - controlCenterDismissProgress.floatValue).coerceIn(0f, 1f)
                                drawRect(Color.Black.copy(alpha = 0.16f * fade))
                            }
                        }
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null,
                        ) {
                            controlCenterSwipeDismissing = false
                            activePopover = ActivePopover.NONE
                        },
                )
            }

            // 9) Active Mutually Exclusive Popovers (`ControlCenter` with sharedBounds + drag / `MenuBar` / `TouchBar`)
            val popoverAlign = if (isLandscape) Alignment.CenterEnd else Alignment.BottomEnd
            val popoverModifier = if (isLandscape) {
                Modifier.padding(end = rightRailClearance)
            } else if (drawerOpen) {
                Modifier.padding(end = 16.dp, bottom = navBarBottomDp + 10.dp + 44.dp + 10.dp)
            } else {
                Modifier.padding(end = 16.dp, bottom = portraitDockBottomPad + 52.dp + 12.dp)
            }

            AnimatedVisibility(
                visible = activePopover == ActivePopover.CONTROL_CENTER,
                enter = fadeIn(VeilMotion.interactiveSpring),
                exit = fadeOut(VeilMotion.dismissSpring),
                modifier = Modifier.align(popoverAlign).then(popoverModifier),
            ) {
                val sharedCcMod = if (!controlCenterSwipeDismissing && sharedScope != null) {
                    with(sharedScope) {
                        Modifier.sharedBounds(
                            sharedContentState = rememberSharedContentState("control_center_panel"),
                            animatedVisibilityScope = this@AnimatedVisibility,
                            boundsTransform = { _, _ -> VeilMotion.sharedElementSpring },
                            resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                                contentScale = ContentScale.Crop,
                                alignment = if (isLandscape) Alignment.CenterEnd else Alignment.BottomEnd,
                            ),
                            clipInOverlayDuringTransition = OverlayClip(RoundedCornerShape(24.dp)),
                            zIndexInOverlay = 1f,
                        )
                    }
                } else Modifier

                ControlCenterPopover(
                    hazeState = hazeState,
                    blurEnabled = effectiveBlurEnabled && !drawerOpen,
                    audioEnabled = sessionState.audioEnabled,
                    autoShowKeyboard = settings.autoShowKeyboardOnTextInput,
                    supportsHiFiAudio = supportsHiFiAudio,
                    muteHostAudio = sessionState.muteHostAudio,
                    inputMode = resolvedInputMode,
                    supportsFullDesktop = supportsFullDesktop,
                    desktopMode = sessionState.activeDesktopMode,
                    carrier = sessionState.carrier,
                    routeSource = sessionState.routeSource,
                    rttMsFlow = rttMsFlow,
                    videoFpsFlow = videoFpsFlow,
                    audioTelemetryFlow = audioTelemetryFlow,
                    hostName = hostName,
                    maxHeight = screenH - (if (isLandscape) 24.dp else 132.dp),
                    isLandscape = isLandscape,
                    onDragDismissProgress = { p -> controlCenterDismissProgress.floatValue = p },
                    onSwipeDismiss = {
                        controlCenterSwipeDismissing = true
                        controlCenterDismissProgress.floatValue = 0f
                        activePopover = ActivePopover.NONE
                    },
                    onToggleAutoShowKeyboard = onToggleAutoShowKeyboard,
                    onToggleAudio = onToggleAudio,
                    onToggleInputMode = onToggleInputMode,
                    onCopyShortcut = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        onSendKeyCombo(listOf(X11Keysyms.COMMAND_LEFT), X11Keysyms.c)
                    },
                    onPasteShortcut = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        onSendKeyCombo(listOf(X11Keysyms.COMMAND_LEFT), X11Keysyms.v)
                    },
                    onSendLocalClipboard = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        clipboard.getText()?.text?.takeIf { it.isNotEmpty() }?.let(onSetClipboard)
                    },
                    onToggleKeyboard = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        blurHideJobHolder[0]?.cancel()
                        val nextVisible = !keyboardVisible
                        keyboardVisible = nextVisible
                        if (nextVisible) {
                            autoKbMachine.noteManualKeyboardShow(sessionState.textInputState)
                        } else {
                            autoKbMachine.noteManualKeyboardDismiss(sessionState.textInputState, System.currentTimeMillis())
                            latchedModifiers = emptySet()
                            onLeaveTextInput()
                        }
                    },
                    onToggleDesktopMode = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        onToggleDesktopMode()
                    },
                    onLockMac = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        onLockMac()
                    },
                    onRefreshFrame = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        onRefreshFrame()
                    },
                    onOpenSettings = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        onOpenSettings()
                    },
                    onToggleMuteHostAudio = onToggleMuteHostAudio,
                    onDisconnect = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        performDisconnect()
                    },
                    modifier = sharedCcMod,
                )
            }

            val menuTitles = sessionState.menuBar?.titles.orEmpty()
            val menuPopoverWidthDp = MenuBarPopoverLayout.totalPopoverWidthDp(
                isRegularWidth = isTablet,
                screenWidthDp = screenW.value,
                navState = menuNavState,
                titles = menuTitles,
                fetchedMenus = sessionState.fetchedMenus,
            )
            val portraitInnerWidthDp = (screenW.value - 32f).coerceAtLeast(180f)
            val leftCapsuleWidthDp = (portraitInnerWidthDp - 52f - 12f - if (hasTouchBar) 96f else 0f).coerceAtLeast(160f)
            val portraitMenuLeadingDp = MenuBarPopoverLayout.clampedLeadingOffsetDp(
                popoverWidthDp = menuPopoverWidthDp,
                anchorTrailingXDp = leftCapsuleWidthDp,
                containerInnerWidthDp = portraitInnerWidthDp,
            )
            val maxMenuHeightDp = if (isLandscape) {
                MenuBarPopoverLayout.maxHeightDp(screenH.value).coerceAtMost((screenH.value - 24f).coerceAtLeast(170f))
            } else {
                val maxVertical = (screenH.value - portraitDockBottomPad.value - 52f - 28f).coerceAtLeast(170f)
                minOf(MenuBarPopoverLayout.maxHeightDp(screenH.value), maxVertical)
            }

            AnimatedVisibility(
                visible = activePopover == ActivePopover.MENU_BAR,
                enter = fadeIn(VeilMotion.interactiveSpring) + scaleIn(
                    animationSpec = VeilMotion.interactiveSpring,
                    initialScale = 0.90f,
                    transformOrigin = if (isLandscape) TransformOrigin(1f, 0.2f) else TransformOrigin(0.85f, 1f),
                ),
                exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(
                    animationSpec = VeilMotion.dismissSpring,
                    targetScale = 0.92f,
                    transformOrigin = if (isLandscape) TransformOrigin(1f, 0.2f) else TransformOrigin(0.85f, 1f),
                ),
                modifier = Modifier
                    .align(if (isLandscape) Alignment.TopEnd else Alignment.BottomStart)
                    .then(
                        if (isLandscape) {
                            Modifier.padding(top = 16.dp, end = rightRailClearance)
                        } else {
                            Modifier.padding(
                                start = (16f + portraitMenuLeadingDp).dp,
                                bottom = portraitDockBottomPad + 52.dp + 8.dp,
                            )
                        },
                    ),
            ) {
                NativeMenuBarPopover(
                    menuBar = sessionState.menuBar,
                    fetchedMenus = sessionState.fetchedMenus,
                    loadingMenuIndices = sessionState.loadingMenuIndices,
                    menuError = sessionState.menuError,
                    navState = menuNavState,
                    isTablet = isTablet,
                    popoverWidth = menuPopoverWidthDp.dp,
                    maxHeight = maxMenuHeightDp.dp,
                    hazeState = hazeState,
                    blurEnabled = effectiveBlurEnabled && !drawerOpen,
                    onNavStateChange = { menuNavState = it },
                    onFetchMenu = onFetchMenu,
                    onPressItem = { pid, path ->
                        activePopover = ActivePopover.NONE
                        onPressMenuItem(pid, path)
                    },
                    onDismiss = { activePopover = ActivePopover.NONE },
                )
            }

            AnimatedVisibility(
                visible = activePopover == ActivePopover.TOUCH_BAR && sessionState.touchBar != null,
                enter = fadeIn(VeilMotion.interactiveSpring) + scaleIn(
                    animationSpec = VeilMotion.interactiveSpring,
                    initialScale = 0.90f,
                    transformOrigin = if (isLandscape) TransformOrigin(1f, 0.5f) else TransformOrigin(0.5f, 1f),
                ),
                exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(
                    animationSpec = VeilMotion.dismissSpring,
                    targetScale = 0.92f,
                    transformOrigin = if (isLandscape) TransformOrigin(1f, 0.5f) else TransformOrigin(0.5f, 1f),
                ),
                modifier = Modifier
                    .align(if (isLandscape) Alignment.CenterEnd else Alignment.BottomCenter)
                    .then(
                        if (isLandscape) Modifier.padding(end = rightRailClearance)
                        else Modifier.padding(bottom = portraitDockBottomPad + 52.dp + 12.dp),
                    ),
            ) {
                sessionState.touchBar?.let { (pid, items) ->
                    TouchBarPopover(
                        pid = pid,
                        items = items,
                        vertical = isLandscape,
                        hazeState = hazeState,
                        blurEnabled = effectiveBlurEnabled && !drawerOpen,
                        onPressButton = onPressTouchBarItem,
                        onChangeSlider = onSetTouchBarValue,
                    )
                }
            }

            // 10) Chrome Bars: UNIQUE Landscape Trailing Vertical Rail OR Portrait Bottom Bar
            if (!isActiveSession) {
                // Hide floating session chrome while shrinking back to the host card.
            } else if (isLandscape) {
                SessionLandscapeTrailingRail(
                    isTablet = isTablet,
                    drawerOpen = landscapeDrawerOpen,
                    hasTouchBar = hasTouchBar,
                    keyboardVisible = keyboardVisible,
                    controlCenterOpen = activePopover == ActivePopover.CONTROL_CENTER,
                    endMargin = railEndMargin,
                    hazeState = hazeState,
                    blurEnabled = false,
                    sharedTransitionScope = sharedScope,
                    onToggleLibrary = {
                        controlCenterSwipeDismissing = false
                        activePopover = ActivePopover.NONE
                        setLandscapeDrawerSynced(!landscapeDrawerOpen)
                    },
                    onOpenMenuBar = {
                        setLandscapeDrawerSynced(false)
                        controlCenterSwipeDismissing = false
                        onFetchMenuBar()
                        activePopover = ActivePopover.MENU_BAR
                    },
                    onToggleTouchBar = {
                        if (activePopover == ActivePopover.TOUCH_BAR) {
                            activePopover = ActivePopover.NONE
                        } else {
                            onFetchTouchBar()
                            activePopover = ActivePopover.TOUCH_BAR
                        }
                    },
                    onKeyboardOrSearch = {
                        if (landscapeDrawerOpen) {
                            landscapeSearchExpanded = true
                            focusSearchTrigger++
                        } else {
                            controlCenterSwipeDismissing = false
                            activePopover = ActivePopover.NONE
                            blurHideJobHolder[0]?.cancel()
                            val nextVisible = !keyboardVisible
                            keyboardVisible = nextVisible
                            if (nextVisible) {
                                autoKbMachine.noteManualKeyboardShow(sessionState.textInputState)
                            } else {
                                autoKbMachine.noteManualKeyboardDismiss(sessionState.textInputState, System.currentTimeMillis())
                                latchedModifiers = emptySet()
                                onLeaveTextInput()
                            }
                        }
                    },
                    onToggleControlCenter = {
                        controlCenterSwipeDismissing = false
                        controlCenterDismissProgress.floatValue = 0f
                        activePopover = if (activePopover == ActivePopover.CONTROL_CENTER) {
                            ActivePopover.NONE
                        } else {
                            ActivePopover.CONTROL_CENTER
                        }
                    },
                    modifier = Modifier.align(Alignment.CenterEnd),
                )
            } else {
                val showPortraitBar = SessionDockKeyboardPolicy.shouldShowPortraitBottomBar(
                    drawerOpen = drawerOpen,
                    portraitGrabberDragging = portraitGrabberDragging,
                    keyboardVisible = keyboardVisible,
                )
                AnimatedVisibility(
                    visible = showPortraitBar,
                    enter = fadeIn(VeilMotion.controlSpring),
                    exit = fadeOut(VeilMotion.dismissSpring),
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .padding(bottom = portraitDockBottomPad)
                        .graphicsLayer {
                            // Smoothly fade the bottom bar away while the drawer rises over it during grabber drag
                            alpha = if (portraitGrabberDragging) {
                                (1f - portraitOpenFactor() * 2.5f).coerceIn(0f, 1f)
                            } else 1f
                        },
                ) {
                    val activeWin = sessionState.activeWindow
                    val barAppName = activeWin?.appName
                        ?: sessionState.menuBar?.appName?.takeIf { it.isNotBlank() }
                        ?: if (sessionState.activeDesktopMode == DesktopMode.FULL_DESKTOP) {
                            hostName
                        } else {
                            sessionState.hostInfo?.computerName ?: hostName
                        }
                    SessionPortraitBottomBar(
                        appName = barAppName,
                        appIconKey = activeWin?.appPath,
                        assetVersionFlow = assetVersionFlow,
                        lookupAppIcon = { activeWin?.appPath?.let(iconForPath) },
                        hasTouchBar = hasTouchBar,
                        menuBarActive = activePopover == ActivePopover.MENU_BAR,
                        controlCenterOpen = activePopover == ActivePopover.CONTROL_CENTER,
                        drawerOpen = portraitDrawerVisible,
                        showGrabber = activePopover == ActivePopover.NONE,
                        hazeState = hazeState,
                        blurEnabled = false,
                        sharedTransitionScope = sharedScope,
                        onOpenLibrary = {
                            controlCenterSwipeDismissing = false
                            activePopover = ActivePopover.NONE
                            portraitGrabberDragging = false
                            portraitSwipeDismissing = false
                            animatePortraitTo(PortraitDrawerDetent.PEEK)
                        },
                        onToggleMenuBar = {
                            if (activePopover == ActivePopover.MENU_BAR) {
                                activePopover = ActivePopover.NONE
                            } else {
                                onFetchMenuBar()
                                activePopover = ActivePopover.MENU_BAR
                            }
                        },
                        onToggleTouchBar = {
                            if (activePopover == ActivePopover.TOUCH_BAR) {
                                activePopover = ActivePopover.NONE
                            } else {
                                onFetchTouchBar()
                                activePopover = ActivePopover.TOUCH_BAR
                            }
                        },
                        onToggleControlCenter = {
                            controlCenterSwipeDismissing = false
                            controlCenterDismissProgress.floatValue = 0f
                            activePopover = if (activePopover == ActivePopover.CONTROL_CENTER) {
                                ActivePopover.NONE
                            } else {
                                ActivePopover.CONTROL_CENTER
                            }
                        },
                        onGrabberDragStart = {
                            portraitGrabberSettlingClosed = false
                            portraitGrabberDragging = true
                            isDraggingDrawer = true
                            portraitSwipeDismissing = false
                            rawPortraitDragY = grabberDragStartTopY
                            scope.launch(start = CoroutineStart.UNDISPATCHED) {
                                drawerTranslationY.snapTo(grabberDragStartTopY)
                            }
                        },
                        onGrabberDragDelta = { delta ->
                            rawPortraitDragY += delta
                            val mapped = if (rawPortraitDragY < 0f) {
                                VeilSpringPhysics.rubberBand(rawPortraitDragY, screenHPx)
                            } else {
                                rawPortraitDragY.coerceAtMost(closedTopY)
                            }
                            scope.launch(start = CoroutineStart.UNDISPATCHED) {
                                drawerTranslationY.snapTo(mapped)
                            }
                        },
                        onGrabberDragEnd = { velocityPxPerSec ->
                            isDraggingDrawer = false
                            val currentY = drawerTranslationY.value
                            rawPortraitDragY = 0f
                            val next = VeilSpringPhysics.settlePortraitDrawerFromClosed(
                                currentY = currentY,
                                startY = grabberDragStartTopY,
                                velocityYPxPerSec = velocityPxPerSec,
                                peekTopY = peekTopY,
                                openDistanceThresholdPx = with(density) { 48.dp.toPx() },
                                openVelocityThresholdPx = with(density) { 420.dp.toPx() },
                                largeVelocityThresholdPx = with(density) { 1200.dp.toPx() },
                            )
                            if (next == PortraitDrawerDetent.CLOSED) {
                                portraitGrabberSettlingClosed = true
                                portraitGrabberDragging = false
                                scope.launch {
                                    try {
                                        drawerTranslationY.animateTo(
                                            targetValue = closedTopY,
                                            animationSpec = VeilMotion.dismissPixelSpring,
                                            initialVelocity = velocityPxPerSec.coerceAtLeast(0f),
                                        )
                                    } finally {
                                        portraitGrabberSettlingClosed = false
                                    }
                                }
                            } else {
                                portraitGrabberDragging = false
                                animatePortraitTo(
                                    target = next,
                                    initialVelocity = velocityPxPerSec,
                                    swipeDismiss = false,
                                )
                            }
                        },
                    )
                }
            }

            // 11) Dual Glass-Cluster Keyboard Accessory Bar
            if (keyboardVisible && editingSlot == null) {
                KeyboardAccessoryBar(
                    hazeState = hazeState,
                    blurEnabled = effectiveBlurEnabled && !drawerOpen,
                    latchedModifiers = latchedModifiers,
                    onToggleModifier = { mod ->
                        latchedModifiers = if (mod in latchedModifiers) latchedModifiers - mod else latchedModifiers + mod
                    },
                    onSendKey = { key ->
                        if (latchedModifiers.isNotEmpty()) {
                            onSendKeyCombo(latchedModifiers.toList(), key)
                            latchedModifiers = emptySet()
                        } else {
                            onSendKeyCombo(emptyList(), key)
                        }
                    },
                    onSendCombo = { mods, key ->
                        onSendKeyCombo(mods, key)
                        latchedModifiers = emptySet()
                    },
                    onPasteLocalClipboard = {
                        clipboard.getText()?.text?.takeIf { it.isNotEmpty() }?.let {
                            onSetClipboard(it)
                            onSendText(it)
                        }
                    },
                    onDismiss = {
                        blurHideJobHolder[0]?.cancel()
                        autoKbMachine.noteManualKeyboardDismiss(sessionState.textInputState, System.currentTimeMillis())
                        keyboardVisible = false
                        latchedModifiers = emptySet()
                        onLeaveTextInput()
                    },
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .padding(bottom = with(density) { imeBottomPx.toDp() } + 4.dp),
                )
            }

            // 12) Debug Overlays (touch-passthrough pills, zero interaction interference)
            if (isActiveSession && (settings.streamQualityHudEnabled || settings.showAudioDiagnosticsStrip)) {
                Column(
                    modifier = Modifier
                        .align(Alignment.TopCenter)
                        .padding(
                            top = if (isLandscape) 10.dp else with(density) { statusBarTopPx.toDp() } + 8.dp,
                        ),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    if (settings.streamQualityHudEnabled) {
                        StreamQualityHudPill(
                            rttMsFlow = rttMsFlow,
                            videoFpsFlow = videoFpsFlow,
                            videoTelemetry = videoTelemetry,
                        )
                    }
                    if (settings.showAudioDiagnosticsStrip) {
                        AudioDiagnosticsStripPill(audioTelemetryFlow = audioTelemetryFlow)
                    }
                }
            }

            // 12.5) Non-intrusive Full-Desktop Viewport Zoom Reset Pill (isolated read of viewportZoom.scale)
            AnimatedVisibility(
                visible = isActiveSession && isViewportZoomed && !drawerOpen && activePopover == ActivePopover.NONE && !keyboardVisible,
                enter = fadeIn(VeilMotion.controlSpring) + scaleIn(VeilMotion.controlSpring, 0.88f),
                exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.88f),
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(
                        top = if (isLandscape) 12.dp else with(density) { statusBarTopPx.toDp() } + 10.dp,
                        end = if (isLandscape) rightRailClearance else 14.dp,
                    ),
            ) {
                ViewportZoomResetPill(
                    viewportZoom = viewportZoom,
                    onReset = { viewportZoom.animateReset(scope) },
                )
            }

            // 13) Toast Overlay (spring fade + gentle scale)
            AnimatedVisibility(
                visible = !sessionState.toastMessage.isNullOrBlank(),
                enter = fadeIn(VeilMotion.controlSpring) + scaleIn(VeilMotion.controlSpring, 0.92f),
                exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.92f),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = 20.dp, start = 20.dp, end = 20.dp),
            ) {
                sessionState.toastMessage?.let { msg ->
                    Box(
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(Color(0xE61F2126))
                            .padding(horizontal = 16.dp, vertical = 9.dp),
                    ) {
                        Text(
                            text = msg,
                            color = VeilColors.PrimaryTitle,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    }
                }
            }

            // 14) Mid-Session Reconnecting / Failure Bottom Card (Appended #3 — NEVER centered!)
            VeilBottomCardOverlay(
                visible = showReconnectingCard,
                onDismiss = {},
                dismissible = false,
                compactCard = true,
                showGrabber = false,
            ) { _, _ ->
                val rec = sessionState.recovery
                val isExhausted = rec?.isExhausted == true || sessionState.connectionState is ConnectionState.Failed
                val titleText = when {
                    sessionState.connectionState is ConnectionState.Failed -> "连接已断开"
                    isExhausted -> "未能重新连接 $hostName"
                    else -> "正在重新连接 $hostName…"
                }
                val detailText = when (val st = sessionState.connectionState) {
                    is ConnectionState.Failed -> st.message
                    else -> if (rec == null) {
                        "正在尝试恢复连接…"
                    } else if (rec.isExhausted) {
                        "已等待 ${rec.elapsedSeconds}s / ${rec.maxWindowSeconds}s · ${rec.lastError ?: "主机暂不可达"}"
                    } else if (rec.nextRetryInSeconds > 0) {
                        "第 ${rec.attempt} 次尝试 · ${rec.nextRetryInSeconds} 秒后重试（已等待 ${rec.elapsedSeconds}s / ${rec.maxWindowSeconds}s）"
                    } else {
                        "第 ${rec.attempt} 次尝试中…（已等待 ${rec.elapsedSeconds}s / ${rec.maxWindowSeconds}s）"
                    }
                }
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 22.dp, end = 22.dp, top = 8.dp, bottom = 20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        if (isExhausted) {
                            Icon(
                                imageVector = Icons.Rounded.WarningAmber,
                                contentDescription = null,
                                tint = VeilColors.ErrorRedList,
                                modifier = Modifier.size(20.dp),
                            )
                        } else {
                            CircularProgressIndicator(
                                modifier = Modifier.size(18.dp),
                                strokeWidth = 2.2.dp,
                                color = VeilColors.systemBlue(true),
                            )
                        }
                        Text(
                            text = titleText,
                            color = VeilColors.primaryText(true),
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = detailText,
                        color = VeilColors.secondaryText(true),
                        fontSize = 13.sp,
                        textAlign = TextAlign.Center,
                        lineHeight = 18.sp,
                    )
                    Spacer(Modifier.height(16.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(44.dp)
                                .clip(CircleShape)
                                .background(VeilColors.systemBlue(true))
                                .veilClickable(VeilPressStyle.CONTROL, onClick = onImmediateReconnect),
                            contentAlignment = Alignment.Center,
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Refresh,
                                    contentDescription = null,
                                    tint = Color.White,
                                    modifier = Modifier.size(16.dp),
                                )
                                Text("立即重试", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                        if (hasHostMacAddress) {
                            Box(
                                modifier = Modifier
                                    .height(44.dp)
                                    .clip(CircleShape)
                                    .background(VeilColors.bottomCardPill(true))
                                    .veilClickable(VeilPressStyle.CONTROL, onClick = onSendWakeOnLAN)
                                    .padding(horizontal = 14.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Rounded.PowerSettingsNew,
                                        contentDescription = null,
                                        tint = VeilColors.primaryText(true),
                                        modifier = Modifier.size(15.dp),
                                    )
                                    Text("唤醒", color = VeilColors.primaryText(true), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                }
                            }
                        }
                        Box(
                            modifier = Modifier
                                .weight(0.8f)
                                .height(44.dp)
                                .clip(CircleShape)
                                .background(VeilColors.ErrorRedSession.copy(alpha = 0.16f))
                                .veilClickable(VeilPressStyle.CONTROL) { performDisconnect() },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("断开", color = VeilColors.ErrorRedSession, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        }
    }

    editingSlot?.let { slot ->
        ShortcutSlotEditorSheet(
            slot = slot,
            initialAction = shortcutConfig.actionFor(slot),
            onDismiss = { editingSlot = null },
            onSave = { updated ->
                onUpdateShortcutConfig(shortcutConfig.updating(slot, updated))
                editingSlot = null
            },
        )
    }
}

private fun captureTextureViewSnapshot(tv: TextureView?, maxSidePx: Int = 720): Bitmap? {
    if (tv == null || !tv.isAvailable || tv.width <= 0 || tv.height <= 0) return null
    val largest = max(tv.width, tv.height)
    val scale = if (largest > maxSidePx) maxSidePx.toFloat() / largest.toFloat() else 1f
    val targetW = max(1, (tv.width * scale).roundToInt())
    val targetH = max(1, (tv.height * scale).roundToInt())
    return runCatching { tv.getBitmap(targetW, targetH) }.getOrNull()
}

@Composable
private fun StreamQualityHudPill(
    rttMsFlow: StateFlow<Int>,
    videoFpsFlow: StateFlow<Double>,
    videoTelemetry: VideoPipelineTelemetry?,
) {
    val rtt by rttMsFlow.collectAsState()
    val fps by videoFpsFlow.collectAsState()
    var bitrateMbps by remember { mutableFloatStateOf(0f) }
    LaunchedEffect(videoTelemetry) {
        if (videoTelemetry == null) return@LaunchedEffect
        while (true) {
            bitrateMbps = (videoTelemetry.lastRxKbps / 1000.0).toFloat()
            delay(500L)
        }
    }
    val dotColor = when {
        rtt <= 0 -> VeilColors.SecondaryText
        rtt < 30 -> VeilColors.OnlineGreenSession
        rtt < 80 -> Color(0xFFFFD60A)
        else -> VeilColors.ErrorRedSession
    }
    val rttLabel = if (rtt > 0) "${rtt}ms" else "—"
    val mbpsLabel = if (bitrateMbps > 0.05f) String.format("%.1f Mbps", bitrateMbps) else "— Mbps"
    val fpsLabel = if (fps >= 1.0) "${fps.roundToInt()} fps" else "— fps"
    Row(
        modifier = Modifier
            .clip(CircleShape)
            .background(Color(0xB80E0F12))
            .padding(horizontal = 10.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Box(Modifier.size(6.dp).clip(CircleShape).background(dotColor))
        Text(
            text = "$rttLabel · $mbpsLabel · $fpsLabel",
            color = Color.White.copy(alpha = 0.92f),
            fontSize = 11.sp,
            fontWeight = FontWeight.Medium,
        )
    }
}

@Composable
private fun ViewportZoomResetPill(
    viewportZoom: ViewportZoomController,
    onReset: () -> Unit,
) {
    Box(
        modifier = Modifier
            .clip(CircleShape)
            .background(Color(0xC814161A))
            .veilClickable(VeilPressStyle.CONTROL, onClick = onReset)
            .padding(horizontal = 12.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = viewportZoom.transform.badgeText(),
            color = Color.White,
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
        )
    }
}

@Composable
private fun AudioDiagnosticsStripPill(
    audioTelemetryFlow: StateFlow<AudioTelemetry>,
) {
    val t by audioTelemetryFlow.collectAsState()
    val codec = when (t.codec) {
        AudioWireCodec.PCM_INT16_LE -> "PCM16"
        AudioWireCodec.OPUS -> "Opus"
        AudioWireCodec.AAC_ELD -> "AAC"
        null -> "—"
    }
    val mode = if (t.deliveryMode == com.veil.protocol.AudioDeliveryMode.LOW_LATENCY) "低延迟" else "可靠"
    Box(
        modifier = Modifier
            .clip(CircleShape)
            .background(Color(0xB80E0F12))
            .padding(horizontal = 10.dp, vertical = 3.dp),
    ) {
        Text(
            text = "音频 $codec · $mode · ${t.bufferMs.toInt()}ms · u=${t.underruns} · g=${t.activeGeneration}",
            color = Color.White.copy(alpha = 0.85f),
            fontSize = 10.5.sp,
            fontWeight = FontWeight.Medium,
        )
    }
}
