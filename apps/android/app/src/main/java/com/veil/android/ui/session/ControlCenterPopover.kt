package com.veil.android.ui.session

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.KeyboardAlt
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Mouse
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.TouchApp
import androidx.compose.material.icons.rounded.Window
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.audio.AudioTelemetry
import com.veil.android.session.ActiveRouteSource
import com.veil.android.storage.InputMode
import com.veil.android.ui.components.KeycapGlyphText
import com.veil.android.ui.components.VeilGlassSurface
import com.veil.android.ui.components.VeilGlassVariant
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.components.veilElasticOverscroll
import com.veil.android.ui.icons.SfSymbolMapper
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.android.ui.theme.VeilSpringPhysics
import com.veil.protocol.AudioWireCodec
import com.veil.protocol.DesktopMode
import com.veil.protocol.MenuBar
import com.veil.protocol.MenuItem
import com.veil.protocol.TouchBarButton
import com.veil.protocol.TouchBarItem
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import uniffi.pinnace_ffi.Carrier
import kotlin.math.abs

/**
 * Compact Control Center popover (`292.dp` width, `24.dp` radius):
 * - Uniform `2×4` `56×56.dp` (`16.dp` radius) quick control tiles
 * - Isolated real-time telemetry row collecting [videoFpsFlow] & [audioTelemetryFlow] locally
 * - Interactive drag-to-dismiss (landscape rightward / portrait downward) + reverse rubber-band
 * - Single-row `"远程时静音 Mac"` 0ms hot-toggle + red `"断开连接"` row
 */
@Composable
fun ControlCenterPopover(
    hazeState: HazeState?,
    blurEnabled: Boolean,
    audioEnabled: Boolean,
    autoShowKeyboard: Boolean = true,
    supportsHiFiAudio: Boolean,
    muteHostAudio: Boolean,
    inputMode: InputMode,
    supportsFullDesktop: Boolean,
    desktopMode: DesktopMode,
    carrier: Carrier?,
    routeSource: ActiveRouteSource? = null,
    rttMsFlow: StateFlow<Int>,
    videoFpsFlow: StateFlow<Double>,
    audioTelemetryFlow: StateFlow<AudioTelemetry>,
    hostName: String,
    maxHeight: Dp,
    isLandscape: Boolean = false,
    onDragDismissProgress: ((Float) -> Unit)? = null,
    onSwipeDismiss: () -> Unit = {},
    onToggleAutoShowKeyboard: () -> Unit = {},
    onToggleAudio: () -> Unit,
    onToggleInputMode: () -> Unit,
    onCopyShortcut: () -> Unit,
    onPasteShortcut: () -> Unit,
    onSendLocalClipboard: () -> Unit,
    onToggleKeyboard: () -> Unit,
    onToggleDesktopMode: () -> Unit,
    onLockMac: () -> Unit,
    onRefreshFrame: () -> Unit,
    onOpenSettings: () -> Unit,
    onToggleMuteHostAudio: (Boolean) -> Unit,
    onDisconnect: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var clipboardMenuExpanded by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val dismissVelPx = with(density) { 800.dp.toPx() }
    val scrollState = rememberScrollState()

    val dragOffset = remember(isLandscape) { Animatable(0f) }
    var panelWidthPx by remember { mutableFloatStateOf(with(density) { 292.dp.toPx() }) }
    var panelHeightPx by remember { mutableFloatStateOf(with(density) { 300.dp.toPx() }) }
    var rawDragOffset by remember(isLandscape) { mutableFloatStateOf(0f) }

    LaunchedEffect(dragOffset, isLandscape, panelWidthPx, panelHeightPx) {
        if (onDragDismissProgress == null) return@LaunchedEffect
        snapshotFlow { dragOffset.value }.collect { offset ->
            val span = (if (isLandscape) panelWidthPx else panelHeightPx).coerceAtLeast(1f)
            onDragDismissProgress((offset / span).coerceIn(0f, 1f))
        }
    }

    fun finishDrag(velocityPxPerSec: Float) {
        val span = (if (isLandscape) panelWidthPx else panelHeightPx).coerceAtLeast(1f)
        val currentOffset = dragOffset.value
        val dismiss = VeilSpringPhysics.shouldDismissFloatingPanel(
            offsetPx = currentOffset,
            velocityPxPerSec = velocityPxPerSec,
            panelSpanPx = span,
            dismissVelocityThresholdPx = dismissVelPx,
        )
        rawDragOffset = 0f
        if (dismiss) {
            scope.launch {
                dragOffset.animateTo(
                    targetValue = span + 80f,
                    animationSpec = VeilMotion.dismissPixelSpring,
                    initialVelocity = velocityPxPerSec.coerceAtLeast(0f),
                )
                onSwipeDismiss()
            }
        } else {
            scope.launch {
                dragOffset.animateTo(
                    targetValue = 0f,
                    animationSpec = if (currentOffset < 0f) {
                        VeilMotion.rubberReturnSpring
                    } else {
                        VeilMotion.interactivePixelSpring
                    },
                    initialVelocity = velocityPxPerSec,
                )
            }
        }
    }

    val dragGestureModifier = if (isLandscape) {
        Modifier.pointerInput(isLandscape) {
            val velocityTracker = VelocityTracker()
            detectHorizontalDragGestures(
                onDragStart = {
                    velocityTracker.resetTracking()
                    rawDragOffset = dragOffset.value
                    scope.launch { dragOffset.stop() }
                },
                onDragEnd = { finishDrag(velocityTracker.calculateVelocity().x) },
                onDragCancel = {
                    rawDragOffset = 0f
                    scope.launch { dragOffset.animateTo(0f, VeilMotion.rubberReturnSpring) }
                },
                onHorizontalDrag = { change, dragAmount ->
                    change.consume()
                    velocityTracker.addPointerInputChange(change)
                    rawDragOffset += dragAmount
                    val target = if (rawDragOffset < 0f) {
                        VeilSpringPhysics.rubberBand(rawDragOffset, panelWidthPx)
                    } else {
                        rawDragOffset
                    }
                    scope.launch { dragOffset.snapTo(target) }
                },
            )
        }
    } else {
        Modifier
    }

    // Portrait body drag-to-dismiss / upward rubber-band coordinated cleanly with inner scroll.
    val portraitNestedScroll = remember(isLandscape, panelHeightPx, dismissVelPx, scope) {
        if (isLandscape) {
            null
        } else {
            object : NestedScrollConnection {
                override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                    if (source != NestedScrollSource.UserInput) return Offset.Zero
                    if (abs(rawDragOffset) < 0.01f && abs(dragOffset.value) < 0.5f) return Offset.Zero
                    val dy = available.y
                    if (dy == 0f || (rawDragOffset > 0f && dy > 0f) || (rawDragOffset < 0f && dy < 0f)) {
                        return Offset.Zero
                    }
                    val nextRaw = if ((rawDragOffset > 0f && rawDragOffset + dy <= 0f) ||
                        (rawDragOffset < 0f && rawDragOffset + dy >= 0f)
                    ) {
                        0f
                    } else {
                        rawDragOffset + dy
                    }
                    val consumedY = nextRaw - rawDragOffset
                    rawDragOffset = nextRaw
                    val mapped = if (nextRaw < 0f) {
                        VeilSpringPhysics.rubberBand(nextRaw, panelHeightPx)
                    } else {
                        nextRaw
                    }
                    scope.launch {
                        dragOffset.stop()
                        dragOffset.snapTo(mapped)
                    }
                    return Offset(0f, consumedY)
                }

                override fun onPostScroll(
                    consumed: Offset,
                    available: Offset,
                    source: NestedScrollSource,
                ): Offset {
                    if (source != NestedScrollSource.UserInput || available.y == 0f) return Offset.Zero
                    rawDragOffset += available.y
                    val mapped = if (rawDragOffset < 0f) {
                        VeilSpringPhysics.rubberBand(rawDragOffset, panelHeightPx)
                    } else {
                        rawDragOffset
                    }
                    scope.launch {
                        dragOffset.stop()
                        dragOffset.snapTo(mapped)
                    }
                    return Offset(0f, available.y)
                }

                override suspend fun onPreFling(available: Velocity): Velocity {
                    if (abs(dragOffset.value) <= 0.5f && abs(rawDragOffset) <= 0.5f) {
                        return Velocity.Zero
                    }
                    finishDrag(available.y)
                    return Velocity(0f, available.y)
                }
            }
        }
    }

    VeilGlassSurface(
        hazeState = hazeState,
        shape = RoundedCornerShape(24.dp),
        variant = VeilGlassVariant.CONTROL_CENTER,
        blurEnabled = blurEnabled,
        modifier = modifier
            .width(292.dp)
            .heightIn(min = 160.dp, max = maxHeight.coerceAtLeast(160.dp))
            .onSizeChanged { sz ->
                if (sz.width > 0) panelWidthPx = sz.width.toFloat()
                if (sz.height > 0) panelHeightPx = sz.height.toFloat()
            }
            .graphicsLayer {
                val off = dragOffset.value
                val span = (if (isLandscape) panelWidthPx else panelHeightPx).coerceAtLeast(1f)
                if (isLandscape) {
                    translationX = off
                } else {
                    translationY = off
                }
                alpha = (1f - (off / (span * 1.2f)).coerceIn(0f, 0.45f))
            }
            .then(dragGestureModifier)
            .then(if (portraitNestedScroll != null) Modifier.nestedScroll(portraitNestedScroll) else Modifier),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(scrollState)
                .padding(start = 16.dp, end = 16.dp, top = if (isLandscape) 16.dp else 10.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (!isLandscape) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(16.dp)
                        .pointerInput(Unit) {
                            val velocityTracker = VelocityTracker()
                            detectVerticalDragGestures(
                                onDragStart = {
                                    velocityTracker.resetTracking()
                                    rawDragOffset = dragOffset.value
                                    scope.launch { dragOffset.stop() }
                                },
                                onDragEnd = { finishDrag(velocityTracker.calculateVelocity().y) },
                                onDragCancel = {
                                    rawDragOffset = 0f
                                    scope.launch { dragOffset.animateTo(0f, VeilMotion.rubberReturnSpring) }
                                },
                                onVerticalDrag = { change, dragAmount ->
                                    change.consume()
                                    velocityTracker.addPointerInputChange(change)
                                    rawDragOffset += dragAmount
                                    val target = if (rawDragOffset < 0f) {
                                        VeilSpringPhysics.rubberBand(rawDragOffset, panelHeightPx)
                                    } else {
                                        rawDragOffset
                                    }
                                    scope.launch { dragOffset.snapTo(target) }
                                },
                            )
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Box(
                        modifier = Modifier
                            .size(width = 32.dp, height = 4.dp)
                            .clip(CircleShape)
                            .background(Color.White.copy(alpha = 0.28f)),
                    )
                }
            }

            // Row 1 of 2×4 uniform tiles (1:1 iOS: 自动键盘 / 音频 / 触控板 / 剪贴板)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                ControlTile(
                    icon = Icons.Rounded.KeyboardAlt,
                    label = "自动键盘",
                    active = autoShowKeyboard,
                    onClick = onToggleAutoShowKeyboard,
                )
                ControlTile(
                    icon = if (audioEnabled) Icons.AutoMirrored.Rounded.VolumeUp else Icons.AutoMirrored.Rounded.VolumeOff,
                    label = "音频",
                    active = audioEnabled,
                    onClick = onToggleAudio,
                )
                ControlTile(
                    icon = if (inputMode == InputMode.TRACKPAD) Icons.Rounded.Mouse else Icons.Rounded.TouchApp,
                    label = if (inputMode == InputMode.TRACKPAD) "触控板" else "触摸屏",
                    active = inputMode == InputMode.TRACKPAD,
                    onClick = onToggleInputMode,
                )
                Box {
                    ControlTile(
                        icon = Icons.Rounded.ContentPaste,
                        label = "剪贴板",
                        active = false,
                        onClick = { clipboardMenuExpanded = true },
                    )
                    DropdownMenu(
                        expanded = clipboardMenuExpanded,
                        onDismissRequest = { clipboardMenuExpanded = false },
                        modifier = Modifier.background(Color(0xFF1F2126)),
                    ) {
                        DropdownMenuItem(
                            text = { KeycapGlyphText("复制 (⌘C)", color = VeilColors.PrimaryTitle, fontSize = 13.5.sp) },
                            onClick = { clipboardMenuExpanded = false; onCopyShortcut() },
                        )
                        DropdownMenuItem(
                            text = { KeycapGlyphText("粘贴 (⌘V)", color = VeilColors.PrimaryTitle, fontSize = 13.5.sp) },
                            onClick = { clipboardMenuExpanded = false; onPasteShortcut() },
                        )
                        DropdownMenuItem(
                            text = { Text("发送本机剪贴板", color = VeilColors.PrimaryTitle, fontSize = 13.5.sp) },
                            onClick = { clipboardMenuExpanded = false; onSendLocalClipboard() },
                        )
                    }
                }
            }

            // Row 2 of 2×4 uniform tiles (1:1 iOS: 键盘 / 锁屏 / 刷新 / 设置)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                ControlTile(
                    icon = Icons.Rounded.Keyboard,
                    label = "键盘",
                    active = false,
                    onClick = onToggleKeyboard,
                )
                ControlTile(
                    icon = Icons.Rounded.Lock,
                    label = "锁屏",
                    active = false,
                    onClick = onLockMac,
                )
                ControlTile(
                    icon = Icons.Rounded.Refresh,
                    label = "刷新",
                    active = false,
                    onClick = onRefreshFrame,
                )
                ControlTile(
                    icon = Icons.Rounded.Settings,
                    label = "设置",
                    active = false,
                    onClick = onOpenSettings,
                )
            }

            // Isolated high-frequency telemetry row — updates NEVER recompose the surrounding popover
            ControlCenterTelemetryRow(
                carrier = carrier,
                routeSource = routeSource,
                rttMsFlow = rttMsFlow,
                videoFpsFlow = videoFpsFlow,
                audioTelemetryFlow = audioTelemetryFlow,
            )

            // Single-row Host Mac Audio Mute Hot Toggle (default ON)
            if (supportsHiFiAudio) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(36.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(VeilColors.CompactRowBg)
                        .padding(start = 12.dp, end = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "远程时静音 Mac",
                        color = VeilColors.BodyText,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.Medium,
                    )
                    Switch(
                        checked = muteHostAudio,
                        onCheckedChange = onToggleMuteHostAudio,
                        colors = SwitchDefaults.colors(
                            checkedThumbColor = Color.White,
                            checkedTrackColor = VeilColors.OnlineGreenSession,
                            uncheckedThumbColor = Color.White,
                            uncheckedTrackColor = Color.White.copy(alpha = 0.24f),
                        ),
                    )
                }
            }

            // Full-width "完整桌面" pill matching iOS Control Center layout
            if (supportsFullDesktop) {
                val isFullDesktop = desktopMode == DesktopMode.FULL_DESKTOP
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(36.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(if (isFullDesktop) Color.White else VeilColors.CompactRowBg)
                        .veilClickable(VeilPressStyle.ROW, onClick = onToggleDesktopMode)
                        .padding(horizontal = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(7.dp),
                    ) {
                        Icon(
                            imageVector = if (isFullDesktop) Icons.Rounded.DesktopWindows else Icons.Rounded.Window,
                            contentDescription = null,
                            tint = if (isFullDesktop) Color.Black else VeilColors.PrimaryTitle,
                            modifier = Modifier.size(16.dp),
                        )
                        Text(
                            text = "完整桌面",
                            color = if (isFullDesktop) Color.Black else VeilColors.BodyText,
                            fontSize = 12.5.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    }
                    Text(
                        text = if (isFullDesktop) "已开启" else "切换",
                        color = if (isFullDesktop) Color.Black.copy(alpha = 0.72f) else VeilColors.SecondaryText,
                        fontSize = 11.5.sp,
                    )
                }
            }

            Box(Modifier.fillMaxWidth().height(0.5.dp).background(VeilColors.GroupDivider))

            // Red Disconnect Row
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(38.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(VeilColors.ErrorRedSession.copy(alpha = 0.14f))
                    .veilClickable(VeilPressStyle.ROW, onClick = onDisconnect)
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(
                        imageVector = Icons.Rounded.PowerSettingsNew,
                        contentDescription = null,
                        tint = VeilColors.ErrorRedSession,
                        modifier = Modifier.size(16.dp),
                    )
                    Text(
                        text = "断开连接",
                        color = VeilColors.ErrorRedSession,
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Text(
                    text = hostName,
                    color = VeilColors.SecondaryText,
                    fontSize = 11.5.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun ControlCenterTelemetryRow(
    carrier: Carrier?,
    routeSource: ActiveRouteSource?,
    rttMsFlow: StateFlow<Int>,
    videoFpsFlow: StateFlow<Double>,
    audioTelemetryFlow: StateFlow<AudioTelemetry>,
) {
    val rttMs by rttMsFlow.collectAsState()
    val videoFps by videoFpsFlow.collectAsState()
    val audioTelemetry by audioTelemetryFlow.collectAsState()

    val carrierLabel = when (carrier) {
        Carrier.QUIC -> "QUIC"
        Carrier.STREAM -> "TCP"
        null -> "—"
    }
    val codecLabel = when (audioTelemetry.codec) {
        AudioWireCodec.PCM_INT16_LE -> "PCM16"
        AudioWireCodec.OPUS -> "Opus"
        AudioWireCodec.AAC_ELD -> "AAC"
        null -> "—"
    }
    val fpsText = if (videoFps >= 1.0) "${videoFps.toInt()} fps" else "— fps"
    val rttText = if (rttMs > 0) "${rttMs}ms" else "<1ms"

    if (routeSource != null) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(VeilColors.CompactRowBg)
                .padding(horizontal = 11.dp, vertical = 7.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Box(Modifier.size(6.dp).clip(CircleShape).background(VeilColors.OnlineGreenSession))
                    Text(
                        text = routeSource.displayName,
                        color = VeilColors.BodyText,
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                    )
                }
                Text(
                    text = "$carrierLabel · $rttText",
                    color = VeilColors.BodyText,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = fpsText,
                    color = VeilColors.SecondaryText,
                    fontSize = 11.sp,
                    maxLines = 1,
                )
                Text(
                    text = "$codecLabel · ${audioTelemetry.bufferMs.toInt()}ms",
                    color = VeilColors.SecondaryText,
                    fontSize = 11.sp,
                    maxLines = 1,
                )
            }
        }
    } else {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(36.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(VeilColors.CompactRowBg)
                .padding(horizontal = 11.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Box(Modifier.size(6.dp).clip(CircleShape).background(VeilColors.OnlineGreenSession))
                Text(
                    text = "$carrierLabel · $rttText · $fpsText",
                    color = VeilColors.BodyText,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                )
            }
            Text(
                text = "$codecLabel · ${audioTelemetry.bufferMs.toInt()}ms",
                color = VeilColors.SecondaryText,
                fontSize = 11.sp,
                maxLines = 1,
            )
        }
    }
}

@Composable
private fun ControlTile(
    icon: ImageVector,
    label: String,
    active: Boolean,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(3.dp),
        modifier = Modifier.alpha(if (enabled) 1f else 0.42f),
    ) {
        Box(
            modifier = Modifier
                .size(56.dp)
                .clip(RoundedCornerShape(16.dp))
                .background(if (active) Color.White else VeilColors.TileInactive)
                .veilClickable(VeilPressStyle.TILE, enabled = enabled, onClick = onClick),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = label,
                tint = if (active) Color.Black else Color.White,
                modifier = Modifier.size(21.dp),
            )
        }
        Text(
            text = label,
            color = VeilColors.SecondaryText,
            fontSize = 10.5.sp,
            maxLines = 1,
        )
    }
}

@Composable
fun TouchBarPopover(
    pid: Int,
    items: List<TouchBarItem>,
    vertical: Boolean,
    hazeState: HazeState?,
    blurEnabled: Boolean,
    onPressButton: (pid: Int, path: List<Int>) -> Unit,
    onChangeSlider: (pid: Int, path: List<Int>, value: Double) -> Unit,
    modifier: Modifier = Modifier,
) {
    VeilGlassSurface(
        hazeState = hazeState,
        shape = RoundedCornerShape(22.dp),
        variant = VeilGlassVariant.TOUCH_BAR,
        blurEnabled = blurEnabled,
        modifier = modifier.then(
            if (vertical) Modifier.width(124.dp).heightIn(max = 300.dp)
            else Modifier.heightIn(min = 48.dp).fillMaxWidth(0.92f),
        ),
    ) {
        if (vertical) {
            Column(
                modifier = Modifier
                    .veilElasticOverscroll(Orientation.Vertical, maxSpanDp = 120.dp)
                    .verticalScroll(rememberScrollState())
                    .padding(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                items.forEach { item ->
                    TouchBarItemContent(pid, item, vertical = true, onPressButton, onChangeSlider)
                }
            }
        } else {
            Row(
                modifier = Modifier
                    .veilElasticOverscroll(Orientation.Horizontal, maxSpanDp = 120.dp)
                    .horizontalScroll(rememberScrollState())
                    .padding(8.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                items.forEach { item ->
                    TouchBarItemContent(pid, item, vertical = false, onPressButton, onChangeSlider)
                }
            }
        }
    }
}

@Composable
private fun TouchBarItemContent(
    pid: Int,
    item: TouchBarItem,
    vertical: Boolean,
    onPressButton: (Int, List<Int>) -> Unit,
    onChangeSlider: (Int, List<Int>, Double) -> Unit,
) {
    when (item) {
        is TouchBarItem.Buttons -> {
            if (item.items.size > 1) {
                TouchBarSegmentedCluster(
                    buttons = item.items,
                    vertical = vertical,
                    onPress = { path -> onPressButton(pid, path) },
                )
            } else {
                item.items.firstOrNull()?.let { btn ->
                    TouchBarButtonChip(btn, fullWidth = vertical) { onPressButton(pid, btn.path) }
                }
            }
        }
        is TouchBarItem.Scrubber -> item.items.forEach { btn ->
            TouchBarButtonChip(btn, fullWidth = vertical) { onPressButton(pid, btn.path) }
        }
        is TouchBarItem.Slider -> {
            var sliderVal by remember(item.item.path) { mutableStateOf(item.item.value.toFloat()) }
            val leadingSpec = if (!item.item.symbol.isNullOrBlank() || !item.item.title.isNullOrBlank()) {
                SfSymbolMapper.resolveTouchBarDisplay(item.item.title, item.item.symbol)
            } else null
            Row(
                modifier = Modifier
                    .then(if (vertical) Modifier.fillMaxWidth() else Modifier.width(152.dp))
                    .height(36.dp)
                    .clip(CircleShape)
                    .background(VeilColors.TouchBarButton)
                    .border(0.6.dp, VeilColors.TouchBarStroke, CircleShape)
                    .padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                when (leadingSpec) {
                    is SfSymbolMapper.TouchBarDisplaySpec.IconOnly -> Icon(
                        imageVector = leadingSpec.icon,
                        contentDescription = leadingSpec.contentDescription,
                        tint = VeilColors.PrimaryTitle.copy(alpha = 0.85f),
                        modifier = Modifier.size(14.dp),
                    )
                    is SfSymbolMapper.TouchBarDisplaySpec.IconAndLabel -> Icon(
                        imageVector = leadingSpec.icon,
                        contentDescription = leadingSpec.label,
                        tint = VeilColors.PrimaryTitle.copy(alpha = 0.85f),
                        modifier = Modifier.size(14.dp),
                    )
                    is SfSymbolMapper.TouchBarDisplaySpec.LabelOnly -> Text(
                        text = leadingSpec.label,
                        color = VeilColors.PrimaryTitle.copy(alpha = 0.85f),
                        fontSize = 11.5.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    is SfSymbolMapper.TouchBarDisplaySpec.FallbackIcon -> Icon(
                        imageVector = leadingSpec.icon,
                        contentDescription = leadingSpec.contentDescription,
                        tint = VeilColors.PrimaryTitle.copy(alpha = 0.65f),
                        modifier = Modifier.size(10.dp),
                    )
                    null -> Unit
                }
                Slider(
                    value = sliderVal,
                    onValueChange = {
                        sliderVal = it
                        onChangeSlider(pid, item.item.path, it.toDouble())
                    },
                    colors = SliderDefaults.colors(
                        thumbColor = Color.White,
                        activeTrackColor = VeilColors.ActiveBlue,
                        inactiveTrackColor = Color.White.copy(alpha = 0.24f),
                    ),
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }
}

@Composable
private fun TouchBarSegmentedCluster(
    buttons: List<TouchBarButton>,
    vertical: Boolean,
    onPress: (List<Int>) -> Unit,
) {
    val clusterShape = if (vertical) RoundedCornerShape(18.dp) else CircleShape
    if (vertical) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(clusterShape)
                .background(VeilColors.TouchBarButton)
                .border(0.6.dp, VeilColors.TouchBarStroke, clusterShape),
        ) {
            buttons.forEachIndexed { idx, btn ->
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(36.dp)
                        .background(if (btn.isSelected) VeilColors.TouchBarSegmentSelected else Color.Transparent)
                        .alpha(if (btn.isEnabled) 1f else 0.42f)
                        .veilClickable(VeilPressStyle.CONTROL, enabled = btn.isEnabled) { onPress(btn.path) }
                        .padding(horizontal = 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    TouchBarButtonLabel(btn)
                }
                if (idx < buttons.lastIndex) {
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 8.dp)
                            .height(0.5.dp)
                            .background(Color.White.copy(alpha = 0.16f)),
                    )
                }
            }
        }
    } else {
        Row(
            modifier = Modifier
                .height(36.dp)
                .clip(clusterShape)
                .background(VeilColors.TouchBarButton)
                .border(0.6.dp, VeilColors.TouchBarStroke, clusterShape),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            buttons.forEachIndexed { idx, btn ->
                Box(
                    modifier = Modifier
                        .height(36.dp)
                        .background(if (btn.isSelected) VeilColors.TouchBarSegmentSelected else Color.Transparent)
                        .alpha(if (btn.isEnabled) 1f else 0.42f)
                        .veilClickable(VeilPressStyle.CONTROL, enabled = btn.isEnabled) { onPress(btn.path) }
                        .padding(horizontal = 11.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    TouchBarButtonLabel(btn)
                }
                if (idx < buttons.lastIndex) {
                    Box(
                        Modifier
                            .width(0.5.dp)
                            .height(20.dp)
                            .background(Color.White.copy(alpha = 0.16f)),
                    )
                }
            }
        }
    }
}

@Composable
private fun TouchBarButtonChip(
    btn: TouchBarButton,
    fullWidth: Boolean,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .then(if (fullWidth) Modifier.fillMaxWidth() else Modifier)
            .height(36.dp)
            .clip(CircleShape)
            .background(if (btn.isSelected) VeilColors.TouchBarButtonSelected else VeilColors.TouchBarButton)
            .border(
                width = 0.6.dp,
                color = if (btn.isSelected) VeilColors.TouchBarStrokeSelected else VeilColors.TouchBarStroke,
                shape = CircleShape,
            )
            .alpha(if (btn.isEnabled) 1f else 0.42f)
            .veilClickable(VeilPressStyle.CONTROL, enabled = btn.isEnabled, onClick = onClick)
            .padding(horizontal = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        TouchBarButtonLabel(btn)
    }
}

@Composable
private fun TouchBarButtonLabel(btn: TouchBarButton) {
    val contentTint = if (btn.isEnabled) VeilColors.PrimaryTitle else VeilColors.PrimaryTitle.copy(alpha = 0.42f)
    val display = SfSymbolMapper.resolveTouchBarDisplay(title = btn.title, symbol = btn.symbol)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        btn.color?.let { rgb ->
            val color = Color(
                red = ((rgb shr 16) and 0xFFu).toInt() / 255f,
                green = ((rgb shr 8) and 0xFFu).toInt() / 255f,
                blue = (rgb and 0xFFu).toInt() / 255f,
                alpha = 1f,
            )
            Box(
                Modifier
                    .size(12.dp)
                    .clip(CircleShape)
                    .background(color)
                    .border(0.6.dp, Color.White.copy(alpha = 0.45f), CircleShape),
            )
        }
        when (display) {
            is SfSymbolMapper.TouchBarDisplaySpec.IconOnly -> {
                Icon(
                    imageVector = display.icon,
                    contentDescription = display.contentDescription,
                    tint = contentTint,
                    modifier = Modifier.size(16.dp),
                )
            }
            is SfSymbolMapper.TouchBarDisplaySpec.IconAndLabel -> {
                Icon(
                    imageVector = display.icon,
                    contentDescription = null,
                    tint = contentTint,
                    modifier = Modifier.size(15.dp),
                )
                Text(
                    text = display.label,
                    color = contentTint,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            is SfSymbolMapper.TouchBarDisplaySpec.LabelOnly -> {
                Text(
                    text = display.label,
                    color = contentTint,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            is SfSymbolMapper.TouchBarDisplaySpec.FallbackIcon -> {
                Icon(
                    imageVector = display.icon,
                    contentDescription = display.contentDescription,
                    tint = contentTint.copy(alpha = 0.78f),
                    modifier = Modifier.size(10.dp),
                )
            }
        }
    }
}
