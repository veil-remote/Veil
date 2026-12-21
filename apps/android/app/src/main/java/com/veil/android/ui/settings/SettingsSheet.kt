package com.veil.android.ui.settings

import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Cloud
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.RestartAlt
import androidx.compose.material.icons.rounded.UnfoldMore
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.BuildConfig
import com.veil.android.network.CloudflareAuthKind
import com.veil.android.network.CloudflareOAuth
import com.veil.android.network.CloudflareRemoteService
import com.veil.android.network.CloudflareUiState
import com.veil.android.network.EmbeddedTailnetState
import com.veil.android.network.SystemTailscaleStatus
import com.veil.android.network.TailnetService
import com.veil.android.network.TailnetUiState
import com.veil.android.storage.AppSettings
import com.veil.android.storage.AudioQualityPreference
import com.veil.android.storage.DisplayPreset
import com.veil.android.storage.InputMode
import com.veil.android.storage.TrustedHost
import com.veil.android.storage.VideoScaleMode
import com.veil.android.ui.components.VeilBottomCardOverlay
import com.veil.android.ui.components.VeilConfirmBottomCard
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.components.veilElasticOverscroll
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.protocol.AudioDeliveryMode
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs

private enum class SettingsRoute(val title: String) {
    MAIN("设置"),
    GESTURE_GUIDE("手势指南"),
    TAILSCALE("Tailscale"),
    CLOUDFLARE("Cloudflare"),
    ADVANCED("高级"),
    DIAGNOSTICS("关于与诊断"),
}

private val GroupBg = Color(0xFF28282B)
private val DividerColor = Color.White.copy(alpha = 0.08f)

/**
 * Full iOS-parity Settings bottom card with animated subpage navigation:
 * - Main (`操控` / `显示与声音` / `互联` / `高级` & `关于与诊断`)
 * - Gesture Guide (`GestureIllustrationView` + 6+6 gesture rows)
 * - Tailscale (System/Proxy interface detection + embedded Rust userspace Tailnet)
 * - Advanced (`音频调优` / `显示与输入` / `设备独立操作方式` / `调试悬浮层` / `Android 兼容`)
 * - About & Diagnostics (Protocol, paired count, Tailscale status, full P-256 fingerprint copy)
 */
@Composable
fun SettingsSheet(
    visible: Boolean = true,
    settings: AppSettings,
    hosts: List<TrustedHost> = emptyList(),
    deviceFingerprint: String = "",
    tailnetService: TailnetService? = null,
    cloudflareService: CloudflareRemoteService? = null,
    openCloudflareSeq: Long = 0L,
    initialOpenCloudflare: Boolean = false,
    onSetInputMode: (InputMode) -> Unit,
    onSetTrackpadSensitivity: (Float) -> Unit,
    onSetNaturalScrolling: (Boolean) -> Unit,
    onSetVideoScaleMode: (VideoScaleMode) -> Unit,
    onSetMuteHostAudio: (Boolean) -> Unit,
    onSetAudioDeliveryMode: (AudioDeliveryMode) -> Unit,
    onSetPreferredAudioProfile: (AudioQualityPreference) -> Unit,
    onSetAllowAudioMixWithOthers: (Boolean) -> Unit,
    onSetDefaultDisplayPreset: (DisplayPreset) -> Unit,
    onSetAdaptiveDataSaver: (Boolean) -> Unit,
    onSetAutoShowKeyboard: (Boolean) -> Unit,
    onSetClipboardSync: (Boolean) -> Unit,
    onSetHostInteractionMode: (String, InputMode?) -> Unit,
    onSetStreamQualityHud: (Boolean) -> Unit,
    onSetAudioDiagnosticsStrip: (Boolean) -> Unit,
    onSetSurfaceViewFallback: (Boolean) -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var route by remember { mutableStateOf(SettingsRoute.MAIN) }
    var showTailscaleLogoutConfirm by remember { mutableStateOf(false) }
    var showCloudflareLogoutConfirm by remember { mutableStateOf(false) }

    val tailnetState = if (tailnetService != null) {
        tailnetService.state.collectAsState().value
    } else {
        TailnetUiState()
    }
    val cloudflareState = if (cloudflareService != null) {
        cloudflareService.state.collectAsState().value
    } else {
        CloudflareUiState()
    }

    LaunchedEffect(visible, openCloudflareSeq, initialOpenCloudflare) {
        if (!visible) {
            route = SettingsRoute.MAIN
        } else {
            tailnetService?.refreshSystemInterfaces()
            if (initialOpenCloudflare) {
                route = SettingsRoute.CLOUDFLARE
            }
            if (cloudflareService?.state?.value?.isSignedIn == true) {
                cloudflareService.refreshAll(forceUsage = false)
            }
        }
    }

    VeilBottomCardOverlay(
        visible = visible,
        onDismiss = onDismiss,
        dismissible = route == SettingsRoute.MAIN,
        compactCard = false,
        maxHeightFractionPortrait = 0.88f,
        maxHeightFractionLandscape = 0.94f,
    ) { _, _ ->
        BackHandler(enabled = visible && route != SettingsRoute.MAIN) { route = SettingsRoute.MAIN }
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 12.dp),
        ) {
            // Header Bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                if (route != SettingsRoute.MAIN) {
                    Row(
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(GroupBg)
                            .veilClickable(VeilPressStyle.CONTROL) { route = SettingsRoute.MAIN }
                            .padding(start = 6.dp, end = 12.dp, top = 6.dp, bottom = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowLeft,
                            contentDescription = "返回",
                            tint = VeilColors.systemBlue(true),
                            modifier = Modifier.size(18.dp),
                        )
                        Text("设置", color = VeilColors.systemBlue(true), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                    }
                } else {
                    Spacer(Modifier.width(56.dp))
                }

                Text(
                    text = route.title,
                    color = VeilColors.primaryText(true),
                    fontSize = 16.5.sp,
                    fontWeight = FontWeight.SemiBold,
                )

                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(GroupBg)
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onDismiss)
                        .padding(horizontal = 14.dp, vertical = 6.dp),
                ) {
                    Text(
                        text = "完成",
                        color = VeilColors.systemBlue(true),
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }

            Spacer(Modifier.height(6.dp))

            AnimatedContent(
                targetState = route,
                transitionSpec = {
                    val forward = targetState != SettingsRoute.MAIN
                    val enterSlide = if (forward) {
                        slideInHorizontally(VeilMotion.interactiveOffsetSpring) { it / 3 }
                    } else {
                        slideInHorizontally(VeilMotion.interactiveOffsetSpring) { -it / 3 }
                    }
                    val exitSlide = if (forward) {
                        slideOutHorizontally(VeilMotion.dismissOffsetSpring) { -it / 4 }
                    } else {
                        slideOutHorizontally(VeilMotion.dismissOffsetSpring) { it / 4 }
                    }
                    (enterSlide + fadeIn(VeilMotion.interactiveSpring)) togetherWith
                        (exitSlide + fadeOut(VeilMotion.dismissSpring))
                },
                label = "settingsRoute",
            ) { page ->
                when (page) {
                    SettingsRoute.MAIN -> MainSettingsPage(
                        settings = settings,
                        tailnetState = tailnetState,
                        cloudflareState = cloudflareState,
                        onSetInputMode = onSetInputMode,
                        onSetTrackpadSensitivity = onSetTrackpadSensitivity,
                        onSetNaturalScrolling = onSetNaturalScrolling,
                        onSetVideoScaleMode = onSetVideoScaleMode,
                        onSetMuteHostAudio = onSetMuteHostAudio,
                        onNavigate = { route = it },
                    )
                    SettingsRoute.GESTURE_GUIDE -> GestureGuidePage(
                        initialMode = settings.inputMode,
                        naturalScrolling = settings.isNaturalScrollingEnabled,
                    )
                    SettingsRoute.TAILSCALE -> TailscaleSettingsPage(
                        tailnetState = tailnetState,
                        tailnetService = tailnetService,
                        onRequestLogout = { showTailscaleLogoutConfirm = true },
                    )
                    SettingsRoute.CLOUDFLARE -> CloudflareSettingsPage(
                        state = cloudflareState,
                        service = cloudflareService,
                        onRequestLogout = { showCloudflareLogoutConfirm = true },
                    )
                    SettingsRoute.ADVANCED -> AdvancedSettingsPage(
                        settings = settings,
                        hosts = hosts,
                        onSetAudioDeliveryMode = onSetAudioDeliveryMode,
                        onSetPreferredAudioProfile = onSetPreferredAudioProfile,
                        onSetAllowAudioMixWithOthers = onSetAllowAudioMixWithOthers,
                        onSetDefaultDisplayPreset = onSetDefaultDisplayPreset,
                        onSetAdaptiveDataSaver = onSetAdaptiveDataSaver,
                        onSetAutoShowKeyboard = onSetAutoShowKeyboard,
                        onSetClipboardSync = onSetClipboardSync,
                        onSetHostInteractionMode = onSetHostInteractionMode,
                        onSetStreamQualityHud = onSetStreamQualityHud,
                        onSetAudioDiagnosticsStrip = onSetAudioDiagnosticsStrip,
                        onSetSurfaceViewFallback = onSetSurfaceViewFallback,
                    )
                    SettingsRoute.DIAGNOSTICS -> DiagnosticsSettingsPage(
                        pairedCount = hosts.size,
                        tailnetState = tailnetState,
                        deviceFingerprint = deviceFingerprint,
                    )
                }
            }
        }
    }

    VeilConfirmBottomCard(
        visible = showTailscaleLogoutConfirm,
        title = "退出内置 Tailscale 节点？",
        message = "退出后将清除本机保存的内置节点状态，需要重新登录才能通过内置节点直连。",
        confirmLabel = "退出节点",
        destructive = true,
        onConfirm = {
            showTailscaleLogoutConfirm = false
            tailnetService?.logout()
        },
        onDismiss = { showTailscaleLogoutConfirm = false },
    )

    VeilConfirmBottomCard(
        visible = showCloudflareLogoutConfirm,
        title = "退出 Cloudflare 登录？",
        message = "退出后将清除本机保存的 Cloudflare 授权凭证与 D1 信箱缓存，需重新登录才能通过 Cloudflare 远程连接。",
        confirmLabel = "退出登录",
        destructive = true,
        onConfirm = {
            showCloudflareLogoutConfirm = false
            scope.launch { cloudflareService?.signOut() }
        },
        onDismiss = { showCloudflareLogoutConfirm = false },
    )
}

@Composable
private fun MainSettingsPage(
    settings: AppSettings,
    tailnetState: TailnetUiState,
    cloudflareState: CloudflareUiState,
    onSetInputMode: (InputMode) -> Unit,
    onSetTrackpadSensitivity: (Float) -> Unit,
    onSetNaturalScrolling: (Boolean) -> Unit,
    onSetVideoScaleMode: (VideoScaleMode) -> Unit,
    onSetMuteHostAudio: (Boolean) -> Unit,
    onNavigate: (SettingsRoute) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .veilElasticOverscroll(Orientation.Vertical)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        // Section 1: 操控
        SettingsSection(title = "操控") {
            Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp)) {
                Text("操作方式", color = VeilColors.primaryText(true), fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
                Spacer(Modifier.height(10.dp))
                SegmentedRow(
                    options = listOf(InputMode.TOUCHSCREEN to "触摸", InputMode.TRACKPAD to "触控板"),
                    selected = settings.inputMode,
                    onSelect = onSetInputMode,
                )
            }
            SettingsDivider()
            Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("触控板灵敏度", color = VeilColors.primaryText(true), fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = AppSettings.sensitivityTierLabel(settings.trackpadSensitivity),
                            color = VeilColors.secondaryText(true),
                            fontSize = 12.5.sp,
                        )
                        if (abs(settings.trackpadSensitivity - AppSettings.DEFAULT_SENSITIVITY) >= 0.03f) {
                            Box(
                                modifier = Modifier
                                    .size(24.dp)
                                    .clip(CircleShape)
                                    .background(Color.White.copy(alpha = 0.09f))
                                    .veilClickable(VeilPressStyle.COMPACT_ICON) {
                                        onSetTrackpadSensitivity(AppSettings.DEFAULT_SENSITIVITY)
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.RestartAlt,
                                    contentDescription = "重置为 1.0x",
                                    tint = VeilColors.systemBlue(true),
                                    modifier = Modifier.size(15.dp),
                                )
                            }
                        }
                    }
                }
                Spacer(Modifier.height(4.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text("慢", color = VeilColors.secondaryText(true), fontSize = 12.sp)
                    Slider(
                        value = settings.trackpadSensitivity,
                        onValueChange = { onSetTrackpadSensitivity(AppSettings.snapSensitivity(it)) },
                        valueRange = AppSettings.MIN_SENSITIVITY..AppSettings.MAX_SENSITIVITY,
                        colors = SliderDefaults.colors(
                            thumbColor = Color.White,
                            activeTrackColor = VeilColors.systemBlue(true),
                            inactiveTrackColor = Color.White.copy(alpha = 0.16f),
                        ),
                        modifier = Modifier.weight(1f),
                    )
                    Text("快", color = VeilColors.secondaryText(true), fontSize = 12.sp)
                }
            }
            SettingsDivider()
            SwitchRow(
                label = "自然滚动方向",
                checked = settings.isNaturalScrollingEnabled,
                onCheckedChange = onSetNaturalScrolling,
            )
            SettingsDivider()
            NavigationRow(
                label = "手势指南",
                value = settings.inputMode.shortLabel,
                onClick = { onNavigate(SettingsRoute.GESTURE_GUIDE) },
            )
        }

        // Section 2: 显示与声音
        SettingsSection(title = "显示与声音") {
            PickerRow(
                label = "画面适配",
                selectedTitle = settings.videoScaleMode.displayTitle,
                options = VideoScaleMode.entries.map { it to it.displayTitle },
                selected = settings.videoScaleMode,
                onSelect = onSetVideoScaleMode,
            )
            SettingsDivider()
            SwitchRow(
                label = "远程时静音 Mac",
                checked = settings.muteHostAudio,
                onCheckedChange = onSetMuteHostAudio,
            )
        }

        // Section 3: 互联
        SettingsSection(title = "互联") {
            NavigationRow(
                label = "Tailscale",
                value = tailnetState.channelSummary,
                onClick = { onNavigate(SettingsRoute.TAILSCALE) },
            )
            SettingsDivider()
            NavigationRow(
                label = "Cloudflare",
                value = cloudflareState.settingsSummaryText,
                valueColor = if (cloudflareState.hasMailbox) VeilColors.OnlineGreenList else VeilColors.secondaryText(true),
                onClick = { onNavigate(SettingsRoute.CLOUDFLARE) },
            )
        }

        // Section 4: 二级页入口
        SettingsSection {
            NavigationRow(
                label = "高级",
                value = null,
                onClick = { onNavigate(SettingsRoute.ADVANCED) },
            )
            SettingsDivider()
            NavigationRow(
                label = "关于与诊断",
                value = null,
                onClick = { onNavigate(SettingsRoute.DIAGNOSTICS) },
            )
        }

        Spacer(Modifier.height(6.dp))
    }
}

@Composable
private fun GestureGuidePage(
    initialMode: InputMode,
    naturalScrolling: Boolean,
) {
    var guideMode by remember(initialMode) { mutableStateOf(initialMode) }
    val items = remember(guideMode) { GestureGuideItem.itemsFor(guideMode) }
    var selectedItem by remember(guideMode) { mutableStateOf(items.first()) }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .veilElasticOverscroll(Orientation.Vertical)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        SegmentedRow(
            options = listOf(InputMode.TOUCHSCREEN to "触摸", InputMode.TRACKPAD to "触控板"),
            selected = guideMode,
            onSelect = { guideMode = it },
        )

        GestureIllustrationView(
            item = selectedItem,
            naturalScrolling = naturalScrolling,
        )

        SettingsSection {
            items.forEachIndexed { idx, item ->
                val isSelected = item == selectedItem
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(if (isSelected) Color.White.copy(alpha = 0.06f) else Color.Transparent)
                        .veilClickable(VeilPressStyle.ROW) { selectedItem = item }
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = item.title,
                            color = VeilColors.primaryText(true),
                            fontSize = 14.5.sp,
                            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                        )
                        if (isSelected) {
                            Box(
                                modifier = Modifier
                                    .size(7.dp)
                                    .clip(CircleShape)
                                    .background(VeilColors.systemBlue(true)),
                            )
                        }
                    }
                    if (isSelected) {
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = item.subtitle,
                            color = VeilColors.secondaryText(true),
                            fontSize = 12.5.sp,
                            lineHeight = 18.sp,
                        )
                    }
                }
                if (idx < items.lastIndex) SettingsDivider()
            }
        }

        Text(
            text = if (guideMode == InputMode.TOUCHSCREEN) {
                "提示：在触摸模式下，单指滑动用于滚动网页与文档；需要移动窗口或框选文字请长按 0.5 秒后拖动。"
            } else {
                "提示：触控板模式下可随时在「设置 → 操控」调整光标灵敏度与自然滚动方向。"
            },
            color = VeilColors.secondaryText(true),
            fontSize = 12.sp,
            lineHeight = 17.sp,
            modifier = Modifier.padding(horizontal = 6.dp),
        )
        Spacer(Modifier.height(6.dp))
    }
}

@Composable
private fun TailscaleSettingsPage(
    tailnetState: TailnetUiState,
    tailnetService: TailnetService?,
    onRequestLogout: () -> Unit,
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    var showAuthKeyForm by remember { mutableStateOf(false) }
    var controlUrl by remember { mutableStateOf("") }
    var authKey by remember { mutableStateOf("") }
    var copiedLabel by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(copiedLabel) {
        if (copiedLabel != null) {
            delay(1_500L)
            copiedLabel = null
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .veilElasticOverscroll(Orientation.Vertical)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        // Channel overview
        SettingsSection(title = "通道概览") {
            InfoRow("当前状态", tailnetState.channelSummary)
            SettingsDivider()
            Text(
                text = tailnetState.activeRouteDescription,
                color = VeilColors.secondaryText(true),
                fontSize = 12.5.sp,
                lineHeight = 18.sp,
                modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
            )
        }

        // System / Proxy channel
        SettingsSection(
            title = "系统 / 代理通道",
            trailing = {
                Icon(
                    imageVector = Icons.Rounded.Refresh,
                    contentDescription = "刷新",
                    tint = VeilColors.systemBlue(true),
                    modifier = Modifier
                        .size(18.dp)
                        .clip(CircleShape)
                        .veilClickable(VeilPressStyle.COMPACT_ICON) {
                            tailnetService?.refreshSystemInterfaces()
                        },
                )
            },
        ) {
            when (val sys = tailnetState.systemStatus) {
                SystemTailscaleStatus.Unavailable -> {
                    InfoRow("检测结果", "未检测到系统 Tailscale 接口")
                }
                is SystemTailscaleStatus.DirectVpn -> {
                    InfoRow("接口", sys.interfaceName)
                    sys.ipv4?.let { ip ->
                        SettingsDivider()
                        CopyableInfoRow("IPv4", ip, copied = copiedLabel == "sys4") {
                            clipboard.setText(AnnotatedString(ip))
                            copiedLabel = "sys4"
                        }
                    }
                    sys.ipv6?.let { ip6 ->
                        SettingsDivider()
                        CopyableInfoRow("IPv6", ip6, copied = copiedLabel == "sys6") {
                            clipboard.setText(AnnotatedString(ip6))
                            copiedLabel = "sys6"
                        }
                    }
                }
                is SystemTailscaleStatus.ProxyTun -> {
                    InfoRow("代理接口", sys.interfaceName)
                    SettingsDivider()
                    CopyableInfoRow("Fake-IP", sys.ipv4, copied = copiedLabel == "proxy") {
                        clipboard.setText(AnnotatedString(sys.ipv4))
                        copiedLabel = "proxy"
                    }
                }
            }
        }

        // Embedded userspace Tailnet node
        SettingsSection(title = "应用内内置节点") {
            when (val emb = tailnetState.embeddedState) {
                EmbeddedTailnetState.SignedOut -> {
                    InfoRow("节点状态", "未登录")
                    SettingsDivider()
                    InfoRow("主机名", tailnetState.hostname)
                    SettingsDivider()
                    ActionRow("使用浏览器登录 Tailscale", VeilColors.systemBlue(true)) {
                        tailnetService?.startBrowserLogin(controlUrl) { url ->
                            runCatching {
                                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                            }
                        }
                    }
                    SettingsDivider()
                    ActionRow(
                        if (showAuthKeyForm) "收起 Auth Key / Headscale 登录" else "使用 Auth Key / 自建 Headscale 登录",
                        VeilColors.primaryText(true),
                    ) { showAuthKeyForm = !showAuthKeyForm }
                }
                is EmbeddedTailnetState.SigningIn -> {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = VeilColors.systemBlue(true),
                        )
                        Text(
                            text = if (emb.authUrl != null) "请在浏览器中完成授权…" else "正在请求授权链接…",
                            color = VeilColors.primaryText(true),
                            fontSize = 14.sp,
                        )
                    }
                    emb.authUrl?.let { url ->
                        SettingsDivider()
                        ActionRow("重新打开授权浏览器", VeilColors.systemBlue(true)) {
                            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                        }
                    }
                    SettingsDivider()
                    ActionRow("取消登录", VeilColors.ErrorRedList) {
                        tailnetService?.cancelBrowserLogin()
                    }
                }
                EmbeddedTailnetState.Connecting -> {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = VeilColors.systemBlue(true),
                        )
                        Text("正在连接内置 Tailscale 节点…", color = VeilColors.primaryText(true), fontSize = 14.sp)
                    }
                }
                is EmbeddedTailnetState.Connected -> {
                    InfoRow("节点状态", "已在线", valueColor = VeilColors.OnlineGreenList)
                    if (emb.account.isNotBlank()) {
                        SettingsDivider()
                        InfoRow("账号", emb.account)
                    }
                    if (emb.ipv4.isNotBlank()) {
                        SettingsDivider()
                        CopyableInfoRow("节点 IP", emb.ipv4, copied = copiedLabel == "embIp") {
                            clipboard.setText(AnnotatedString(emb.ipv4))
                            copiedLabel = "embIp"
                        }
                    }
                    SettingsDivider()
                    InfoRow("主机名", emb.hostname)
                    SettingsDivider()
                    InfoRow("DERP / 在线节点", "DERP ${emb.preferredDerp} · ${emb.peerCount} 台")
                    if (emb.error.isNotBlank()) {
                        SettingsDivider()
                        Text(
                            text = emb.error,
                            color = VeilColors.ErrorRedList,
                            fontSize = 12.sp,
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                        )
                    }
                    SettingsDivider()
                    ActionRow("退出内置节点", VeilColors.ErrorRedList, onClick = onRequestLogout)
                }
                is EmbeddedTailnetState.Error -> {
                    InfoRow("节点状态", "连接异常", valueColor = VeilColors.ErrorRedList)
                    SettingsDivider()
                    Text(
                        text = emb.message,
                        color = VeilColors.ErrorRedList,
                        fontSize = 12.5.sp,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                    )
                    SettingsDivider()
                    ActionRow("使用浏览器重新登录", VeilColors.systemBlue(true)) {
                        tailnetService?.startBrowserLogin(controlUrl) { url ->
                            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                        }
                    }
                    SettingsDivider()
                    ActionRow("清除节点状态", VeilColors.ErrorRedList, onClick = onRequestLogout)
                }
            }

            if (showAuthKeyForm && tailnetState.embeddedState is EmbeddedTailnetState.SignedOut) {
                SettingsDivider()
                Column(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    DarkTextField(
                        value = controlUrl,
                        onValueChange = { controlUrl = it },
                        placeholder = "控制服务器 URL（可选，默认 Tailscale 官方）",
                    )
                    DarkTextField(
                        value = authKey,
                        onValueChange = { authKey = it },
                        placeholder = "Auth Key（tskey-auth-...）",
                    )
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(40.dp)
                            .clip(CircleShape)
                            .background(
                                if (authKey.isNotBlank()) VeilColors.systemBlue(true)
                                else VeilColors.systemBlue(true).copy(alpha = 0.4f),
                            )
                            .veilClickable(VeilPressStyle.CONTROL, enabled = authKey.isNotBlank()) {
                                tailnetService?.loginWithAuthKey(authKey, controlUrl)
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        Text("使用 Auth Key 登录", color = Color.White, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
        Spacer(Modifier.height(6.dp))
    }
}

@Composable
private fun CloudflareSettingsPage(
    state: CloudflareUiState,
    service: CloudflareRemoteService?,
    onRequestLogout: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var apiTokenDraft by remember { mutableStateOf("") }
    var showTokenFallback by remember { mutableStateOf(false) }
    var showPermissions by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        if (state.isSignedIn) {
            service?.refreshAll(forceUsage = false)
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .veilElasticOverscroll(Orientation.Vertical)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        if (!state.isSignedIn) {
            SettingsSection(
                title = "Cloudflare 远程连接",
                footer = CloudflareOAuth.FREE_TIER_SUMMARY,
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text(
                        text = "通过您自己的 Cloudflare 账号建立 P2P 打洞或 TURN 加密中转通道。请确保 Mac 端也已登录同一个 Cloudflare 账号并开启「远程连接」注册主机。",
                        color = VeilColors.secondaryText(true),
                        fontSize = 13.5.sp,
                        lineHeight = 19.sp,
                    )

                    if (!state.lastError.isNullOrBlank()) {
                        Row(
                            verticalAlignment = Alignment.Top,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.WarningAmber,
                                contentDescription = null,
                                tint = VeilColors.ErrorRedList,
                                modifier = Modifier.size(16.dp).padding(top = 2.dp),
                            )
                            Text(
                                text = state.lastError,
                                color = VeilColors.ErrorRedList,
                                fontSize = 12.5.sp,
                                lineHeight = 18.sp,
                            )
                        }
                    }

                    if (state.isOAuthConfigured) {
                        val isOAuthLoading = state.authenticatingKind == CloudflareAuthKind.OAUTH
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(46.dp)
                                .clip(CircleShape)
                                .background(
                                    if (state.isAuthenticating && !isOAuthLoading) {
                                        VeilColors.systemBlue(true).copy(alpha = 0.45f)
                                    } else {
                                        VeilColors.systemBlue(true)
                                    },
                                )
                                .veilClickable(
                                    VeilPressStyle.CONTROL,
                                    enabled = !state.isAuthenticating && service != null,
                                ) {
                                    val url = service?.beginOAuthSignIn()
                                    if (!url.isNullOrBlank()) {
                                        runCatching {
                                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                                        }
                                    }
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                if (isOAuthLoading) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(15.dp),
                                        strokeWidth = 2.dp,
                                        color = Color.White,
                                    )
                                } else {
                                    Icon(
                                        imageVector = Icons.Rounded.Key,
                                        contentDescription = null,
                                        tint = Color.White,
                                        modifier = Modifier.size(16.dp),
                                    )
                                }
                                Text(
                                    text = if (isOAuthLoading) "等待浏览器授权…" else "使用 Cloudflare 账号登录",
                                    color = Color.White,
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.SemiBold,
                                )
                            }
                        }

                        if (isOAuthLoading) {
                            ActionRow("取消授权", VeilColors.secondaryText(true)) {
                                service?.cancelOAuthSignIn()
                            }
                        }

                        Text(
                            text = "点击后将打开 Cloudflare 官方授权页，授权完成后自动返回 Veil。",
                            color = VeilColors.secondaryText(true),
                            fontSize = 12.sp,
                            lineHeight = 16.sp,
                        )

                        SettingsDivider()

                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .veilClickable(VeilPressStyle.ROW) { showTokenFallback = !showTokenFallback }
                                .padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(
                                text = "使用 API 令牌登录（备用）",
                                color = VeilColors.systemBlue(true),
                                fontSize = 13.5.sp,
                                fontWeight = FontWeight.Medium,
                            )
                            Icon(
                                imageVector = if (showTokenFallback) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                                contentDescription = null,
                                tint = VeilColors.secondaryText(true),
                                modifier = Modifier.size(18.dp),
                            )
                        }

                        if (showTokenFallback) {
                            CloudflareApiTokenForm(
                                tokenDraft = apiTokenDraft,
                                onTokenChange = { apiTokenDraft = it },
                                isOAuthConfigured = true,
                                state = state,
                                onSubmit = {
                                    val token = apiTokenDraft.trim()
                                    apiTokenDraft = ""
                                    scope.launch { service?.signInWithApiToken(token) }
                                },
                            )
                        }
                    } else {
                        Row(
                            verticalAlignment = Alignment.Top,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Info,
                                contentDescription = null,
                                tint = VeilColors.systemBlue(true),
                                modifier = Modifier.size(16.dp).padding(top = 2.dp),
                            )
                            Text(
                                text = "当前构建未内置 OAuth 客户端配置，请使用 Cloudflare API 令牌（Token）直接登录。",
                                color = VeilColors.secondaryText(true),
                                fontSize = 12.5.sp,
                                lineHeight = 17.sp,
                            )
                        }
                        CloudflareApiTokenForm(
                            tokenDraft = apiTokenDraft,
                            onTokenChange = { apiTokenDraft = it },
                            isOAuthConfigured = false,
                            state = state,
                            onSubmit = {
                                val token = apiTokenDraft.trim()
                                apiTokenDraft = ""
                                scope.launch { service?.signInWithApiToken(token) }
                            },
                        )
                    }
                }
            }

            // Collapsible permissions explanation
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .veilClickable(VeilPressStyle.ROW) { showPermissions = !showPermissions }
                        .padding(horizontal = 6.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "授权用途说明",
                        color = VeilColors.secondaryText(true),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                    )
                    Icon(
                        imageVector = if (showPermissions) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                        contentDescription = null,
                        tint = VeilColors.secondaryText(true),
                        modifier = Modifier.size(16.dp),
                    )
                }
                if (showPermissions) {
                    SettingsSection {
                        CloudflarePermissionRow(
                            "Account Settings:Read（必需）",
                            "识别所属 Cloudflare 账号，定位与 Mac 端同一账号下的远程信箱。",
                        )
                        SettingsDivider()
                        CloudflarePermissionRow(
                            "D1:Edit（必需）",
                            "读取 Mac 注册的主机地址与 TURN 中继凭据并收发 ICE 信令；Veil 不会创建 D1 数据库或 TURN 密钥。",
                        )
                        SettingsDivider()
                        CloudflarePermissionRow(
                            "Account Analytics:Read（可选）",
                            "仅用于在设置页展示 D1 与 TURN 用量统计，未授权不影响远程连接。",
                        )
                        if (state.isOAuthConfigured) {
                            SettingsDivider()
                            CloudflarePermissionRow(
                                "保持登录状态（OAuth）",
                                "自动续期访问凭证，避免每小时重新授权。",
                            )
                        }
                    }
                }
            }
        } else {
            // Signed-in view
            SettingsSection(
                title = "账号与信箱",
                trailing = {
                    if (state.isRefreshing) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(15.dp),
                            strokeWidth = 2.dp,
                            color = VeilColors.systemBlue(true),
                        )
                    } else {
                        Icon(
                            imageVector = Icons.Rounded.Refresh,
                            contentDescription = "刷新",
                            tint = VeilColors.systemBlue(true),
                            modifier = Modifier
                                .size(18.dp)
                                .clip(CircleShape)
                                .veilClickable(VeilPressStyle.COMPACT_ICON) {
                                    scope.launch { service?.refreshAll(forceUsage = true) }
                                },
                        )
                    }
                },
            ) {
                InfoRow(
                    label = "认证方式",
                    value = if (state.authKind == CloudflareAuthKind.OAUTH) "Cloudflare 账号（OAuth）" else "API 令牌",
                )
                state.account?.let { currentAccount ->
                    SettingsDivider()
                    if (state.accounts.size > 1) {
                        PickerRow(
                            label = "账号名称",
                            selectedTitle = currentAccount.name,
                            options = state.accounts.map { it to it.name },
                            selected = currentAccount,
                            onSelect = { target -> scope.launch { service?.selectAccount(target) } },
                        )
                    } else {
                        InfoRow("账号名称", currentAccount.name)
                    }
                }
                SettingsDivider()
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("D1 信箱（pinnace）", color = VeilColors.primaryText(true), fontSize = 14.sp)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(8.dp)
                                .clip(CircleShape)
                                .background(if (state.hasMailbox) VeilColors.OnlineGreenList else Color(0xFFFF9F0A)),
                        )
                        Text(
                            text = if (state.hasMailbox) "已就绪" else "等待 Mac 创建",
                            color = if (state.hasMailbox) VeilColors.OnlineGreenList else VeilColors.secondaryText(true),
                            fontSize = 13.5.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    }
                }
                if (!state.lastError.isNullOrBlank()) {
                    SettingsDivider()
                    Text(
                        text = state.lastError,
                        color = VeilColors.ErrorRedList,
                        fontSize = 12.5.sp,
                        lineHeight = 17.sp,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                    )
                }
                SettingsDivider()
                ActionRow("退出登录", VeilColors.ErrorRedList, onClick = onRequestLogout)
            }

            SettingsSection(title = "云端发现的 Mac（${state.hosts.size}）") {
                if (state.hosts.isEmpty()) {
                    Text(
                        text = if (state.hasMailbox) {
                            "当前还没有注册到该账号的 Mac，请确认 Mac 端已登录同一个 Cloudflare 账号并开启「远程连接」。"
                        } else {
                            "请先在 Mac 端登录同一个 Cloudflare 账号并开启「远程连接」，Mac 会自动创建「pinnace」D1 信箱并登记地址。"
                        },
                        color = VeilColors.secondaryText(true),
                        fontSize = 13.sp,
                        lineHeight = 18.sp,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                    )
                } else {
                    state.hosts.forEachIndexed { idx, host ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp, vertical = 11.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.DesktopMac,
                                contentDescription = null,
                                tint = VeilColors.systemBlue(true),
                                modifier = Modifier.size(18.dp),
                            )
                            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(
                                    text = host.name,
                                    color = VeilColors.primaryText(true),
                                    fontSize = 14.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    text = if (host.cappedAddresses.isEmpty()) {
                                        "通过 ICE/TURN 远程信令"
                                    } else {
                                        host.cappedAddresses.joinToString(" · ")
                                    },
                                    color = VeilColors.secondaryText(true),
                                    fontSize = 12.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            Text(
                                text = host.key.take(8),
                                color = VeilColors.secondaryText(true).copy(alpha = 0.65f),
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                            )
                        }
                        if (idx < state.hosts.lastIndex) SettingsDivider()
                    }
                }
            }

            SettingsSection(title = "免费额度与用量") {
                SwitchRow(
                    label = "已订阅 Workers Paid 套餐",
                    checked = state.paysForWorkers,
                    onCheckedChange = { service?.setPaysForWorkers(it) },
                )
                val usage = state.usage
                if (usage != null) {
                    usage.meters(state.paysForWorkers).forEach { meter ->
                        SettingsDivider()
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Text(meter.title, color = VeilColors.primaryText(true), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                Text(meter.detailText, color = VeilColors.secondaryText(true), fontSize = 12.sp)
                            }
                            LinearProgressIndicator(
                                progress = { meter.fraction },
                                color = if (meter.fraction > 0.85f) Color(0xFFFF9F0A) else VeilColors.systemBlue(true),
                                trackColor = Color.White.copy(alpha = 0.12f),
                                modifier = Modifier.fillMaxWidth().height(4.dp).clip(CircleShape),
                            )
                            Text(
                                text = meter.summaryText(),
                                color = VeilColors.secondaryText(true),
                                fontSize = 11.5.sp,
                            )
                        }
                    }
                } else if (!state.usageError.isNullOrBlank()) {
                    SettingsDivider()
                    Text(
                        text = state.usageError,
                        color = VeilColors.secondaryText(true),
                        fontSize = 12.sp,
                        lineHeight = 17.sp,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                    )
                }
            }
        }
        Spacer(Modifier.height(6.dp))
    }
}

@Composable
private fun CloudflareApiTokenForm(
    tokenDraft: String,
    onTokenChange: (String) -> Unit,
    isOAuthConfigured: Boolean,
    state: CloudflareUiState,
    onSubmit: () -> Unit,
) {
    val trimmed = tokenDraft.trim()
    val isLoading = state.authenticatingKind == CloudflareAuthKind.API_TOKEN
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("API 令牌（Token）", color = VeilColors.primaryText(true), fontSize = 13.sp, fontWeight = FontWeight.Medium)
        DarkTextField(
            value = tokenDraft,
            onValueChange = onTokenChange,
            placeholder = "粘贴 Cloudflare API Token",
            password = true,
        )
        Text(
            text = "必需权限：Account Settings:Read、D1:Edit；可选权限：Account Analytics:Read（令牌加密保存于 AndroidKeyStore）",
            color = VeilColors.secondaryText(true),
            fontSize = 11.5.sp,
            lineHeight = 16.sp,
        )
        val enabled = trimmed.isNotEmpty() && !state.isAuthenticating
        val bg = when {
            isOAuthConfigured -> Color(0xFF1A1A1D)
            enabled -> VeilColors.systemBlue(true)
            else -> VeilColors.systemBlue(true).copy(alpha = 0.4f)
        }
        val fg = when {
            !enabled && !isLoading -> VeilColors.secondaryText(true).copy(alpha = 0.6f)
            isOAuthConfigured -> VeilColors.systemBlue(true)
            else -> Color.White
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(42.dp)
                .clip(CircleShape)
                .background(bg)
                .veilClickable(VeilPressStyle.CONTROL, enabled = enabled, onClick = onSubmit),
            contentAlignment = Alignment.Center,
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (isLoading) {
                    CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp, color = fg)
                }
                Text(
                    text = if (isLoading) "正在验证…" else "使用 API 令牌登录",
                    color = fg,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }
}

@Composable
private fun CloudflarePermissionRow(title: String, detail: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 11.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = Icons.Rounded.Cloud,
            contentDescription = null,
            tint = VeilColors.systemBlue(true),
            modifier = Modifier.size(16.dp).padding(top = 2.dp),
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = VeilColors.primaryText(true), fontSize = 13.5.sp, fontWeight = FontWeight.Medium)
            Text(detail, color = VeilColors.secondaryText(true), fontSize = 12.sp, lineHeight = 16.sp)
        }
    }
}

@Composable
private fun AdvancedSettingsPage(
    settings: AppSettings,
    hosts: List<TrustedHost>,
    onSetAudioDeliveryMode: (AudioDeliveryMode) -> Unit,
    onSetPreferredAudioProfile: (AudioQualityPreference) -> Unit,
    onSetAllowAudioMixWithOthers: (Boolean) -> Unit,
    onSetDefaultDisplayPreset: (DisplayPreset) -> Unit,
    onSetAdaptiveDataSaver: (Boolean) -> Unit,
    onSetAutoShowKeyboard: (Boolean) -> Unit,
    onSetClipboardSync: (Boolean) -> Unit,
    onSetHostInteractionMode: (String, InputMode?) -> Unit,
    onSetStreamQualityHud: (Boolean) -> Unit,
    onSetAudioDiagnosticsStrip: (Boolean) -> Unit,
    onSetSurfaceViewFallback: (Boolean) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .veilElasticOverscroll(Orientation.Vertical)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        // Group 1: 音频调优
        SettingsSection(title = "音频调优") {
            PickerRow(
                label = "传输模式",
                selectedTitle = if (settings.audioDeliveryMode == AudioDeliveryMode.QUALITY_PRIORITY) {
                    "音质优先（可靠零丢包）"
                } else "低延迟",
                options = listOf(
                    AudioDeliveryMode.QUALITY_PRIORITY to "音质优先（可靠零丢包）",
                    AudioDeliveryMode.LOW_LATENCY to "低延迟",
                ),
                selected = settings.audioDeliveryMode,
                onSelect = onSetAudioDeliveryMode,
            )
            SettingsDivider()
            PickerRow(
                label = "音质档位",
                selectedTitle = settings.preferredAudioProfile.displayTitle,
                options = AudioQualityPreference.entries.map { it to it.displayTitle },
                selected = settings.preferredAudioProfile,
                onSelect = onSetPreferredAudioProfile,
            )
            SettingsDivider()
            SwitchRow(
                label = "允许与其他音频混音",
                checked = settings.allowAudioMixWithOthers,
                onCheckedChange = onSetAllowAudioMixWithOthers,
            )
        }

        // Group 2: 显示与输入
        SettingsSection(title = "显示与输入") {
            PickerRow(
                label = "默认分辨率",
                selectedTitle = settings.defaultDisplayPreset.displayTitle,
                options = DisplayPreset.entries.map { it to it.displayTitle },
                selected = settings.defaultDisplayPreset,
                onSelect = onSetDefaultDisplayPreset,
            )
            SettingsDivider()
            SwitchRow(
                label = "蜂窝网络自适应省流量",
                checked = settings.adaptiveDataSaver,
                onCheckedChange = onSetAdaptiveDataSaver,
            )
            SettingsDivider()
            SwitchRow(
                label = "跟随文本焦点自动弹收键盘",
                checked = settings.autoShowKeyboardOnTextInput,
                onCheckedChange = onSetAutoShowKeyboard,
            )
            SettingsDivider()
            SwitchRow(
                label = "双向剪贴板同步",
                checked = settings.clipboardSyncEnabled,
                onCheckedChange = onSetClipboardSync,
            )
        }

        // Group 3: 设备独立操作方式（仅当已配对列表非空）
        if (hosts.isNotEmpty()) {
            val followLabel = "跟随默认（${settings.inputMode.shortLabel}）"
            SettingsSection(title = "设备独立操作方式") {
                hosts.forEachIndexed { idx, host ->
                    val currentLabel = host.interactionMode?.fullLabel ?: followLabel
                    PickerRow<InputMode?>(
                        label = host.displayName,
                        selectedTitle = currentLabel,
                        options = listOf(
                            null to followLabel,
                            InputMode.TOUCHSCREEN to "触摸屏",
                            InputMode.TRACKPAD to "触控板",
                        ),
                        selected = host.interactionMode,
                        onSelect = { onSetHostInteractionMode(host.hostKey, it) },
                    )
                    if (idx < hosts.lastIndex) SettingsDivider()
                }
            }
        }

        // Group 4: 调试悬浮层
        SettingsSection(title = "调试悬浮层") {
            SwitchRow(
                label = "串流质量悬浮窗",
                checked = settings.streamQualityHudEnabled,
                onCheckedChange = onSetStreamQualityHud,
            )
            SettingsDivider()
            SwitchRow(
                label = "悬浮音频诊断条",
                checked = settings.showAudioDiagnosticsStrip,
                onCheckedChange = onSetAudioDiagnosticsStrip,
            )
        }

        // Group 5: Android 兼容（安卓特有设置归位）
        SettingsSection(
            title = "Android 兼容",
            footer = "若特定机型画面渲染异常，可开启 SurfaceView 直出模式（关闭毛玻璃实时采样）。",
        ) {
            SwitchRow(
                label = "SurfaceView 硬件直出降级",
                checked = settings.useSurfaceViewFallback,
                onCheckedChange = onSetSurfaceViewFallback,
            )
        }
        Spacer(Modifier.height(6.dp))
    }
}

@Composable
private fun DiagnosticsSettingsPage(
    pairedCount: Int,
    tailnetState: TailnetUiState,
    deviceFingerprint: String,
) {
    val clipboard = LocalClipboardManager.current
    var copiedKey by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(copiedKey) {
        if (copiedKey != null) {
            delay(1_500L)
            copiedKey = null
        }
    }

    val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown"
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .veilElasticOverscroll(Orientation.Vertical)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        SettingsSection(title = "连接与版本") {
            InfoRow("传输协议", "Veil v0.1.4 (5988)")
            SettingsDivider()
            InfoRow("已配对 Mac", "$pairedCount 台")
            SettingsDivider()
            InfoRow("Android 客户端", "v${BuildConfig.VERSION_NAME} · API ${Build.VERSION.SDK_INT} ($abi)")
        }

        SettingsSection(
            title = "Tailscale 通道",
            footer = "应用内内置节点独立于系统 VPN 运行，可在「设置 → Tailscale」中登录或切换。",
        ) {
            InfoRow("通道状态", tailnetState.channelSummary)
            SettingsDivider()
            val sysIp = when (val s = tailnetState.systemStatus) {
                is SystemTailscaleStatus.DirectVpn -> s.primaryIp
                is SystemTailscaleStatus.ProxyTun -> s.ipv4
                SystemTailscaleStatus.Unavailable -> null
            }
            if (sysIp != null) {
                CopyableInfoRow("系统 / 代理通道", sysIp, copied = copiedKey == "diagSys") {
                    clipboard.setText(AnnotatedString(sysIp))
                    copiedKey = "diagSys"
                }
            } else {
                InfoRow("系统 / 代理通道", "未检测到")
            }
            SettingsDivider()
            val embIp = (tailnetState.embeddedState as? EmbeddedTailnetState.Connected)?.ipv4?.takeIf { it.isNotBlank() }
            if (embIp != null) {
                CopyableInfoRow("应用内内置节点", embIp, copied = copiedKey == "diagEmb") {
                    clipboard.setText(AnnotatedString(embIp))
                    copiedKey = "diagEmb"
                }
            } else {
                InfoRow(
                    "应用内内置节点",
                    if (tailnetState.embeddedState is EmbeddedTailnetState.Connected) "已连接" else "未连接",
                )
            }
        }

        SettingsSection(title = "本机 P-256 设备指纹") {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = deviceFingerprint.ifBlank { "暂未生成" },
                    color = VeilColors.primaryText(true),
                    fontSize = 12.sp,
                    fontFamily = FontFamily.Monospace,
                    lineHeight = 17.sp,
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "存储后端：AndroidKeyStore",
                        color = VeilColors.secondaryText(true),
                        fontSize = 12.sp,
                    )
                    if (deviceFingerprint.isNotBlank()) {
                        Row(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(Color.White.copy(alpha = 0.1f))
                                .veilClickable(VeilPressStyle.CONTROL) {
                                    clipboard.setText(AnnotatedString(deviceFingerprint))
                                    copiedKey = "fp"
                                }
                                .padding(horizontal = 12.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Icon(
                                imageVector = if (copiedKey == "fp") Icons.Rounded.Check else Icons.Rounded.ContentCopy,
                                contentDescription = null,
                                tint = if (copiedKey == "fp") VeilColors.OnlineGreenList else VeilColors.systemBlue(true),
                                modifier = Modifier.size(13.dp),
                            )
                            Text(
                                text = if (copiedKey == "fp") "已复制" else "复制指纹",
                                color = if (copiedKey == "fp") VeilColors.OnlineGreenList else VeilColors.systemBlue(true),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                            )
                        }
                    }
                }
            }
        }
        Spacer(Modifier.height(6.dp))
    }
}

@Composable
private fun SettingsSection(
    title: String? = null,
    footer: String? = null,
    trailing: (@Composable () -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (title != null || trailing != null) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = title.orEmpty(),
                    color = VeilColors.secondaryText(true),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                )
                trailing?.invoke()
            }
        }
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(GroupBg),
            content = content,
        )
        if (!footer.isNullOrBlank()) {
            Text(
                text = footer,
                color = VeilColors.secondaryText(true),
                fontSize = 11.5.sp,
                lineHeight = 16.sp,
                modifier = Modifier.padding(horizontal = 6.dp),
            )
        }
    }
}

@Composable
private fun SettingsDivider() {
    Box(
        Modifier
            .fillMaxWidth()
            .padding(start = 14.dp)
            .height(0.5.dp)
            .background(DividerColor),
    )
}

@Composable
private fun <T> SegmentedRow(
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(Color(0xFF1A1A1D))
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        options.forEach { (value, label) ->
            val isSelected = value == selected
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(34.dp)
                    .clip(RoundedCornerShape(9.dp))
                    .background(if (isSelected) Color(0xFF3A3A3F) else Color.Transparent)
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                    ) { onSelect(value) },
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = label,
                    color = if (isSelected) Color.White else VeilColors.secondaryText(true),
                    fontSize = 13.5.sp,
                    fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                )
            }
        }
    }
}

@Composable
private fun SwitchRow(
    label: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            text = label,
            color = VeilColors.primaryText(true),
            fontSize = 14.5.sp,
            modifier = Modifier.weight(1f).padding(end = 8.dp),
        )
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = VeilColors.OnlineGreenList,
                uncheckedThumbColor = Color.White,
                uncheckedTrackColor = Color.White.copy(alpha = 0.2f),
            ),
        )
    }
}

@Composable
private fun NavigationRow(
    label: String,
    value: String?,
    valueColor: Color = VeilColors.secondaryText(true),
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .veilClickable(VeilPressStyle.ROW, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, color = VeilColors.primaryText(true), fontSize = 14.5.sp)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            if (!value.isNullOrBlank()) {
                Text(
                    text = value,
                    color = valueColor,
                    fontSize = 13.5.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Icon(
                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                tint = VeilColors.secondaryText(true).copy(alpha = 0.7f),
                modifier = Modifier.size(18.dp),
            )
        }
    }
}

@Composable
private fun <T> PickerRow(
    label: String,
    selectedTitle: String,
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Box(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .veilClickable(VeilPressStyle.ROW) { expanded = true }
                .padding(horizontal = 14.dp, vertical = 13.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = label,
                color = VeilColors.primaryText(true),
                fontSize = 14.5.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f).padding(end = 8.dp),
            )
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    text = selectedTitle,
                    color = VeilColors.secondaryText(true),
                    fontSize = 13.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Icon(
                    imageVector = Icons.Rounded.UnfoldMore,
                    contentDescription = null,
                    tint = VeilColors.secondaryText(true).copy(alpha = 0.7f),
                    modifier = Modifier.size(16.dp),
                )
            }
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier.background(Color(0xFF23252A)),
        ) {
            options.forEach { (value, title) ->
                DropdownMenuItem(
                    text = {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = title,
                                color = Color.White,
                                fontSize = 14.sp,
                                fontWeight = if (value == selected) FontWeight.SemiBold else FontWeight.Normal,
                            )
                            if (value == selected) {
                                Icon(
                                    imageVector = Icons.Rounded.Check,
                                    contentDescription = null,
                                    tint = VeilColors.systemBlue(true),
                                    modifier = Modifier.size(16.dp),
                                )
                            }
                        }
                    },
                    onClick = {
                        expanded = false
                        onSelect(value)
                    },
                )
            }
        }
    }
}

@Composable
private fun InfoRow(
    label: String,
    value: String,
    valueColor: Color = VeilColors.secondaryText(true),
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, color = VeilColors.primaryText(true), fontSize = 14.sp)
        Text(
            text = value,
            color = valueColor,
            fontSize = 13.5.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun CopyableInfoRow(
    label: String,
    value: String,
    copied: Boolean,
    onCopy: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .veilClickable(VeilPressStyle.ROW, onClick = onCopy)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, color = VeilColors.primaryText(true), fontSize = 14.sp)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Text(
                text = if (copied) "已复制" else value,
                color = if (copied) VeilColors.OnlineGreenList else VeilColors.systemBlue(true),
                fontSize = 13.sp,
                fontFamily = if (copied) FontFamily.Default else FontFamily.Monospace,
            )
            Icon(
                imageVector = if (copied) Icons.Rounded.Check else Icons.Rounded.ContentCopy,
                contentDescription = "复制",
                tint = if (copied) VeilColors.OnlineGreenList else VeilColors.systemBlue(true),
                modifier = Modifier.size(14.dp),
            )
        }
    }
}

@Composable
private fun ActionRow(
    label: String,
    color: Color,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .veilClickable(VeilPressStyle.ROW, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, color = color, fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun DarkTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    password: Boolean = false,
) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(Color(0xFF1A1A1D))
            .padding(horizontal = 12.dp, vertical = 11.dp),
    ) {
        if (value.isEmpty()) {
            Text(placeholder, color = VeilColors.secondaryText(true).copy(alpha = 0.65f), fontSize = 13.sp)
        }
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            visualTransformation = if (password) PasswordVisualTransformation() else VisualTransformation.None,
            textStyle = TextStyle(color = Color.White, fontSize = 13.5.sp),
            cursorBrush = SolidColor(VeilColors.systemBlue(true)),
            modifier = Modifier.fillMaxWidth(),
        )
    }
}
