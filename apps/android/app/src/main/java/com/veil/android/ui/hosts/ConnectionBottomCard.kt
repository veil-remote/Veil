package com.veil.android.ui.hosts

import android.graphics.Bitmap
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.Fingerprint
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.fragment.app.FragmentActivity
import com.veil.android.session.ConnectionState
import com.veil.android.session.SessionUiState
import com.veil.android.storage.HostPasswordStore
import com.veil.android.storage.TrustedHost
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.rememberCachedImageBitmap
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.android.ui.theme.VeilSpringPhysics
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

enum class ConnectionCardStage {
    CONNECTING,
    PREPARING,
    UNLOCKING,
    ZOOMING,
    DONE,
}

private enum class AvatarRingState {
    LOCKED,
    AUTHENTICATING,
    VERIFIED,
}

/**
 * `VeilBottomCardShell` with:
 * - Full-chain `SharedTransitionLayout` link (`host-card-$key`, `host-thumb-$key`, `host-title-$key`)
 *   when [sharedTransitionScope] & [sharedAnimatedVisibilityScope] are provided (pre-session card only!)
 * - Crisp `16:10` computer preview thumbnail (`host_preview.jpg` -> first window thumbnail -> dark slate placeholder)
 * - Route caption (`局域网 · x.x.x.x` / `Tailscale · x.x.x.x`)
 * - Single-slot status subtitle + failure actions (Retry / Wake-on-LAN / Edit Address / Close)
 * - Biometric unlock respecting per-host `isBiometricUnlockEnabled`.
 */
@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun ConnectionBottomCard(
    host: TrustedHost,
    routeCaption: String,
    sessionState: SessionUiState,
    passwordStore: HostPasswordStore,
    activity: FragmentActivity?,
    assetVersionFlow: StateFlow<Long>? = null,
    lookupPreview: () -> Bitmap? = { null },
    onUnlockPassword: (String, Boolean) -> Unit,
    onUnlockBiometricSuccess: (String) -> Unit,
    onEnteredSession: () -> Unit,
    onRetry: () -> Unit = {},
    onEditHost: () -> Unit = {},
    onSendWakeOnLAN: (() -> Unit)? = null,
    onCancel: () -> Unit,
    sharedTransitionScope: SharedTransitionScope? = null,
    sharedAnimatedVisibilityScope: AnimatedVisibilityScope? = null,
    modifier: Modifier = Modifier,
) {
    val hostKey = host.hostKey
    val normalizedHostKey = hostKey.trim().lowercase()
    val hostName = host.displayName
    val darkTheme = true
    val cardBg = VeilColors.bottomCardBackground(darkTheme)
    val pillBg = VeilColors.bottomCardPill(darkTheme)
    val primaryText = VeilColors.primaryText(darkTheme)
    val secondaryText = VeilColors.secondaryText(darkTheme)
    val accentBlue = VeilColors.systemBlue(darkTheme)
    val shadowColor = VeilColors.BottomCardShadowDark

    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val dismissVelPx = with(density) { 800.dp.toPx() }

    val cardDragOffsetY = remember(hostKey) { Animatable(0f) }
    var cardHeightPx by remember(hostKey) { mutableFloatStateOf(with(density) { 300.dp.toPx() }) }

    var stage by remember(hostKey) { mutableStateOf(ConnectionCardStage.CONNECTING) }
    var ringState by remember(hostKey) { mutableStateOf(AvatarRingState.LOCKED) }
    var statusSubtitle by remember(hostKey) { mutableStateOf("正在建立安全连接…") }
    var manualPassword by remember(hostKey) { mutableStateOf("") }
    val biometricEnabledForHost = remember(hostKey) { passwordStore.isBiometricUnlockEnabled(hostKey) }
    var saveAfterUnlock by remember(hostKey) { mutableStateOf(passwordStore.canUseBiometricAuth()) }
    var triggeredUnlockKey by remember(hostKey) { mutableStateOf<String?>(null) }
    val pwdFocus = remember { FocusRequester() }
    val cardShownAtMs = remember(hostKey) { System.currentTimeMillis() }

    LaunchedEffect(
        sessionState.connectionState,
        sessionState.lockedUser,
        stage,
    ) {
        when (stage) {
            ConnectionCardStage.CONNECTING -> {
                if (sessionState.connectionState == ConnectionState.StartingSession ||
                    sessionState.connectionState == ConnectionState.Streaming
                ) {
                    val elapsed = System.currentTimeMillis() - cardShownAtMs
                    val remain = (VeilMotion.CONNECTING_MIN_DWELL_MS - elapsed).coerceAtLeast(0L)
                    if (remain > 0L) delay(remain)
                    statusSubtitle = "正在准备画面…"
                    stage = ConnectionCardStage.PREPARING
                } else if (sessionState.connectionState is ConnectionState.Failed) {
                    statusSubtitle = sessionState.connectionState.message
                } else if (sessionState.connectionState == ConnectionState.Connecting) {
                    statusSubtitle = "正在建立安全连接…"
                }
            }
            ConnectionCardStage.PREPARING -> {
                if (sessionState.connectionState == ConnectionState.Streaming) {
                    delay(VeilMotion.PREPARING_MIN_DWELL_MS)
                    if (sessionState.lockedUser != null) {
                        statusSubtitle = "Mac 已锁屏，请验证身份"
                        ringState = AvatarRingState.LOCKED
                        stage = ConnectionCardStage.UNLOCKING
                    } else {
                        statusSubtitle = "正在进入会话…"
                        stage = ConnectionCardStage.ZOOMING
                    }
                } else if (sessionState.connectionState is ConnectionState.Failed) {
                    stage = ConnectionCardStage.CONNECTING
                    statusSubtitle = sessionState.connectionState.message
                }
            }
            ConnectionCardStage.UNLOCKING -> {
                if (sessionState.lockedUser == null) {
                    ringState = AvatarRingState.VERIFIED
                    statusSubtitle = "验证通过，正在进入…"
                    delay(180L)
                    stage = ConnectionCardStage.ZOOMING
                }
            }
            ConnectionCardStage.ZOOMING -> {
                stage = ConnectionCardStage.DONE
                onEnteredSession()
            }
            ConnectionCardStage.DONE -> Unit
        }
    }

    fun triggerManualBiometricUnlock() {
        val cipher = passwordStore.createDecryptCipherForBiometric(hostKey)
        if (cipher != null && activity != null) {
            ringState = AvatarRingState.AUTHENTICATING
            statusSubtitle = "等待生物识别验证…"
            launchBiometricDecryptPrompt(
                activity = activity,
                cipher = cipher,
                onSuccess = { unlockedCipher ->
                    val pwd = passwordStore.readWithBiometricCipher(hostKey, unlockedCipher)
                    if (pwd != null) {
                        ringState = AvatarRingState.VERIFIED
                        statusSubtitle = "正在解锁 Mac…"
                        onUnlockBiometricSuccess(pwd)
                    } else {
                        ringState = AvatarRingState.LOCKED
                        statusSubtitle = "请手动输入 Mac 登录密码"
                        runCatching { pwdFocus.requestFocus() }
                    }
                },
                onFallback = {
                    ringState = AvatarRingState.LOCKED
                    statusSubtitle = "请输入 Mac 登录密码"
                    runCatching { pwdFocus.requestFocus() }
                },
            )
        } else {
            runCatching { pwdFocus.requestFocus() }
        }
    }

    // Trigger saved unlock ONCE per autoTriggerKey when per-host biometricUnlockEnabled is ON
    val isUnlockActive = stage == ConnectionCardStage.UNLOCKING && sessionState.lockedUser != null
    val autoTriggerKey = "${sessionState.connectionEpoch}|${sessionState.reconnectEpoch}|$hostKey|$isUnlockActive"
    LaunchedEffect(autoTriggerKey) {
        if (!isUnlockActive || triggeredUnlockKey == autoTriggerKey) return@LaunchedEffect
        triggeredUnlockKey = autoTriggerKey
        delay(VeilMotion.BIOMETRIC_AUTO_TRIGGER_DELAY_MS)

        if (!passwordStore.hasSavedPassword(hostKey) || !biometricEnabledForHost) {
            runCatching { pwdFocus.requestFocus() }
            return@LaunchedEffect
        }
        when (passwordStore.savedProtectionMode(hostKey)) {
            HostPasswordStore.ProtectionMode.BIOMETRIC -> triggerManualBiometricUnlock()
            HostPasswordStore.ProtectionMode.APP_KEYSTORE -> {
                val pwd = passwordStore.readPasswordAppFallback(hostKey)
                if (pwd != null) {
                    ringState = AvatarRingState.AUTHENTICATING
                    statusSubtitle = "正在自动解锁…"
                    onUnlockBiometricSuccess(pwd)
                } else {
                    runCatching { pwdFocus.requestFocus() }
                }
            }
            null -> runCatching { pwdFocus.requestFocus() }
        }
    }

    LaunchedEffect(sessionState.unlockError) {
        if (!sessionState.unlockError.isNullOrBlank()) {
            ringState = AvatarRingState.LOCKED
            statusSubtitle = sessionState.unlockError
            manualPassword = ""
            runCatching { pwdFocus.requestFocus() }
        }
    }

    val slideModifier = if (sharedAnimatedVisibilityScope != null && sharedTransitionScope == null) {
        with(sharedAnimatedVisibilityScope) {
            Modifier.animateEnterExit(
                enter = slideInVertically(VeilMotion.interactiveOffsetSpring) { it / 3 } +
                    fadeIn(VeilMotion.interactiveSpring),
                exit = slideOutVertically(VeilMotion.dismissOffsetSpring) { it / 2 } +
                    fadeOut(VeilMotion.dismissSpring),
            )
        }
    } else Modifier

    val previewBitmap = rememberCachedImageBitmap(
        key = normalizedHostKey,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = false,
        lookup = lookupPreview,
    )

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .drawBehind {
                val progress = (cardDragOffsetY.value / cardHeightPx.coerceAtLeast(1f)).coerceIn(0f, 1f)
                drawRect(Color.Black.copy(alpha = 0.44f * (1f - progress)))
            }
            .imePadding()
            .navigationBarsPadding(),
    ) {
        val isCompactLandscape = maxWidth > maxHeight && maxHeight < 500.dp
        val isTablet = minOf(maxWidth, maxHeight) >= 600.dp
        val cornerRadius = when {
            isTablet -> 32.dp
            isCompactLandscape -> 34.dp
            else -> 42.dp
        }
        val maxCardWidth = when {
            isTablet -> 420.dp
            isCompactLandscape -> 380.dp
            else -> maxWidth
        }
        val thumbWidth = if (isCompactLandscape) 112.dp else 168.dp
        val thumbHeight = if (isCompactLandscape) 70.dp else 105.dp

        val sharedCardMod = if (sharedTransitionScope != null && sharedAnimatedVisibilityScope != null) {
            with(sharedTransitionScope) {
                Modifier.sharedBounds(
                    sharedContentState = rememberSharedContentState("host-card-$normalizedHostKey"),
                    animatedVisibilityScope = sharedAnimatedVisibilityScope,
                    boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                    resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                        contentScale = ContentScale.Crop,
                        alignment = Alignment.Center,
                    ),
                    clipInOverlayDuringTransition = OverlayClip(RoundedCornerShape(cornerRadius)),
                    zIndexInOverlay = 6f,
                )
            }
        } else Modifier

        val sharedThumbMod = if (sharedTransitionScope != null && sharedAnimatedVisibilityScope != null) {
            with(sharedTransitionScope) {
                Modifier.sharedElement(
                    state = rememberSharedContentState("host-thumb-$normalizedHostKey"),
                    animatedVisibilityScope = sharedAnimatedVisibilityScope,
                    boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                    zIndexInOverlay = 7f,
                )
            }
        } else Modifier

        val sharedTitleMod = if (sharedTransitionScope != null && sharedAnimatedVisibilityScope != null) {
            with(sharedTransitionScope) {
                Modifier.sharedBounds(
                    sharedContentState = rememberSharedContentState("host-title-$normalizedHostKey"),
                    animatedVisibilityScope = sharedAnimatedVisibilityScope,
                    boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                    zIndexInOverlay = 7f,
                )
            }
        } else Modifier

        val ringColor by animateColorAsState(
            targetValue = when (ringState) {
                AvatarRingState.LOCKED -> VeilColors.hairline(darkTheme)
                AvatarRingState.AUTHENTICATING -> accentBlue
                AvatarRingState.VERIFIED -> VeilColors.OnlineGreenSession
            },
            animationSpec = VeilMotion.control(),
            label = "avatarRingColor",
        )
        val avatarScaleState = animateFloatAsState(
            targetValue = if (ringState == AvatarRingState.VERIFIED) 1.04f else 1f,
            animationSpec = VeilMotion.controlSpring,
            label = "avatarScale",
        )

        Box(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .then(slideModifier)
                .padding(horizontal = 10.dp, vertical = 10.dp)
                .widthIn(max = maxCardWidth)
                .fillMaxWidth()
                .onSizeChanged { sz -> if (sz.height > 0) cardHeightPx = sz.height.toFloat() }
                .graphicsLayer { translationY = cardDragOffsetY.value }
                .pointerInput(hostKey) {
                    val velocityTracker = VelocityTracker()
                    var rawDragY = 0f
                    detectVerticalDragGestures(
                        onDragStart = {
                            velocityTracker.resetTracking()
                            rawDragY = cardDragOffsetY.value
                            scope.launch { cardDragOffsetY.stop() }
                        },
                        onDragEnd = {
                            val vy = velocityTracker.calculateVelocity().y
                            val currentOffset = cardDragOffsetY.value
                            val dismiss = VeilSpringPhysics.shouldDismissFloatingPanel(
                                offsetPx = currentOffset,
                                velocityPxPerSec = vy,
                                panelSpanPx = cardHeightPx,
                                dismissVelocityThresholdPx = dismissVelPx,
                            )
                            if (dismiss) {
                                scope.launch {
                                    cardDragOffsetY.animateTo(
                                        targetValue = cardHeightPx + 120f,
                                        animationSpec = VeilMotion.dismissPixelSpring,
                                        initialVelocity = vy.coerceAtLeast(0f),
                                    )
                                    onCancel()
                                }
                            } else {
                                scope.launch {
                                    cardDragOffsetY.animateTo(
                                        targetValue = 0f,
                                        animationSpec = if (currentOffset < 0f) {
                                            VeilMotion.rubberReturnSpring
                                        } else {
                                            VeilMotion.interactivePixelSpring
                                        },
                                        initialVelocity = vy,
                                    )
                                }
                            }
                        },
                        onDragCancel = {
                            scope.launch { cardDragOffsetY.animateTo(0f, VeilMotion.rubberReturnSpring) }
                        },
                        onVerticalDrag = { change, dragAmount ->
                            change.consume()
                            velocityTracker.addPointerInputChange(change)
                            rawDragY += dragAmount
                            val target = if (rawDragY < 0f) {
                                VeilSpringPhysics.rubberBand(rawDragY, cardHeightPx)
                            } else {
                                rawDragY
                            }
                            scope.launch { cardDragOffsetY.snapTo(target) }
                        },
                    )
                }
                .then(sharedCardMod)
                .shadow(
                    elevation = 22.dp,
                    shape = RoundedCornerShape(cornerRadius),
                    ambientColor = shadowColor,
                    spotColor = shadowColor,
                )
                .clip(RoundedCornerShape(cornerRadius))
                .background(cardBg)
                .padding(start = 22.dp, end = 22.dp, top = 12.dp, bottom = 20.dp),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .animateContentSize(animationSpec = VeilMotion.controlSizeSpring),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Box(
                    modifier = Modifier
                        .padding(bottom = 12.dp)
                        .size(width = 36.dp, height = 4.dp)
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.24f)),
                )

                if (stage == ConnectionCardStage.UNLOCKING) {
                    Box(
                        modifier = Modifier
                            .size(72.dp)
                            .graphicsLayer {
                                val s = avatarScaleState.value
                                scaleX = s
                                scaleY = s
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .clip(CircleShape)
                                .background(pillBg)
                                .border(2.5.dp, ringColor, CircleShape),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Person,
                                contentDescription = null,
                                tint = primaryText,
                                modifier = Modifier.size(34.dp),
                            )
                        }
                        Box(
                            modifier = Modifier
                                .align(Alignment.BottomEnd)
                                .size(24.dp)
                                .clip(CircleShape)
                                .background(
                                    when (ringState) {
                                        AvatarRingState.LOCKED -> Color(0xFF48484A)
                                        AvatarRingState.AUTHENTICATING -> accentBlue
                                        AvatarRingState.VERIFIED -> VeilColors.OnlineGreenSession
                                    },
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = when (ringState) {
                                    AvatarRingState.LOCKED -> Icons.Rounded.Lock
                                    AvatarRingState.AUTHENTICATING -> Icons.Rounded.Fingerprint
                                    AvatarRingState.VERIFIED -> Icons.Rounded.Check
                                },
                                contentDescription = null,
                                tint = Color.White,
                                modifier = Modifier.size(14.dp),
                            )
                        }
                    }

                    Spacer(Modifier.height(10.dp))
                    Text(
                        text = sessionState.lockedUser?.name?.ifBlank { sessionState.lockedUser.computerName } ?: hostName,
                        color = primaryText,
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Bold,
                    )
                } else {
                    // 16:10 Host Preview Thumbnail (Appended Requirement #2)
                    Box(
                        modifier = Modifier
                            .size(width = thumbWidth, height = thumbHeight)
                            .then(sharedThumbMod)
                            .clip(RoundedCornerShape(12.dp))
                            .background(
                                Brush.linearGradient(
                                    colors = listOf(Color(0xFF1A1D24), Color(0xFF101216)),
                                ),
                            )
                            .border(0.5.dp, Color.White.copy(alpha = 0.12f), RoundedCornerShape(12.dp)),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (previewBitmap != null) {
                            Image(
                                bitmap = previewBitmap,
                                contentDescription = hostName,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.fillMaxSize(),
                            )
                        } else {
                            Icon(
                                imageVector = Icons.Rounded.DesktopMac,
                                contentDescription = null,
                                tint = secondaryText.copy(alpha = 0.65f),
                                modifier = Modifier.size(if (isCompactLandscape) 26.dp else 32.dp),
                            )
                        }
                    }

                    Spacer(Modifier.height(12.dp))
                    Text(
                        text = hostName,
                        color = primaryText,
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = sharedTitleMod,
                    )
                    if (routeCaption.isNotBlank()) {
                        Spacer(Modifier.height(2.dp))
                        Text(
                            text = routeCaption,
                            color = secondaryText.copy(alpha = 0.78f),
                            fontSize = 12.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }

                Spacer(Modifier.height(8.dp))

                val isFailed = sessionState.connectionState is ConnectionState.Failed
                AnimatedContent(
                    targetState = statusSubtitle,
                    transitionSpec = {
                        fadeIn(VeilMotion.controlSpring) togetherWith fadeOut(VeilMotion.dismissSpring)
                    },
                    label = "cardSubtitle",
                ) { text ->
                    val isErr = isFailed || (!sessionState.unlockError.isNullOrBlank() && text == sessionState.unlockError)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        if (!isErr && stage != ConnectionCardStage.UNLOCKING) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(14.dp),
                                strokeWidth = 2.dp,
                                color = accentBlue,
                            )
                        }
                        Text(
                            text = text,
                            color = if (isErr) VeilColors.ErrorRedList else secondaryText,
                            fontSize = 13.5.sp,
                            textAlign = TextAlign.Center,
                            maxLines = 2,
                        )
                    }
                }

                if (stage == ConnectionCardStage.UNLOCKING) {
                    Spacer(Modifier.height(14.dp))
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(pillBg)
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                    ) {
                        if (manualPassword.isEmpty()) {
                            Text("输入 Mac 登录密码", color = secondaryText, fontSize = 14.5.sp)
                        }
                        BasicTextField(
                            value = manualPassword,
                            onValueChange = { manualPassword = it },
                            singleLine = true,
                            visualTransformation = PasswordVisualTransformation(),
                            textStyle = TextStyle(color = primaryText, fontSize = 14.5.sp),
                            cursorBrush = SolidColor(accentBlue),
                            modifier = Modifier
                                .fillMaxWidth()
                                .focusRequester(pwdFocus),
                        )
                    }

                    Spacer(Modifier.height(8.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = if (passwordStore.canUseBiometricAuth()) "允许指纹/生物识别解锁" else "保存密码自动解锁",
                            color = secondaryText,
                            fontSize = 13.sp,
                        )
                        Switch(
                            checked = saveAfterUnlock,
                            onCheckedChange = { saveAfterUnlock = it },
                            colors = SwitchDefaults.colors(
                                checkedThumbColor = Color.White,
                                checkedTrackColor = VeilColors.OnlineGreenList,
                            ),
                        )
                    }

                    if (passwordStore.hasSavedPassword(hostKey) &&
                        passwordStore.savedProtectionMode(hostKey) == HostPasswordStore.ProtectionMode.BIOMETRIC &&
                        activity != null
                    ) {
                        Spacer(Modifier.height(4.dp))
                        Row(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(pillBg)
                                .veilClickable(VeilPressStyle.CONTROL) { triggerManualBiometricUnlock() }
                                .padding(horizontal = 14.dp, vertical = 7.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Fingerprint,
                                contentDescription = null,
                                tint = accentBlue,
                                modifier = Modifier.size(16.dp),
                            )
                            Text("使用生物识别解锁", color = accentBlue, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                        }
                    }

                    Spacer(Modifier.height(10.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(46.dp)
                                .clip(CircleShape)
                                .background(pillBg)
                                .veilClickable(VeilPressStyle.CONTROL, onClick = onCancel),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("断开", color = VeilColors.ErrorRedList, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                        }
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(46.dp)
                                .clip(CircleShape)
                                .background(if (manualPassword.isNotEmpty()) accentBlue else accentBlue.copy(alpha = 0.4f))
                                .veilClickable(VeilPressStyle.CONTROL, enabled = manualPassword.isNotEmpty()) {
                                    statusSubtitle = "正在解锁 Mac…"
                                    ringState = AvatarRingState.AUTHENTICATING
                                    onUnlockPassword(manualPassword, saveAfterUnlock)
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("解锁", color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                } else if (isFailed) {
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
                                .background(accentBlue)
                                .veilClickable(VeilPressStyle.CONTROL) {
                                    statusSubtitle = "正在建立安全连接…"
                                    onRetry()
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("重试", color = Color.White, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                        }
                        if (onSendWakeOnLAN != null && !host.macAddress.isNullOrBlank()) {
                            Box(
                                modifier = Modifier
                                    .height(44.dp)
                                    .clip(CircleShape)
                                    .background(pillBg)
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
                                        tint = primaryText,
                                        modifier = Modifier.size(15.dp),
                                    )
                                    Text("唤醒", color = primaryText, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                }
                            }
                        }
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(44.dp)
                                .clip(CircleShape)
                                .background(pillBg)
                                .veilClickable(VeilPressStyle.CONTROL, onClick = onEditHost),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("编辑地址", color = primaryText, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(42.dp)
                            .clip(CircleShape)
                            .background(pillBg.copy(alpha = 0.65f))
                            .veilClickable(VeilPressStyle.CONTROL, onClick = onCancel),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text("关闭", color = secondaryText, fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
                    }
                } else {
                    Spacer(Modifier.height(16.dp))
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(46.dp)
                            .clip(CircleShape)
                            .background(pillBg)
                            .veilClickable(VeilPressStyle.CONTROL, onClick = onCancel),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = "取消",
                            color = accentBlue,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }
    }
}

private fun launchBiometricDecryptPrompt(
    activity: FragmentActivity,
    cipher: javax.crypto.Cipher,
    onSuccess: (javax.crypto.Cipher) -> Unit,
    onFallback: () -> Unit,
) {
    val executor = androidx.core.content.ContextCompat.getMainExecutor(activity)
    val prompt = androidx.biometric.BiometricPrompt(
        activity,
        executor,
        object : androidx.biometric.BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: androidx.biometric.BiometricPrompt.AuthenticationResult) {
                val outCipher = result.cryptoObject?.cipher
                if (outCipher != null) onSuccess(outCipher) else onFallback()
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                onFallback()
            }

            override fun onAuthenticationFailed() = Unit
        },
    )
    val info = androidx.biometric.BiometricPrompt.PromptInfo.Builder()
        .setTitle("解锁 Mac")
        .setSubtitle("验证身份以读取已保存的登录密码")
        .setNegativeButtonText("输入密码")
        .build()
    runCatching {
        prompt.authenticate(info, androidx.biometric.BiometricPrompt.CryptoObject(cipher))
    }.onFailure {
        onFallback()
    }
}
