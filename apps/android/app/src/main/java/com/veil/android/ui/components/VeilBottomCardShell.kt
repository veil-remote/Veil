package com.veil.android.ui.components

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.android.ui.theme.VeilSpringPhysics
import kotlinx.coroutines.launch

/**
 * Canonical bottom-anchored dark card shell used for EVERY sheet, prompt, confirmation,
 * pairing card, settings page, host editor, and reconnect state across Veil-Android.
 */
@Composable
fun VeilBottomCardOverlay(
    visible: Boolean,
    onDismiss: () -> Unit,
    dismissible: Boolean = true,
    compactCard: Boolean = false,
    showGrabber: Boolean = dismissible,
    maxHeightFractionPortrait: Float = 0.88f,
    maxHeightFractionLandscape: Float = 0.92f,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.(cornerRadius: Dp, isCompactLandscape: Boolean) -> Unit,
) {
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val dismissVelPx = with(density) { 800.dp.toPx() }
    val dragOffsetY = remember { Animatable(0f) }
    var cardHeightPx by remember { mutableFloatStateOf(with(density) { 280.dp.toPx() }) }

    LaunchedEffect(visible) {
        if (visible) {
            dragOffsetY.snapTo(0f)
        }
    }

    if (visible && dismissible) {
        BackHandler(enabled = true, onBack = onDismiss)
    }

    AnimatedVisibility(
        visible = visible,
        enter = fadeIn(VeilMotion.interactiveSpring),
        exit = fadeOut(VeilMotion.dismissSpring),
        modifier = modifier.fillMaxSize(),
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .drawBehind {
                    val progress = (dragOffsetY.value / cardHeightPx.coerceAtLeast(1f)).coerceIn(0f, 1f)
                    drawRect(Color.Black.copy(alpha = 0.46f * (1f - progress)))
                },
        ) {
            val isCompactLandscape = maxWidth > maxHeight && maxHeight < 500.dp
            val isTablet = minOf(maxWidth, maxHeight) >= 600.dp
            val cornerRadius = when {
                isTablet -> 32.dp
                isCompactLandscape -> 34.dp
                else -> if (compactCard) 42.dp else 36.dp
            }
            val maxCardWidth = when {
                compactCard && isTablet -> 420.dp
                compactCard && isCompactLandscape -> 380.dp
                isTablet -> 540.dp
                isCompactLandscape -> 520.dp
                else -> maxWidth
            }
            val maxCardHeight = maxHeight * (if (isCompactLandscape) maxHeightFractionLandscape else maxHeightFractionPortrait)

            // Scrim tap catcher
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                    ) {
                        if (dismissible) onDismiss()
                    },
            )

            Box(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .imePadding()
                    .navigationBarsPadding()
                    .animateEnterExit(
                        enter = slideInVertically(VeilMotion.interactiveOffsetSpring) { it / 2 } +
                            fadeIn(VeilMotion.interactiveSpring),
                        exit = slideOutVertically(VeilMotion.dismissOffsetSpring) { it / 2 } +
                            fadeOut(VeilMotion.dismissSpring),
                    )
                    .padding(horizontal = 10.dp, vertical = 10.dp)
                    .widthIn(max = maxCardWidth)
                    .fillMaxWidth()
                    .heightIn(max = maxCardHeight)
                    .onSizeChanged { sz -> if (sz.height > 0) cardHeightPx = sz.height.toFloat() }
                    .graphicsLayer { translationY = dragOffsetY.value }
                    .shadow(
                        elevation = 22.dp,
                        shape = RoundedCornerShape(cornerRadius),
                        ambientColor = VeilColors.BottomCardShadowDark,
                        spotColor = VeilColors.BottomCardShadowDark,
                    )
                    .clip(RoundedCornerShape(cornerRadius))
                    .background(VeilColors.bottomCardBackground(true))
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                    ) {},
            ) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    if (showGrabber) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .then(
                                    if (dismissible) {
                                        Modifier.pointerInput(Unit) {
                                            val tracker = VelocityTracker()
                                            var rawY = 0f
                                            detectVerticalDragGestures(
                                                onDragStart = {
                                                    tracker.resetTracking()
                                                    rawY = dragOffsetY.value
                                                    scope.launch { dragOffsetY.stop() }
                                                },
                                                onDragEnd = {
                                                    val vy = tracker.calculateVelocity().y
                                                    val offset = dragOffsetY.value
                                                    val shouldDismiss = VeilSpringPhysics.shouldDismissFloatingPanel(
                                                        offsetPx = offset,
                                                        velocityPxPerSec = vy,
                                                        panelSpanPx = cardHeightPx,
                                                        dismissVelocityThresholdPx = dismissVelPx,
                                                    )
                                                    if (shouldDismiss) {
                                                        scope.launch {
                                                            dragOffsetY.animateTo(
                                                                targetValue = cardHeightPx + 120f,
                                                                animationSpec = VeilMotion.dismissPixelSpring,
                                                                initialVelocity = vy.coerceAtLeast(0f),
                                                            )
                                                            onDismiss()
                                                        }
                                                    } else {
                                                        scope.launch {
                                                            dragOffsetY.animateTo(
                                                                targetValue = 0f,
                                                                animationSpec = if (offset < 0f) {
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
                                                    scope.launch {
                                                        dragOffsetY.animateTo(0f, VeilMotion.rubberReturnSpring)
                                                    }
                                                },
                                                onVerticalDrag = { change, dragAmount ->
                                                    change.consume()
                                                    tracker.addPointerInputChange(change)
                                                    rawY += dragAmount
                                                    val target = if (rawY < 0f) {
                                                        VeilSpringPhysics.rubberBand(rawY, cardHeightPx)
                                                    } else {
                                                        rawY
                                                    }
                                                    scope.launch { dragOffsetY.snapTo(target) }
                                                },
                                            )
                                        }
                                    } else Modifier,
                                )
                                .padding(top = 10.dp, bottom = 6.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(width = 36.dp, height = 4.dp)
                                    .clip(CircleShape)
                                    .background(Color.White.copy(alpha = 0.24f)),
                            )
                        }
                    } else {
                        Spacer(Modifier.height(10.dp))
                    }
                    content(cornerRadius, isCompactLandscape)
                }
            }
        }
    }
}

/**
 * Reusable confirmation bottom card (Remove Device, Clear Saved Password, Tailscale Sign-Out).
 */
@Composable
fun VeilConfirmBottomCard(
    visible: Boolean,
    title: String,
    message: String,
    confirmLabel: String,
    destructive: Boolean = true,
    cancelLabel: String = "取消",
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    VeilBottomCardOverlay(
        visible = visible,
        onDismiss = onDismiss,
        dismissible = true,
        compactCard = true,
    ) { _, _ ->
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 22.dp, end = 22.dp, top = 8.dp, bottom = 20.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                text = title,
                color = VeilColors.primaryText(true),
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(8.dp))
            Text(
                text = message,
                color = VeilColors.secondaryText(true),
                fontSize = 13.5.sp,
                lineHeight = 19.sp,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(18.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(46.dp)
                        .clip(CircleShape)
                        .background(VeilColors.bottomCardPill(true))
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onDismiss),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = cancelLabel,
                        color = VeilColors.primaryText(true),
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(46.dp)
                        .clip(CircleShape)
                        .background(
                            if (destructive) VeilColors.ErrorRedSession else VeilColors.systemBlue(true),
                        )
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onConfirm),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = confirmLabel,
                        color = Color.White,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
    }
}
