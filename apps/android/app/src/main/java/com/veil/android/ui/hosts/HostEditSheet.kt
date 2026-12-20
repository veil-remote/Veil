package com.veil.android.ui.hosts

import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ArrowDownward
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.RemoveCircleOutline
import androidx.compose.material.icons.rounded.UnfoldMore
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.network.WakeOnLANService
import com.veil.android.network.WakeResult
import com.veil.android.storage.HostBitrateOption
import com.veil.android.storage.HostFpsOption
import com.veil.android.storage.HostQualityPreset
import com.veil.android.storage.HostQualitySettings
import com.veil.android.storage.HostScaleOption
import com.veil.android.storage.HostShortcutConfig
import com.veil.android.storage.InputMode
import com.veil.android.storage.ShortcutSlot
import com.veil.android.storage.ShortcutSlotCount
import com.veil.android.storage.TrustedHost
import com.veil.android.ui.components.KeycapGlyphText
import com.veil.android.ui.components.VeilBottomCardOverlay
import com.veil.android.ui.components.VeilConfirmBottomCard
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.components.veilElasticOverscroll
import com.veil.android.ui.shortcuts.ShortcutSlotEditorSheet
import com.veil.android.ui.theme.VeilColors
import com.veil.protocol.Relay
import kotlinx.coroutines.launch

private val EditorGroupBg = Color(0xFF28282B)
private val EditorDivider = Color.White.copy(alpha = 0.08f)

private data class EndpointDraft(
    val host: String,
    val port: String,
) {
    fun toAddressString(): String? {
        val h = host.trim()
        if (h.isEmpty()) return null
        val p = port.trim().toIntOrNull()?.takeIf { it in 1..65535 } ?: Relay.DEFAULT_PORT
        return if (h.contains(":") && !h.startsWith("[")) "[$h]:$p" else "$h:$p"
    }

    companion object {
        fun fromAddress(raw: String): EndpointDraft {
            val trimmed = raw.trim()
            if (trimmed.startsWith("[")) {
                val end = trimmed.indexOf(']')
                if (end > 1) {
                    val h = trimmed.substring(1, end)
                    val p = trimmed.substring(end + 1).removePrefix(":").ifBlank { Relay.DEFAULT_PORT.toString() }
                    return EndpointDraft(h, p)
                }
            }
            val colon = trimmed.lastIndexOf(':')
            return if (colon > 0 && trimmed.indexOf(':') == colon) {
                val p = trimmed.substring(colon + 1).trim()
                if (p.all(Char::isDigit) && p.isNotEmpty()) {
                    EndpointDraft(trimmed.substring(0, colon).trim(), p)
                } else {
                    EndpointDraft(trimmed, Relay.DEFAULT_PORT.toString())
                }
            } else {
                EndpointDraft(trimmed, Relay.DEFAULT_PORT.toString())
            }
        }
    }
}

/**
 * Full 7-section iOS-parity per-device settings bottom card:
 * 1. 名称与置顶
 * 2. 连接地址（按优先顺序）
 * 3. 画质配置
 * 4. 横屏侧边快捷方式（可视化示意图 + 槽位列表）
 * 5. 单机操作方式
 * 6. 登录密码（指纹/生物识别解锁）
 * 7. 网络唤醒与断线恢复
 * + 移除设备（二次确认底部卡片）
 */
@Composable
fun HostEditSheet(
    visible: Boolean = true,
    host: TrustedHost,
    globalInputMode: InputMode = InputMode.TOUCHSCREEN,
    adaptiveDataSaver: Boolean = false,
    hasSavedPassword: Boolean,
    initialBiometricUnlockEnabled: Boolean = true,
    biometryLabel: String = "指纹 / 生物识别",
    onSendWakeOnLAN: suspend (macAddress: String, addresses: List<String>, broadcast: String?) -> WakeResult = { _, _, _ ->
        WakeResult(0, null, errorMessage = "未配置唤醒服务")
    },
    onSave: (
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
    ) -> Unit,
    onDelete: () -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()

    var customName by remember(host.hostKey) { mutableStateOf(host.customName.orEmpty()) }
    var isPinned by remember(host.hostKey) { mutableStateOf(host.isPinned) }
    val endpoints = remember(host.hostKey) {
        mutableStateListOf<EndpointDraft>().apply {
            val parsed = host.addresses.map { EndpointDraft.fromAddress(it) }
            if (parsed.isEmpty()) add(EndpointDraft("", Relay.DEFAULT_PORT.toString())) else addAll(parsed)
        }
    }
    var quality by remember(host.hostKey) { mutableStateOf(host.qualitySettings) }
    var shortcutCfg by remember(host.hostKey) { mutableStateOf(host.shortcutConfig) }
    var interactionMode by remember(host.hostKey) { mutableStateOf(host.interactionMode) }
    var biometricEnabled by remember(host.hostKey) { mutableStateOf(initialBiometricUnlockEnabled) }
    var pendingNewPassword by remember(host.hostKey) { mutableStateOf<String?>(null) }
    var pendingClearPassword by remember(host.hostKey) { mutableStateOf(false) }
    var macInput by remember(host.hostKey) { mutableStateOf(host.macAddress.orEmpty()) }
    var broadcastInput by remember(host.hostKey) { mutableStateOf(host.broadcastSubnet.orEmpty()) }
    var autoReconnectAfterReboot by remember(host.hostKey) { mutableStateOf(host.autoReconnectAfterReboot) }

    var editingSlot by remember { mutableStateOf<ShortcutSlot?>(null) }
    var showPasswordEditor by remember { mutableStateOf(false) }
    var showClearPasswordConfirm by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }

    var waking by remember { mutableStateOf(false) }
    var wakeFeedback by remember { mutableStateOf<Pair<Boolean, String>?>(null) }

    val effectiveHasPassword = (hasSavedPassword && !pendingClearPassword) || !pendingNewPassword.isNullOrEmpty()
    val normalizedMac = WakeOnLANService.normalizeMacAddress(macInput)
    val macValid = macInput.isBlank() || normalizedMac != null
    val broadcastValid = broadcastInput.isBlank() || WakeOnLANService.isValidIPv4(broadcastInput)

    VeilBottomCardOverlay(
        visible = visible,
        onDismiss = onDismiss,
        dismissible = true,
        compactCard = false,
        maxHeightFractionPortrait = 0.90f,
        maxHeightFractionLandscape = 0.94f,
    ) { _, _ ->
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 12.dp),
        ) {
            // Header
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(EditorGroupBg)
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onDismiss)
                        .padding(horizontal = 14.dp, vertical = 6.dp),
                ) {
                    Text("取消", color = VeilColors.secondaryText(true), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                }
                Text(
                    text = "编辑设备",
                    color = VeilColors.primaryText(true),
                    fontSize = 16.5.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(VeilColors.systemBlue(true))
                        .veilClickable(VeilPressStyle.CONTROL) {
                            val addrs = endpoints.mapNotNull { it.toAddressString() }.distinct().ifEmpty { host.addresses }
                            val finalMac = WakeOnLANService.normalizeMacAddress(macInput)
                            val finalBroadcast = broadcastInput.trim().takeIf { it.isNotEmpty() && WakeOnLANService.isValidIPv4(it) }
                            onSave(
                                customName.trim().takeIf { it.isNotEmpty() },
                                isPinned,
                                addrs,
                                quality,
                                shortcutCfg,
                                interactionMode,
                                biometricEnabled,
                                finalMac,
                                finalBroadcast,
                                autoReconnectAfterReboot,
                                pendingNewPassword,
                                pendingClearPassword,
                            )
                        }
                        .padding(horizontal = 14.dp, vertical = 6.dp),
                ) {
                    Text("保存", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                }
            }

            Spacer(Modifier.height(6.dp))

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .veilElasticOverscroll(Orientation.Vertical)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                // 1. 名称与置顶
                HostSection(
                    title = "名称与置顶",
                    footer = "原设备名：${host.name} · 指纹 ${host.shortKey}",
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text("显示名称", color = VeilColors.primaryText(true), fontSize = 14.sp)
                        Box(modifier = Modifier.weight(1f)) {
                            if (customName.isEmpty()) {
                                Text(
                                    text = host.name,
                                    color = VeilColors.secondaryText(true).copy(alpha = 0.6f),
                                    fontSize = 14.sp,
                                )
                            }
                            BasicTextField(
                                value = customName,
                                onValueChange = { customName = it },
                                singleLine = true,
                                textStyle = TextStyle(color = Color.White, fontSize = 14.sp),
                                cursorBrush = SolidColor(VeilColors.systemBlue(true)),
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                        if (customName.isNotEmpty()) {
                            Box(
                                modifier = Modifier
                                    .size(20.dp)
                                    .clip(CircleShape)
                                    .background(Color.White.copy(alpha = 0.16f))
                                    .veilClickable(VeilPressStyle.COMPACT_ICON) { customName = "" },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Close,
                                    contentDescription = "清除",
                                    tint = Color.White,
                                    modifier = Modifier.size(12.dp),
                                )
                            }
                        }
                    }
                    HostDivider()
                    HostSwitchRow("置顶到首页最前", isPinned) { isPinned = it }
                }

                // 2. 连接地址（按优先顺序）
                HostSection(
                    title = "连接地址（按优先顺序）",
                    footer = "支持直接粘贴 ip:port 自动拆分端口；连接时将并发竞速并优先使用靠前地址。",
                    trailing = {
                        Row(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(EditorGroupBg)
                                .veilClickable(VeilPressStyle.CONTROL) {
                                    endpoints.add(EndpointDraft("", Relay.DEFAULT_PORT.toString()))
                                }
                                .padding(horizontal = 10.dp, vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Add,
                                contentDescription = "添加地址",
                                tint = VeilColors.systemBlue(true),
                                modifier = Modifier.size(14.dp),
                            )
                            Text("添加地址", color = VeilColors.systemBlue(true), fontSize = 12.sp, fontWeight = FontWeight.Medium)
                        }
                    },
                ) {
                    endpoints.forEachIndexed { idx, draft ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 12.dp, vertical = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(20.dp)
                                    .clip(CircleShape)
                                    .background(Color.White.copy(alpha = 0.1f)),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text("${idx + 1}", color = VeilColors.secondaryText(true), fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                            }
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(Color(0xFF1A1A1D))
                                    .padding(horizontal = 10.dp, vertical = 8.dp),
                            ) {
                                if (draft.host.isEmpty()) {
                                    Text("主机 / IP", color = VeilColors.secondaryText(true).copy(alpha = 0.55f), fontSize = 13.sp)
                                }
                                BasicTextField(
                                    value = draft.host,
                                    onValueChange = { incoming ->
                                        if (incoming.length - draft.host.length > 1 && incoming.contains(":")) {
                                            val split = EndpointDraft.fromAddress(incoming)
                                            endpoints[idx] = split
                                        } else {
                                            endpoints[idx] = draft.copy(host = incoming)
                                        }
                                    },
                                    singleLine = true,
                                    textStyle = TextStyle(color = Color.White, fontSize = 13.sp, fontFamily = FontFamily.Monospace),
                                    cursorBrush = SolidColor(VeilColors.systemBlue(true)),
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                            Box(
                                modifier = Modifier
                                    .width(58.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(Color(0xFF1A1A1D))
                                    .padding(horizontal = 8.dp, vertical = 8.dp),
                            ) {
                                BasicTextField(
                                    value = draft.port,
                                    onValueChange = { p ->
                                        endpoints[idx] = draft.copy(port = p.filter(Char::isDigit).take(5))
                                    },
                                    singleLine = true,
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                                    textStyle = TextStyle(color = Color.White, fontSize = 13.sp, fontFamily = FontFamily.Monospace),
                                    cursorBrush = SolidColor(VeilColors.systemBlue(true)),
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                            if (idx > 0) {
                                Icon(
                                    imageVector = Icons.Rounded.ArrowUpward,
                                    contentDescription = "上移",
                                    tint = VeilColors.secondaryText(true),
                                    modifier = Modifier
                                        .size(20.dp)
                                        .clip(CircleShape)
                                        .veilClickable(VeilPressStyle.COMPACT_ICON) {
                                            val prev = endpoints[idx - 1]
                                            endpoints[idx - 1] = endpoints[idx]
                                            endpoints[idx] = prev
                                        },
                                )
                            }
                            if (idx < endpoints.lastIndex) {
                                Icon(
                                    imageVector = Icons.Rounded.ArrowDownward,
                                    contentDescription = "下移",
                                    tint = VeilColors.secondaryText(true),
                                    modifier = Modifier
                                        .size(20.dp)
                                        .clip(CircleShape)
                                        .veilClickable(VeilPressStyle.COMPACT_ICON) {
                                            val next = endpoints[idx + 1]
                                            endpoints[idx + 1] = endpoints[idx]
                                            endpoints[idx] = next
                                        },
                                )
                            }
                            if (endpoints.size > 1) {
                                Icon(
                                    imageVector = Icons.Rounded.RemoveCircleOutline,
                                    contentDescription = "删除地址",
                                    tint = VeilColors.ErrorRedList,
                                    modifier = Modifier
                                        .size(20.dp)
                                        .clip(CircleShape)
                                        .veilClickable(VeilPressStyle.COMPACT_ICON) { endpoints.removeAt(idx) },
                                )
                            }
                        }
                        if (idx < endpoints.lastIndex) HostDivider()
                    }
                }

                // 3. 画质配置
                HostSection(
                    title = "画质配置",
                    footer = quality.summaryLabel(adaptiveDataSaver),
                ) {
                    HostPickerRow(
                        label = "画质模式",
                        selectedTitle = quality.preset.displayTitle,
                        options = HostQualityPreset.entries.map { it to it.displayTitle },
                        selected = quality.preset,
                        onSelect = { quality = quality.copy(preset = it) },
                    )
                    if (quality.preset == HostQualityPreset.CUSTOM) {
                        HostDivider()
                        HostPickerRow(
                            label = "清晰度缩放",
                            selectedTitle = quality.customScale.displayTitle,
                            options = HostScaleOption.entries.map { it to it.displayTitle },
                            selected = quality.customScale,
                            onSelect = { quality = quality.copy(customScale = it) },
                        )
                        HostDivider()
                        HostPickerRow(
                            label = "目标帧率",
                            selectedTitle = quality.customFps.displayTitle,
                            options = HostFpsOption.entries.map { it to it.displayTitle },
                            selected = quality.customFps,
                            onSelect = { quality = quality.copy(customFps = it) },
                        )
                        HostDivider()
                        HostPickerRow(
                            label = "码率上限",
                            selectedTitle = quality.customBitrate.displayTitle,
                            options = HostBitrateOption.entries.map { it to it.displayTitle },
                            selected = quality.customBitrate,
                            onSelect = { quality = quality.copy(customBitrate = it) },
                        )
                    }
                }

                // 4. 横屏侧边快捷方式
                HostSection(title = "横屏侧边快捷方式") {
                    Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp)) {
                        Text("槽位数量", color = VeilColors.primaryText(true), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(8.dp))
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(Color(0xFF1A1A1D))
                                .padding(3.dp),
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            listOf(ShortcutSlotCount.TWO to "2 个", ShortcutSlotCount.FOUR to "4 个").forEach { (cnt, title) ->
                                val selected = shortcutCfg.slotCount == cnt
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .height(32.dp)
                                        .clip(RoundedCornerShape(9.dp))
                                        .background(if (selected) Color(0xFF3A3A3F) else Color.Transparent)
                                        .clickable(
                                            interactionSource = remember { MutableInteractionSource() },
                                            indication = null,
                                        ) { shortcutCfg = shortcutCfg.copy(slotCount = cnt) },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = title,
                                        color = if (selected) Color.White else VeilColors.secondaryText(true),
                                        fontSize = 13.sp,
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                    )
                                }
                            }
                        }
                        Spacer(Modifier.height(14.dp))
                        SideShortcutDiagramView(config = shortcutCfg, onTapSlot = { editingSlot = it })
                    }
                    HostDivider()
                    shortcutCfg.activeSlots.forEachIndexed { idx, slot ->
                        val action = shortcutCfg.actionFor(slot)
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .veilClickable(VeilPressStyle.ROW) { editingSlot = slot }
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(slotLabel(slot), color = VeilColors.primaryText(true), fontSize = 14.sp)
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                KeycapGlyphText(
                                    text = action.title,
                                    color = VeilColors.secondaryText(true),
                                    fontSize = 13.sp,
                                )
                                Icon(
                                    imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                                    contentDescription = null,
                                    tint = VeilColors.secondaryText(true).copy(alpha = 0.7f),
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        }
                        if (idx < shortcutCfg.activeSlots.lastIndex) HostDivider()
                    }
                }

                // 5. 单机操作方式
                HostSection(title = "单机操作方式") {
                    val followLabel = "跟随全局默认（${globalInputMode.shortLabel}）"
                    HostPickerRow<InputMode?>(
                        label = "操作方式",
                        selectedTitle = interactionMode?.fullLabel ?: followLabel,
                        options = listOf(
                            null to followLabel,
                            InputMode.TOUCHSCREEN to "触摸屏",
                            InputMode.TRACKPAD to "触控板",
                        ),
                        selected = interactionMode,
                        onSelect = { interactionMode = it },
                    )
                }

                // 6. 登录密码（指纹/生物识别解锁）
                HostSection(title = "登录密码（${biometryLabel}解锁）") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text("密码状态", color = VeilColors.primaryText(true), fontSize = 14.sp)
                        Text(
                            text = if (effectiveHasPassword) "已保存登录密码" else "未保存登录密码",
                            color = if (effectiveHasPassword) VeilColors.OnlineGreenList else VeilColors.secondaryText(true),
                            fontSize = 13.sp,
                        )
                    }
                    HostDivider()
                    HostSwitchRow("生物识别自动解锁", biometricEnabled) { biometricEnabled = it }
                    HostDivider()
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .veilClickable(VeilPressStyle.ROW) { showPasswordEditor = true }
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = if (effectiveHasPassword) "修改密码" else "设置密码",
                            color = VeilColors.systemBlue(true),
                            fontSize = 14.5.sp,
                            fontWeight = FontWeight.Medium,
                        )
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                            contentDescription = null,
                            tint = VeilColors.secondaryText(true).copy(alpha = 0.7f),
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    if (effectiveHasPassword) {
                        HostDivider()
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .veilClickable(VeilPressStyle.ROW) { showClearPasswordConfirm = true }
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text("清除已保存密码", color = VeilColors.ErrorRedList, fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
                        }
                    }
                }

                // 7. 网络唤醒与断线恢复
                HostSection(title = "网络唤醒与断线恢复") {
                    Column(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text("MAC 地址", color = VeilColors.primaryText(true), fontSize = 13.5.sp)
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(Color(0xFF1A1A1D))
                                .border(
                                    0.75.dp,
                                    if (macValid) Color.Transparent else VeilColors.ErrorRedList,
                                    RoundedCornerShape(10.dp),
                                )
                                .padding(horizontal = 10.dp, vertical = 9.dp),
                        ) {
                            if (macInput.isEmpty()) {
                                Text("AA:BB:CC:DD:EE:FF", color = VeilColors.secondaryText(true).copy(alpha = 0.55f), fontSize = 13.sp, fontFamily = FontFamily.Monospace)
                            }
                            BasicTextField(
                                value = macInput,
                                onValueChange = {
                                    macInput = it
                                    wakeFeedback = null
                                },
                                singleLine = true,
                                textStyle = TextStyle(color = Color.White, fontSize = 13.sp, fontFamily = FontFamily.Monospace),
                                cursorBrush = SolidColor(VeilColors.systemBlue(true)),
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                        if (!macValid) {
                            Text("格式无效，请输入 12 位十六进制 MAC 地址", color = VeilColors.ErrorRedList, fontSize = 11.5.sp)
                        }
                        Text("广播子网（可选）", color = VeilColors.primaryText(true), fontSize = 13.5.sp)
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(Color(0xFF1A1A1D))
                                .border(
                                    0.75.dp,
                                    if (broadcastValid) Color.Transparent else VeilColors.ErrorRedList,
                                    RoundedCornerShape(10.dp),
                                )
                                .padding(horizontal = 10.dp, vertical = 9.dp),
                        ) {
                            if (broadcastInput.isEmpty()) {
                                Text("默认自动推断（如 192.168.1.255）", color = VeilColors.secondaryText(true).copy(alpha = 0.55f), fontSize = 12.5.sp)
                            }
                            BasicTextField(
                                value = broadcastInput,
                                onValueChange = {
                                    broadcastInput = it
                                    wakeFeedback = null
                                },
                                singleLine = true,
                                textStyle = TextStyle(color = Color.White, fontSize = 13.sp, fontFamily = FontFamily.Monospace),
                                cursorBrush = SolidColor(VeilColors.systemBlue(true)),
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                    HostDivider()
                    HostSwitchRow("Mac 重启后自动重连（最长 5 分钟）", autoReconnectAfterReboot) {
                        autoReconnectAfterReboot = it
                    }
                    HostDivider()
                    Column(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(42.dp)
                                .clip(CircleShape)
                                .background(
                                    if (normalizedMac != null && !waking) Color(0xFF3A3A3F)
                                    else Color(0xFF3A3A3F).copy(alpha = 0.45f),
                                )
                                .veilClickable(VeilPressStyle.CONTROL, enabled = normalizedMac != null && !waking) {
                                    val mac = normalizedMac ?: return@veilClickable
                                    waking = true
                                    wakeFeedback = null
                                    scope.launch {
                                        val addrs = endpoints.mapNotNull { it.toAddressString() }
                                        val res = onSendWakeOnLAN(mac, addrs, broadcastInput.trim().ifBlank { null })
                                        waking = false
                                        wakeFeedback = if (res.isSuccess) {
                                            true to "已发送魔术包至 ${res.sentTargets} 个广播目标"
                                        } else {
                                            false to (res.errorMessage ?: "发送失败")
                                        }
                                    }
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            if (waking) {
                                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp, color = Color.White)
                            } else {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Rounded.PowerSettingsNew,
                                        contentDescription = null,
                                        tint = Color.White,
                                        modifier = Modifier.size(16.dp),
                                    )
                                    Text("发送唤醒魔术包（WoL）", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                }
                            }
                        }
                        wakeFeedback?.let { (ok, msg) ->
                            Text(
                                text = msg,
                                color = if (ok) VeilColors.OnlineGreenList else VeilColors.ErrorRedList,
                                fontSize = 12.sp,
                            )
                        }
                    }
                }

                // 8. 移除设备
                HostSection {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .veilClickable(VeilPressStyle.ROW) { showDeleteConfirm = true }
                            .padding(horizontal = 14.dp, vertical = 14.dp),
                        horizontalArrangement = Arrangement.Center,
                    ) {
                        Text(
                            text = "移除设备",
                            color = VeilColors.ErrorRedList,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
                Spacer(Modifier.height(6.dp))
            }
        }
    }

    editingSlot?.let { slot ->
        ShortcutSlotEditorSheet(
            slot = slot,
            initialAction = shortcutCfg.actionFor(slot),
            onDismiss = { editingSlot = null },
            onSave = { updated ->
                shortcutCfg = shortcutCfg.updating(slot, updated)
                editingSlot = null
            },
        )
    }

    HostPasswordEditorBottomCard(
        visible = showPasswordEditor,
        hostName = host.displayName,
        biometryLabel = biometryLabel,
        onSavePassword = { pwd ->
            pendingNewPassword = pwd
            pendingClearPassword = false
            showPasswordEditor = false
        },
        onDismiss = { showPasswordEditor = false },
    )

    VeilConfirmBottomCard(
        visible = showClearPasswordConfirm,
        title = "清除已保存密码？",
        message = "清除后下次连接锁定状态的「${host.displayName}」需要重新手动输入 Mac 登录密码。",
        confirmLabel = "清除密码",
        destructive = true,
        onConfirm = {
            pendingNewPassword = null
            pendingClearPassword = true
            showClearPasswordConfirm = false
        },
        onDismiss = { showClearPasswordConfirm = false },
    )

    VeilConfirmBottomCard(
        visible = showDeleteConfirm,
        title = "移除「${host.displayName}」？",
        message = "将从本机删除该 Mac 的配对记录、画质与快捷键设置，以及已保存的登录密码。",
        confirmLabel = "移除设备",
        destructive = true,
        onConfirm = {
            showDeleteConfirm = false
            onDelete()
        },
        onDismiss = { showDeleteConfirm = false },
    )
}

@Composable
private fun HostPasswordEditorBottomCard(
    visible: Boolean,
    hostName: String,
    biometryLabel: String,
    onSavePassword: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    var pwd by remember(visible) { mutableStateOf("") }
    var reveal by remember(visible) { mutableStateOf(false) }

    VeilBottomCardOverlay(
        visible = visible,
        onDismiss = onDismiss,
        dismissible = true,
        compactCard = true,
    ) { _, _ ->
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 22.dp, end = 22.dp, top = 6.dp, bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = "设置 Mac 登录密码",
                color = VeilColors.primaryText(true),
                fontSize = 17.5.sp,
                fontWeight = FontWeight.Bold,
            )
            Text(
                text = "用于「$hostName」锁屏时通过${biometryLabel}安全加密自动解锁，点击「保存」后写入本机 KeyStore。",
                color = VeilColors.secondaryText(true),
                fontSize = 12.5.sp,
                lineHeight = 18.sp,
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(Color(0xFF2A2A2E))
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(modifier = Modifier.weight(1f)) {
                    if (pwd.isEmpty()) {
                        Text("输入 Mac 登录密码", color = VeilColors.secondaryText(true).copy(alpha = 0.65f), fontSize = 14.sp)
                    }
                    BasicTextField(
                        value = pwd,
                        onValueChange = { pwd = it },
                        singleLine = true,
                        visualTransformation = if (reveal) VisualTransformation.None else PasswordVisualTransformation(),
                        textStyle = TextStyle(color = Color.White, fontSize = 14.5.sp),
                        cursorBrush = SolidColor(VeilColors.systemBlue(true)),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                Icon(
                    imageVector = if (reveal) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                    contentDescription = if (reveal) "隐藏密码" else "显示密码",
                    tint = VeilColors.secondaryText(true),
                    modifier = Modifier
                        .size(20.dp)
                        .clip(CircleShape)
                        .veilClickable(VeilPressStyle.COMPACT_ICON) { reveal = !reveal },
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(44.dp)
                        .clip(CircleShape)
                        .background(VeilColors.bottomCardPill(true))
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onDismiss),
                    contentAlignment = Alignment.Center,
                ) {
                    Text("取消", color = Color.White, fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
                }
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(44.dp)
                        .clip(CircleShape)
                        .background(
                            if (pwd.isNotEmpty()) VeilColors.systemBlue(true)
                            else VeilColors.systemBlue(true).copy(alpha = 0.4f),
                        )
                        .veilClickable(VeilPressStyle.CONTROL, enabled = pwd.isNotEmpty()) { onSavePassword(pwd) },
                    contentAlignment = Alignment.Center,
                ) {
                    Text("确认", color = Color.White, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
private fun SideShortcutDiagramView(
    config: HostShortcutConfig,
    onTapSlot: (ShortcutSlot) -> Unit,
) {
    val topSlots = if (config.slotCount == ShortcutSlotCount.FOUR) {
        listOf(ShortcutSlot.TOP_OUTER, ShortcutSlot.TOP_INNER)
    } else {
        listOf(ShortcutSlot.TOP_INNER)
    }
    val bottomSlots = if (config.slotCount == ShortcutSlotCount.FOUR) {
        listOf(ShortcutSlot.BOTTOM_INNER, ShortcutSlot.BOTTOM_OUTER)
    } else {
        listOf(ShortcutSlot.BOTTOM_INNER)
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(172.dp)
            .clip(RoundedCornerShape(18.dp))
            .background(Color(0xFF14161A))
            .border(0.75.dp, Color.White.copy(alpha = 0.1f), RoundedCornerShape(18.dp))
            .padding(horizontal = 14.dp, vertical = 12.dp),
    ) {
        // Left cutout bezel column showing circular keycaps flanking camera pill
        Column(
            modifier = Modifier.align(Alignment.CenterStart),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            topSlots.forEach { slot ->
                DiagramKeycap(config.actionFor(slot).title) { onTapSlot(slot) }
            }
            Box(
                modifier = Modifier
                    .size(width = 10.dp, height = 20.dp)
                    .clip(CircleShape)
                    .background(Color.Black)
                    .border(0.5.dp, Color.White.copy(alpha = 0.2f), CircleShape),
            )
            bottomSlots.forEach { slot ->
                DiagramKeycap(config.actionFor(slot).title) { onTapSlot(slot) }
            }
        }

        // Right screen mockup hint
        Column(
            modifier = Modifier
                .align(Alignment.Center)
                .padding(start = 34.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = "横屏侧边挖孔快捷栏",
                color = VeilColors.primaryText(true),
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
            )
            Text(
                text = "点击左侧圆键或下方列表自定义快捷键",
                color = VeilColors.secondaryText(true),
                fontSize = 11.5.sp,
            )
        }
    }
}

@Composable
private fun DiagramKeycap(label: String, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .size(24.dp)
            .clip(CircleShape)
            .background(Color(0xFF2B2F38))
            .border(0.5.dp, Color.White.copy(alpha = 0.22f), CircleShape)
            .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        KeycapGlyphText(
            text = label.take(2),
            color = Color.White,
            fontSize = 8.sp,
        )
    }
}

private fun slotLabel(slot: ShortcutSlot): String = when (slot) {
    ShortcutSlot.TOP_OUTER -> "外上"
    ShortcutSlot.TOP_INNER -> "内上"
    ShortcutSlot.BOTTOM_INNER -> "内下"
    ShortcutSlot.BOTTOM_OUTER -> "外下"
}

@Composable
private fun HostSection(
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
                .background(EditorGroupBg),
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
private fun HostDivider() {
    Box(
        Modifier
            .fillMaxWidth()
            .padding(start = 14.dp)
            .height(0.5.dp)
            .background(EditorDivider),
    )
}

@Composable
private fun HostSwitchRow(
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
            fontSize = 14.sp,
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
private fun <T> HostPickerRow(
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
            Text(label, color = VeilColors.primaryText(true), fontSize = 14.sp)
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
