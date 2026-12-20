package com.veil.android.ui.shortcuts

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.storage.CustomMacShortcut
import com.veil.android.storage.CustomShortcutKey
import com.veil.android.storage.CustomShortcutKeyCategory
import com.veil.android.storage.ShortcutAction
import com.veil.android.storage.ShortcutModifiers
import com.veil.android.storage.ShortcutSlot
import com.veil.android.ui.components.KeycapGlyphText
import com.veil.android.ui.components.VeilBottomCardOverlay
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.components.veilElasticOverscroll
import com.veil.android.ui.theme.VeilColors

/**
 * Full-featured custom shortcut editor for any landscape shortcut slot.
 * Displays live circular preview, `⌃⌥⇧⌘` multi-select modifiers, all 5 categories / 73 keys,
 * optional custom name, and 12 preset quick chips.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ShortcutSlotEditorSheet(
    slot: ShortcutSlot,
    initialAction: ShortcutAction,
    onDismiss: () -> Unit,
    onSave: (ShortcutAction) -> Unit,
) {
    val initialCustom = (initialAction as? ShortcutAction.Custom)?.shortcut
    var modifiers by remember(slot, initialAction) {
        mutableStateOf(initialCustom?.modifiers ?: ShortcutModifiers.COMMAND)
    }
    var selectedKey by remember(slot, initialAction) {
        mutableStateOf(initialCustom?.key ?: CustomShortcutKey.C)
    }
    var customName by remember(slot, initialAction) {
        mutableStateOf(initialCustom?.customName.orEmpty())
    }
    var selectedCategory by remember {
        mutableStateOf(initialCustom?.key?.category ?: CustomShortcutKeyCategory.LETTERS)
    }

    val previewLabel = modifiers.symbolPrefix + selectedKey.keycapSymbol
    val slotTitle = when (slot) {
        ShortcutSlot.TOP_OUTER -> "外侧上方槽位"
        ShortcutSlot.TOP_INNER -> "上方槽位"
        ShortcutSlot.BOTTOM_INNER -> "下方槽位"
        ShortcutSlot.BOTTOM_OUTER -> "外侧下方槽位"
    }

    VeilBottomCardOverlay(
        visible = true,
        onDismiss = onDismiss,
        dismissible = true,
        compactCard = false,
        maxHeightFractionPortrait = 0.90f,
        maxHeightFractionLandscape = 0.94f,
    ) { _, _ ->
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 18.dp),
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Box(
                    modifier = Modifier
                        .size(34.dp)
                        .clip(CircleShape)
                        .background(Color(0xFF282A30))
                        .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onDismiss),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = "关闭",
                        tint = VeilColors.PrimaryTitle,
                        modifier = Modifier.size(18.dp),
                    )
                }
                Text(
                    text = "编辑$slotTitle",
                    color = VeilColors.PrimaryTitle,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Box(
                    modifier = Modifier
                        .size(34.dp)
                        .clip(CircleShape)
                        .background(VeilColors.SystemBlueDark)
                        .veilClickable(VeilPressStyle.COMPACT_ICON) {
                            onSave(
                                ShortcutAction.Custom(
                                    CustomMacShortcut(modifiers, selectedKey, customName).normalized(),
                                ),
                            )
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Check,
                        contentDescription = "保存",
                        tint = Color.White,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }

            Spacer(Modifier.height(14.dp))

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .veilElasticOverscroll(Orientation.Vertical)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                    // Live circular keycap preview
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(18.dp))
                            .background(Color(0xFF1E2026))
                            .padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(64.dp)
                                .clip(CircleShape)
                                .background(VeilColors.FallbackDockSurface)
                                .border(0.75.dp, VeilColors.GlassStrokeTopLeft, CircleShape)
                                .padding(horizontal = 6.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            KeycapGlyphText(
                                text = previewLabel,
                                color = VeilColors.PrimaryTitle,
                                buttonDiameter = 42.dp,
                                fontSize = if (previewLabel.length <= 2) 19.sp else if (previewLabel.length <= 4) 14.sp else 12.sp,
                            )
                        }
                        Spacer(Modifier.width(14.dp))
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(
                                text = customName.trim().ifEmpty { "实时键帽预览" },
                                color = VeilColors.PrimaryTitle,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.Medium,
                            )
                            KeycapGlyphText(
                                text = "按键组合：$previewLabel",
                                color = VeilColors.SecondaryText,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Normal,
                            )
                        }
                    }

                    // Optional custom name input
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text("自定义名称（选填）", color = VeilColors.SecondaryText, fontSize = 12.sp)
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(Color(0xFF1E2026))
                                .padding(horizontal = 12.dp, vertical = 11.dp),
                        ) {
                            if (customName.isEmpty()) {
                                Text("例如：保存 / 新建标签", color = VeilColors.CountText, fontSize = 14.sp)
                            }
                            BasicTextField(
                                value = customName,
                                onValueChange = { if (it.length <= 16) customName = it },
                                singleLine = true,
                                textStyle = TextStyle(color = VeilColors.PrimaryTitle, fontSize = 14.sp),
                                cursorBrush = SolidColor(VeilColors.ActiveBlue),
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }

                    // 4 Modifier multi-select pills (⌃⌥⇧⌘)
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("修饰键（可多选）", color = VeilColors.SecondaryText, fontSize = 12.sp)
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            val modItems = listOf(
                                ShortcutModifiers.CONTROL to "⌃ Ctrl",
                                ShortcutModifiers.OPTION to "⌥ Opt",
                                ShortcutModifiers.SHIFT to "⇧ Shift",
                                ShortcutModifiers.COMMAND to "⌘ Cmd",
                            )
                            modItems.forEach { (flag, label) ->
                                val selected = flag in modifiers
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .height(40.dp)
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(if (selected) VeilColors.SystemBlueDark else Color(0xFF23252C))
                                        .veilClickable(VeilPressStyle.CONTROL) {
                                            modifiers = if (selected) modifiers - flag else modifiers + flag
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    KeycapGlyphText(
                                        text = label,
                                        color = if (selected) Color.White else VeilColors.PrimaryTitle,
                                        fontSize = 12.5.sp,
                                    )
                                }
                            }
                        }
                    }

                    // 5-Category selector + 73-Key Grid
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("主键（共 73 键）", color = VeilColors.SecondaryText, fontSize = 12.sp)
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .veilElasticOverscroll(Orientation.Horizontal, maxSpanDp = 120.dp)
                                .horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            CustomShortcutKeyCategory.entries.forEach { cat ->
                                val selected = cat == selectedCategory
                                Box(
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(16.dp))
                                        .background(if (selected) Color.White else Color(0xFF23252C))
                                        .veilClickable(VeilPressStyle.CONTROL) { selectedCategory = cat }
                                        .padding(horizontal = 12.dp, vertical = 7.dp),
                                ) {
                                    Text(
                                        text = cat.title,
                                        color = if (selected) Color.Black else VeilColors.PrimaryTitle,
                                        fontSize = 12.5.sp,
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                    )
                                }
                            }
                        }

                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            selectedCategory.keys.forEach { key ->
                                val selected = key == selectedKey
                                Box(
                                    modifier = Modifier
                                        .size(width = 48.dp, height = 40.dp)
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(if (selected) VeilColors.ActiveBlue else Color(0xFF23252C))
                                        .veilClickable(VeilPressStyle.TILE) { selectedKey = key },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    KeycapGlyphText(
                                        text = key.keycapSymbol,
                                        color = if (selected) Color.Black else VeilColors.PrimaryTitle,
                                        fontSize = 13.5.sp,
                                    )
                                }
                            }
                        }
                    }

                    // Explicit Save Custom Shortcut CTA button (iOS parity)
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(44.dp)
                            .clip(CircleShape)
                            .background(VeilColors.SystemBlueDark)
                            .veilClickable(VeilPressStyle.CONTROL) {
                                onSave(
                                    ShortcutAction.Custom(
                                        CustomMacShortcut(modifiers, selectedKey, customName).normalized(),
                                    ),
                                )
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = "保存自定义快捷键",
                            color = Color.White,
                            fontSize = 14.5.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }

                    // 12 Quick Presets (full list rows with checkmark)
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text("快捷预设", color = VeilColors.SecondaryText, fontSize = 12.sp)
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(16.dp))
                                .background(Color(0xFF23252C)),
                        ) {
                            ShortcutAction.presetCases.forEachIndexed { idx, preset ->
                                val selected = preset == initialAction
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .veilClickable(VeilPressStyle.ROW) { onSave(preset) }
                                        .padding(horizontal = 14.dp, vertical = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                ) {
                                    KeycapGlyphText(
                                        text = preset.title,
                                        color = VeilColors.PrimaryTitle,
                                        fontSize = 14.sp,
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                    )
                                    if (selected) {
                                        Icon(
                                            imageVector = Icons.Rounded.Check,
                                            contentDescription = "当前选中",
                                            tint = VeilColors.SystemBlueDark,
                                            modifier = Modifier.size(18.dp),
                                        )
                                    }
                                }
                                if (idx < ShortcutAction.presetCases.lastIndex) {
                                    Box(
                                        Modifier
                                            .fillMaxWidth()
                                            .padding(start = 14.dp)
                                            .height(0.5.dp)
                                            .background(Color.White.copy(alpha = 0.08f)),
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
