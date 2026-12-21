package com.veil.android.ui.shortcuts

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.storage.HostShortcutConfig
import com.veil.android.storage.ShortcutAction
import com.veil.android.storage.ShortcutSlot
import com.veil.android.ui.components.KeycapGlyphText
import com.veil.android.ui.components.VeilGlassSurface
import com.veil.android.ui.components.VeilGlassVariant
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.android.ui.theme.VeilSpringPhysics
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.hypot

/**
 * Floating circular keycap shortcut slots positioned around the Android display cutout or safe left midline.
 * - Pure text/vector keycap glyphs
 * - `onTap` executes at **0ms** (NO `onDoubleTap` registered!)
 * - `onLongPress` opens a compact [DropdownMenu] with custom item + 12 presets
 * - Elastic rubber-band micro-drag with velocity-inheriting spring return & subtle inward label peek
 * - Isolated per-slot leaf state & deferred `graphicsLayer` reads (zero sibling recomposition!)
 */
@Composable
fun SideShortcutSlotsOverlay(
    geometry: SideShortcutGeometry,
    config: HostShortcutConfig,
    muteHostAudio: Boolean,
    hazeState: HazeState?,
    blurEnabled: Boolean,
    hiddenForDrawer: Boolean,
    onExecute: (ShortcutAction) -> Unit,
    onUpdateConfig: (HostShortcutConfig) -> Unit,
    onOpenCustomEditor: (ShortcutSlot) -> Unit,
    modifier: Modifier = Modifier,
) {
    val overlayAlphaState = animateFloatAsState(
        targetValue = if (hiddenForDrawer) 0f else 1f,
        animationSpec = if (hiddenForDrawer) VeilMotion.dismissSpring else VeilMotion.controlSpring,
        label = "shortcutSlotsAlpha",
    )
    val shouldComposeSlots by remember(hiddenForDrawer) {
        derivedStateOf { !hiddenForDrawer || overlayAlphaState.value > 0.01f }
    }
    var expandedSlot by remember { mutableStateOf<ShortcutSlot?>(null) }
    androidx.compose.runtime.LaunchedEffect(hiddenForDrawer, config.visibleActiveSlots) {
        if (hiddenForDrawer || (expandedSlot != null && expandedSlot !in config.visibleActiveSlots)) {
            expandedSlot = null
        }
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .graphicsLayer { alpha = overlayAlphaState.value },
    ) {
        if (shouldComposeSlots) {
            config.visibleActiveSlots.forEach { slot ->
                key(slot) {
                    ShortcutSlotButton(
                        slot = slot,
                        geometry = geometry,
                        action = config.actionFor(slot),
                        muteHostAudio = muteHostAudio,
                        hazeState = hazeState,
                        blurEnabled = blurEnabled,
                        hiddenForDrawer = hiddenForDrawer,
                        expanded = expandedSlot == slot,
                        onExpandMenu = { expandedSlot = slot },
                        onDismissMenu = { expandedSlot = null },
                        onExecute = onExecute,
                        onSelectPreset = { preset ->
                            expandedSlot = null
                            onUpdateConfig(config.updating(slot, preset))
                        },
                        onOpenCustomEditor = {
                            expandedSlot = null
                            onOpenCustomEditor(slot)
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun ShortcutSlotButton(
    slot: ShortcutSlot,
    geometry: SideShortcutGeometry,
    action: ShortcutAction,
    muteHostAudio: Boolean,
    hazeState: HazeState?,
    blurEnabled: Boolean,
    hiddenForDrawer: Boolean,
    expanded: Boolean,
    onExpandMenu: () -> Unit,
    onDismissMenu: () -> Unit,
    onExecute: (ShortcutAction) -> Unit,
    onSelectPreset: (ShortcutAction) -> Unit,
    onOpenCustomEditor: () -> Unit,
) {
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current

    val offsetX = remember { Animatable(0f) }
    val offsetY = remember { Animatable(0f) }
    val pressScale = remember { Animatable(1f) }
    val pressAlpha = remember { Animatable(1f) }

    androidx.compose.runtime.LaunchedEffect(hiddenForDrawer) {
        if (hiddenForDrawer) {
            pressScale.snapTo(1f)
            pressAlpha.snapTo(1f)
            offsetX.snapTo(0f)
            offsetY.snapTo(0f)
        }
    }

    val inwardSpanPx = with(density) { 28.dp.toPx() }
    val edgeSpanPx = with(density) { 12.dp.toPx() }
    val verticalSpanPx = with(density) { 20.dp.toPx() }
    val peekRevealThresholdPx = with(density) { 10.dp.toPx() }
    val inwardSign = if (geometry.isTrailing) -1f else 1f
    val shortLabel = remember(action) { action.shortName }

    Box(
        modifier = Modifier
            .offset(x = geometry.originX, y = geometry.yForSlot(slot))
            .size(geometry.diameter),
    ) {
        // Subtle inward peek label fading in strictly during draw phase when dragged toward center
        if (shortLabel.isNotEmpty()) {
            Box(
                modifier = Modifier
                    .align(if (geometry.isTrailing) Alignment.CenterStart else Alignment.CenterEnd)
                    .offset(x = if (geometry.isTrailing) (-54).dp else 54.dp)
                    .graphicsLayer {
                        val inwardPull = (offsetX.value * inwardSign).coerceAtLeast(0f)
                        val p = ((inwardPull - peekRevealThresholdPx * 0.6f) / peekRevealThresholdPx).coerceIn(0f, 1f)
                        alpha = p
                        translationX = offsetX.value * 0.65f
                        translationY = offsetY.value * 0.35f
                    }
                    .clip(CircleShape)
                    .background(Color(0xDC1C1E24))
                    .padding(horizontal = 8.dp, vertical = 4.dp),
            ) {
                Text(
                    text = shortLabel,
                    color = VeilColors.PrimaryTitle,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                )
            }
        }

        VeilGlassSurface(
            hazeState = hazeState,
            shape = CircleShape,
            variant = VeilGlassVariant.DOCK_PILL,
            blurEnabled = blurEnabled,
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer {
                    val s = pressScale.value
                    scaleX = s
                    scaleY = s
                    alpha = pressAlpha.value
                    translationX = offsetX.value
                    translationY = offsetY.value
                }
                .pointerInput(slot, action, hiddenForDrawer, geometry.isTrailing) {
                    if (hiddenForDrawer) return@pointerInput
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = true)
                        val velocityTracker = VelocityTracker()
                        velocityTracker.addPointerInputChange(down)

                        // Interrupt any active rubber-band return smoothly from current position
                        scope.launch { offsetX.stop() }
                        scope.launch { offsetY.stop() }
                        scope.launch { pressScale.animateTo(VeilPressStyle.CONTROL.pressedScale, VeilMotion.pressSpring) }
                        scope.launch { pressAlpha.animateTo(VeilPressStyle.CONTROL.pressedAlpha, VeilMotion.pressSpring) }

                        val touchSlop = viewConfiguration.touchSlop
                        var rawDx = 0f
                        var rawDy = 0f
                        var dragged = false
                        var longPressFired = false
                        var lastConsumed = false

                        val longPressJob = scope.launch {
                            delay(viewConfiguration.longPressTimeoutMillis)
                            if (!dragged) {
                                longPressFired = true
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                onExpandMenu()
                            }
                        }

                        try {
                            while (true) {
                                val event = awaitPointerEvent()
                                val change = event.changes.firstOrNull { it.id == down.id }
                                    ?: event.changes.firstOrNull()
                                    ?: break
                                velocityTracker.addPointerInputChange(change)

                                if (!change.pressed) {
                                    lastConsumed = change.isConsumed
                                    break
                                }

                                if (change.positionChanged()) {
                                    val delta = change.position - down.position
                                    rawDx = delta.x
                                    rawDy = delta.y
                                    if (!dragged && !longPressFired && hypot(rawDx, rawDy) > touchSlop) {
                                        dragged = true
                                        longPressJob.cancel()
                                    }
                                    if (dragged) {
                                        change.consume()
                                        val horizSpan = if (rawDx * inwardSign > 0f) inwardSpanPx else edgeSpanPx
                                        val mappedX = VeilSpringPhysics.rubberBand(rawDx, horizSpan)
                                        val mappedY = VeilSpringPhysics.rubberBand(rawDy, verticalSpanPx)
                                        scope.launch {
                                            offsetX.snapTo(mappedX)
                                            offsetY.snapTo(mappedY)
                                        }
                                    }
                                }
                            }
                        } finally {
                            longPressJob.cancel()
                            scope.launch { pressScale.animateTo(1f, VeilMotion.pressSpring) }
                            scope.launch { pressAlpha.animateTo(1f, VeilMotion.pressSpring) }
                        }

                        if (dragged) {
                            val vel = velocityTracker.calculateVelocity()
                            scope.launch {
                                offsetX.animateTo(
                                    targetValue = 0f,
                                    animationSpec = VeilMotion.rubberReturnSpring,
                                    initialVelocity = (vel.x * 0.45f).coerceIn(-1600f, 1600f),
                                )
                            }
                            scope.launch {
                                offsetY.animateTo(
                                    targetValue = 0f,
                                    animationSpec = VeilMotion.rubberReturnSpring,
                                    initialVelocity = (vel.y * 0.45f).coerceIn(-1600f, 1600f),
                                )
                            }
                        } else if (!longPressFired && !lastConsumed && abs(rawDx) <= touchSlop && abs(rawDy) <= touchSlop) {
                            // 0ms immediate tap execution (no double-tap delay)
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onExecute(action)
                        }
                    }
                },
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 4.dp),
                contentAlignment = Alignment.Center,
            ) {
                KeycapGlyphText(
                    text = action.keycapLabel(muteHostAudio),
                    buttonDiameter = geometry.diameter,
                    color = VeilColors.PrimaryTitle,
                )
            }
        }

        DropdownMenu(
            expanded = expanded,
            onDismissRequest = onDismissMenu,
            modifier = Modifier.background(Color(0xFF1F2126)),
        ) {
            if (action is ShortcutAction.Custom) {
                DropdownMenuItem(
                    text = {
                        KeycapGlyphText(
                            text = action.title,
                            color = VeilColors.ActiveBlue,
                            fontSize = 13.5.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    },
                    trailingIcon = {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = null,
                            tint = VeilColors.ActiveBlue,
                            modifier = Modifier.size(16.dp),
                        )
                    },
                    onClick = onDismissMenu,
                )
            }
            DropdownMenuItem(
                text = {
                    Text(
                        text = if (action is ShortcutAction.Custom) "编辑自定义快捷键…" else "自定义快捷键…",
                        color = VeilColors.PrimaryTitle,
                        fontSize = 13.5.sp,
                    )
                },
                leadingIcon = {
                    Icon(
                        imageVector = Icons.Rounded.Tune,
                        contentDescription = null,
                        tint = VeilColors.ActiveBlue,
                        modifier = Modifier.size(16.dp),
                    )
                },
                onClick = onOpenCustomEditor,
            )
            HorizontalDivider(color = VeilColors.GroupDivider)
            ShortcutAction.presetCases.forEach { preset ->
                val selected = preset == action
                DropdownMenuItem(
                    text = {
                        KeycapGlyphText(
                            text = preset.title,
                            color = if (selected) VeilColors.ActiveBlue else VeilColors.PrimaryTitle,
                            fontSize = 13.sp,
                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                        )
                    },
                    trailingIcon = if (selected) {
                        {
                            Icon(
                                imageVector = Icons.Rounded.Check,
                                contentDescription = null,
                                tint = VeilColors.ActiveBlue,
                                modifier = Modifier.size(16.dp),
                            )
                        }
                    } else null,
                    onClick = { onSelectPreset(preset) },
                )
            }
        }
    }
}
