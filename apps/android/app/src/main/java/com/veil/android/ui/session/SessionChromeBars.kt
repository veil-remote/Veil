package com.veil.android.ui.session

import android.graphics.Bitmap
import android.util.Log
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Apps
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import kotlin.math.abs
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.ui.components.VeilGlassSurface
import com.veil.android.ui.components.VeilGlassVariant
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.rememberCachedImageBitmap
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.flow.StateFlow

/**
 * Portrait bottom dock (`52.dp` height, `26.dp` radius, `16.dp` margin, `12.dp` gap) with a
 * `38×4.5.dp` grabber bar directly above supporting interactive upward drag with real
 * [VelocityTracker] inertia to pull up `.bottom` drawer.
 */
@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun SessionPortraitBottomBar(
    appName: String,
    appIconKey: String?,
    assetVersionFlow: StateFlow<Long>? = null,
    lookupAppIcon: () -> Bitmap?,
    hasTouchBar: Boolean,
    menuBarActive: Boolean,
    controlCenterOpen: Boolean,
    drawerOpen: Boolean = false,
    showGrabber: Boolean = true,
    hazeState: HazeState?,
    blurEnabled: Boolean,
    sharedTransitionScope: SharedTransitionScope? = null,
    onOpenLibrary: () -> Unit,
    onToggleMenuBar: () -> Unit,
    onToggleTouchBar: () -> Unit,
    onToggleControlCenter: () -> Unit,
    onGrabberDragStart: () -> Unit = {},
    onGrabberDragDelta: (Float) -> Unit,
    onGrabberDragEnd: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val appIcon = rememberCachedImageBitmap(
        key = appIconKey,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = false,
        lookup = lookupAppIcon,
    )

    val currentOnOpenLibrary by rememberUpdatedState(onOpenLibrary)
    val currentOnGrabberDragStart by rememberUpdatedState(onGrabberDragStart)
    val currentOnGrabberDragDelta by rememberUpdatedState(onGrabberDragDelta)
    val currentOnGrabberDragEnd by rememberUpdatedState(onGrabberDragEnd)
    val density = LocalDensity.current
    val grabberZonePx = with(density) { 28.dp.toPx() }
    val grabberHalfWidthPx = with(density) { 68.dp.toPx() }
    val currentGrabberZonePx by rememberUpdatedState(grabberZonePx)
    val currentGrabberHalfWidthPx by rememberUpdatedState(grabberHalfWidthPx)
    val currentShowGrabber by rememberUpdatedState(showGrabber)

    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
            .pointerInput(Unit) {
                val velocityTracker = VelocityTracker()
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                    val centerX = size.width * 0.5f
                    val startedOnGrabber = currentShowGrabber &&
                        down.position.y <= currentGrabberZonePx &&
                        abs(down.position.x - centerX) <= currentGrabberHalfWidthPx
                    val touchSlop = viewConfiguration.touchSlop
                    val dragSlop = if (startedOnGrabber) touchSlop * 0.5f else touchSlop
                    var dragging = false
                    var dragStartTimeMs = down.uptimeMillis
                    var totalDx = 0f
                    var totalDy = 0f
                    var lastX = down.position.x
                    var lastY = down.position.y
                    velocityTracker.resetTracking()
                    velocityTracker.addPointerInputChange(down)

                    try {
                        while (true) {
                            val event = awaitPointerEvent(pass = PointerEventPass.Initial)
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            val dx = change.position.x - lastX
                            val dy = change.position.y - lastY
                            lastX = change.position.x
                            lastY = change.position.y
                            totalDx += dx
                            totalDy += dy
                            velocityTracker.addPointerInputChange(change)

                            if (!change.pressed) {
                                if (dragging && dy != 0f) {
                                    currentOnGrabberDragDelta(dy)
                                }
                                if (dragging) {
                                    val trackerVy = velocityTracker.calculateVelocity().y
                                    val elapsedSec = (change.uptimeMillis - dragStartTimeMs).coerceAtLeast(16L) / 1000f
                                    val vy = if (abs(trackerVy) < 1f) totalDy / elapsedSec else trackerVy
                                    Log.d("VeilGrabber", "dragEnd onGrabber=$startedOnGrabber totalDy=$totalDy vy=$vy")
                                    currentOnGrabberDragEnd(vy)
                                } else if (startedOnGrabber) {
                                    Log.d("VeilGrabber", "tapOpen onGrabber=true y=${down.position.y}")
                                    currentOnOpenLibrary()
                                }
                                break
                            }
                            val shouldStart = if (startedOnGrabber) {
                                abs(totalDy) >= dragSlop
                            } else {
                                totalDy < -dragSlop && abs(totalDy) > abs(totalDx) * 1.2f
                            }
                            if (!dragging && shouldStart) {
                                dragging = true
                                dragStartTimeMs = change.uptimeMillis
                                Log.d("VeilGrabber", "dragStart onGrabber=$startedOnGrabber y=${down.position.y} dy=$totalDy")
                                currentOnGrabberDragStart()
                                currentOnGrabberDragDelta(totalDy)
                                change.consume()
                            } else if (dragging) {
                                if (dy != 0f) {
                                    currentOnGrabberDragDelta(dy)
                                }
                                change.consume()
                            }
                        }
                    } catch (t: Throwable) {
                        if (dragging) currentOnGrabberDragEnd(0f)
                        throw t
                    }
                }
            },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // Grabber visual zone (`136×24.dp`, visual `38×4.5.dp`) handled by Column's unified Initial pass
        if (showGrabber) {
            Box(
                modifier = Modifier.size(width = 136.dp, height = 24.dp),
                contentAlignment = Alignment.BottomCenter,
            ) {
                Box(
                    modifier = Modifier
                        .padding(bottom = 4.dp)
                        .size(width = 38.dp, height = 4.5.dp)
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.60f)),
                )
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(52.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // Left current-window capsule — sharedBounds anchor for portrait AppLibraryDrawer
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(52.dp),
            ) {
                androidx.compose.animation.AnimatedVisibility(
                    visible = !drawerOpen,
                    enter = fadeIn(VeilMotion.controlSpring),
                    exit = fadeOut(VeilMotion.dismissSpring),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    VeilGlassSurface(
                        hazeState = hazeState,
                        shape = RoundedCornerShape(26.dp),
                        variant = VeilGlassVariant.DOCK_PILL,
                        blurEnabled = blurEnabled,
                        modifier = Modifier.fillMaxSize(),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxSize(),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxSize()
                                    .veilClickable(VeilPressStyle.CONTROL, onClick = onOpenLibrary)
                                    .padding(start = 13.dp, end = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(26.dp)
                                        .clip(RoundedCornerShape(6.5.dp))
                                        .background(Color.White.copy(alpha = 0.14f)),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    if (appIcon != null) {
                                        Image(
                                            bitmap = appIcon,
                                            contentDescription = appName,
                                            contentScale = ContentScale.Crop,
                                            modifier = Modifier.fillMaxSize(),
                                        )
                                    } else {
                                        Icon(
                                            imageVector = Icons.Rounded.DesktopMac,
                                            contentDescription = null,
                                            tint = VeilColors.PrimaryTitle,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    }
                                }
                                Spacer(Modifier.width(10.dp))
                                Text(
                                    text = appName,
                                    color = VeilColors.PrimaryTitle,
                                    fontSize = 15.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }

                            // Expand app menu bar button (`44×52.dp`)
                            Box(
                                modifier = Modifier
                                    .size(width = 44.dp, height = 52.dp)
                                    .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onToggleMenuBar),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.KeyboardArrowUp,
                                    contentDescription = "菜单栏",
                                    tint = if (menuBarActive) VeilColors.ActiveBlue else VeilColors.PrimaryTitle,
                                    modifier = Modifier.size(22.dp),
                                )
                            }
                        }
                    }
                }
            }

            // Optional Touch Bar action pill (`84.dp`)
            if (hasTouchBar) {
                VeilGlassSurface(
                    hazeState = hazeState,
                    shape = CircleShape,
                    variant = VeilGlassVariant.DOCK_PILL,
                    blurEnabled = blurEnabled,
                    modifier = Modifier
                        .size(width = 84.dp, height = 52.dp)
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onToggleTouchBar),
                ) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            Icon(Icons.Rounded.Tune, contentDescription = null, tint = VeilColors.PrimaryTitle, modifier = Modifier.size(15.dp))
                            Text("操作", color = VeilColors.PrimaryTitle, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                        }
                    }
                }
            }

            // Right `•••` Control Center circle (`52.dp`) — sharedBounds strictly on glass shell so icon never stretches
            Box(modifier = Modifier.size(52.dp)) {
                androidx.compose.animation.AnimatedVisibility(
                    visible = !controlCenterOpen,
                    enter = fadeIn(VeilMotion.controlSpring),
                    exit = fadeOut(VeilMotion.dismissSpring),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    val sharedCcMod = if (sharedTransitionScope != null) {
                        with(sharedTransitionScope) {
                            Modifier.sharedBounds(
                                sharedContentState = rememberSharedContentState("control_center_panel"),
                                animatedVisibilityScope = this@AnimatedVisibility,
                                boundsTransform = { _, _ -> VeilMotion.sharedElementSpring },
                                resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                                    contentScale = ContentScale.Crop,
                                    alignment = Alignment.Center,
                                ),
                                clipInOverlayDuringTransition = OverlayClip(CircleShape),
                                zIndexInOverlay = 1f,
                            )
                        }
                    } else Modifier

                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .veilClickable(VeilPressStyle.CONTROL, onClick = onToggleControlCenter),
                        contentAlignment = Alignment.Center,
                    ) {
                        VeilGlassSurface(
                            hazeState = hazeState,
                            shape = CircleShape,
                            variant = VeilGlassVariant.DOCK_PILL,
                            blurEnabled = blurEnabled,
                            modifier = sharedCcMod.fillMaxSize(),
                        ) {}
                        Icon(
                            imageVector = Icons.Rounded.MoreHoriz,
                            contentDescription = "控制中心",
                            tint = VeilColors.PrimaryTitle,
                            modifier = Modifier.size(22.dp),
                        )
                    }
                }

                androidx.compose.animation.AnimatedVisibility(
                    visible = controlCenterOpen,
                    enter = fadeIn(VeilMotion.controlSpring) + scaleIn(VeilMotion.controlSpring, 0.82f),
                    exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.82f),
                    modifier = Modifier
                        .fillMaxSize()
                        .then(
                            if (sharedTransitionScope != null) {
                                with(sharedTransitionScope) {
                                    Modifier.renderInSharedTransitionScopeOverlay(
                                        renderInOverlay = { isTransitionActive },
                                        zIndexInOverlay = 2f,
                                    )
                                }
                            } else Modifier,
                        ),
                ) {
                    VeilGlassSurface(
                        hazeState = hazeState,
                        shape = CircleShape,
                        variant = VeilGlassVariant.DOCK_PILL,
                        blurEnabled = blurEnabled,
                        modifier = Modifier
                            .fillMaxSize()
                            .veilClickable(VeilPressStyle.CONTROL, onClick = onToggleControlCenter),
                    ) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Icon(
                                imageVector = Icons.Rounded.MoreHoriz,
                                contentDescription = "控制中心",
                                tint = VeilColors.ActiveBlue,
                                modifier = Modifier.size(22.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * Unique landscape trailing vertical rail (`44.dp` / `10.dp` gap phone, `48.dp` / `12.dp` tablet).
 * NO permanent `⌘C`/`⌘V` buttons.
 * Connects `⊞ <-> AppLibraryDrawer` and `••• <-> ControlCenterPopover` via Compose `sharedBounds`,
 * while keeping `×` and active `•••` above expanding overlays via `renderInSharedTransitionScopeOverlay`.
 */
@OptIn(ExperimentalSharedTransitionApi::class, ExperimentalFoundationApi::class)
@Composable
fun SessionLandscapeTrailingRail(
    isTablet: Boolean,
    drawerOpen: Boolean,
    hasTouchBar: Boolean,
    keyboardVisible: Boolean,
    controlCenterOpen: Boolean,
    endMargin: Dp,
    hazeState: HazeState?,
    blurEnabled: Boolean,
    sharedTransitionScope: SharedTransitionScope? = null,
    onToggleLibrary: () -> Unit,
    onOpenMenuBar: () -> Unit = {},
    onToggleTouchBar: () -> Unit,
    onKeyboardOrSearch: () -> Unit,
    onToggleControlCenter: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val haptic = LocalHapticFeedback.current
    val size = if (isTablet) 48.dp else 44.dp
    val spacing = if (isTablet) 12.dp else 10.dp
    val touchBarAlphaState = animateFloatAsState(
        targetValue = if (drawerOpen) 0f else 1f,
        animationSpec = if (drawerOpen) VeilMotion.dismissSpring else VeilMotion.controlSpring,
        label = "railTouchBarAlpha",
    )

    Column(
        modifier = modifier.padding(end = endMargin),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(spacing),
    ) {
        // ⊞ <-> × (sharedBounds strictly on glass shell so GridView icon never enlarges over neighbors)
        Box(modifier = Modifier.size(size)) {
            androidx.compose.animation.AnimatedVisibility(
                visible = !drawerOpen,
                enter = fadeIn(VeilMotion.controlSpring),
                exit = fadeOut(VeilMotion.dismissSpring),
                modifier = Modifier.fillMaxSize(),
            ) {
                val sharedLibMod = if (sharedTransitionScope != null) {
                    with(sharedTransitionScope) {
                        Modifier.sharedBounds(
                            sharedContentState = rememberSharedContentState("landscape_app_library"),
                            animatedVisibilityScope = this@AnimatedVisibility,
                            boundsTransform = { _, _ -> VeilMotion.sharedElementSpring },
                            resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                                contentScale = ContentScale.Crop,
                                alignment = Alignment.Center,
                            ),
                            clipInOverlayDuringTransition = OverlayClip(CircleShape),
                            zIndexInOverlay = 1f,
                        )
                    }
                } else Modifier

                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .clip(CircleShape)
                        .combinedClickable(
                            onClick = onToggleLibrary,
                            onLongClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                onOpenMenuBar()
                            },
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    VeilGlassSurface(
                        hazeState = hazeState,
                        shape = CircleShape,
                        variant = VeilGlassVariant.DOCK_PILL,
                        blurEnabled = blurEnabled,
                        modifier = sharedLibMod.fillMaxSize(),
                    ) {}
                    Icon(
                        imageVector = Icons.Rounded.GridView,
                        contentDescription = "应用库",
                        tint = VeilColors.PrimaryTitle,
                        modifier = Modifier.size(21.dp),
                    )
                }
            }

            androidx.compose.animation.AnimatedVisibility(
                visible = drawerOpen,
                enter = fadeIn(VeilMotion.controlSpring) + scaleIn(VeilMotion.controlSpring, 0.72f),
                exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.72f),
                modifier = Modifier
                    .fillMaxSize()
                    .then(
                        if (sharedTransitionScope != null) {
                            with(sharedTransitionScope) {
                                Modifier.renderInSharedTransitionScopeOverlay(
                                    renderInOverlay = { isTransitionActive },
                                    zIndexInOverlay = 2f,
                                )
                            }
                        } else Modifier,
                    ),
            ) {
                VeilGlassSurface(
                    hazeState = hazeState,
                    shape = CircleShape,
                    variant = VeilGlassVariant.DOCK_PILL,
                    blurEnabled = false,
                    modifier = Modifier
                        .fillMaxSize()
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onToggleLibrary),
                ) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "关闭应用库",
                            tint = VeilColors.PrimaryTitle,
                            modifier = Modifier.size(21.dp),
                        )
                    }
                }
            }
        }

        // Optional 操作 slot (fades pure alpha in-place via graphicsLayer, never collapses coordinates!)
        if (hasTouchBar) {
            Box(
                modifier = Modifier
                    .size(size)
                    .graphicsLayer { alpha = touchBarAlphaState.value },
            ) {
                if (!drawerOpen) {
                    VeilGlassSurface(
                        hazeState = hazeState,
                        shape = CircleShape,
                        variant = VeilGlassVariant.DOCK_PILL,
                        blurEnabled = blurEnabled,
                        modifier = Modifier
                            .fillMaxSize()
                            .veilClickable(VeilPressStyle.CONTROL, onClick = onToggleTouchBar),
                    ) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Icon(
                                imageVector = Icons.Rounded.Tune,
                                contentDescription = "操作",
                                tint = VeilColors.PrimaryTitle,
                                modifier = Modifier.size(19.dp),
                            )
                        }
                    }
                }
            }
        }

        // ⌨️ <-> 🔍 (spring animated icon morph)
        VeilGlassSurface(
            hazeState = hazeState,
            shape = CircleShape,
            variant = VeilGlassVariant.DOCK_PILL,
            blurEnabled = blurEnabled && !drawerOpen,
            modifier = Modifier
                .size(size)
                .veilClickable(VeilPressStyle.CONTROL, onClick = onKeyboardOrSearch),
        ) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                AnimatedContent(
                    targetState = drawerOpen,
                    transitionSpec = {
                        (fadeIn(VeilMotion.controlSpring) + scaleIn(VeilMotion.controlSpring, 0.72f)) togetherWith
                            (fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.72f))
                    },
                    label = "railKeyboardSearchIcon",
                ) { isSearch ->
                    Icon(
                        imageVector = if (isSearch) Icons.Rounded.Search else Icons.Rounded.Keyboard,
                        contentDescription = if (isSearch) "搜索应用" else "键盘",
                        tint = if (!isSearch && keyboardVisible) VeilColors.ActiveBlue else VeilColors.PrimaryTitle,
                        modifier = Modifier.size(20.dp),
                    )
                }
            }
        }

        // ••• Control Center (sharedBounds strictly on glass shell so icon stays crisp)
        Box(modifier = Modifier.size(size)) {
            androidx.compose.animation.AnimatedVisibility(
                visible = !controlCenterOpen,
                enter = fadeIn(VeilMotion.controlSpring),
                exit = fadeOut(VeilMotion.dismissSpring),
                modifier = Modifier.fillMaxSize(),
            ) {
                val sharedCcMod = if (sharedTransitionScope != null) {
                    with(sharedTransitionScope) {
                        Modifier.sharedBounds(
                            sharedContentState = rememberSharedContentState("control_center_panel"),
                            animatedVisibilityScope = this@AnimatedVisibility,
                            boundsTransform = { _, _ -> VeilMotion.sharedElementSpring },
                            resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                                contentScale = ContentScale.Crop,
                                alignment = Alignment.Center,
                            ),
                            clipInOverlayDuringTransition = OverlayClip(CircleShape),
                            zIndexInOverlay = 1f,
                        )
                    }
                } else Modifier

                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onToggleControlCenter),
                    contentAlignment = Alignment.Center,
                ) {
                    VeilGlassSurface(
                        hazeState = hazeState,
                        shape = CircleShape,
                        variant = VeilGlassVariant.DOCK_PILL,
                        blurEnabled = blurEnabled && !drawerOpen,
                        modifier = sharedCcMod.fillMaxSize(),
                    ) {}
                    Icon(
                        imageVector = Icons.Rounded.MoreHoriz,
                        contentDescription = "控制中心",
                        tint = VeilColors.PrimaryTitle,
                        modifier = Modifier.size(21.dp),
                    )
                }
            }

            androidx.compose.animation.AnimatedVisibility(
                visible = controlCenterOpen,
                enter = fadeIn(VeilMotion.controlSpring) + scaleIn(VeilMotion.controlSpring, 0.82f),
                exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.82f),
                modifier = Modifier
                    .fillMaxSize()
                    .then(
                        if (sharedTransitionScope != null) {
                            with(sharedTransitionScope) {
                                Modifier.renderInSharedTransitionScopeOverlay(
                                    renderInOverlay = { isTransitionActive },
                                    zIndexInOverlay = 2f,
                                )
                            }
                        } else Modifier,
                    ),
            ) {
                VeilGlassSurface(
                    hazeState = hazeState,
                    shape = CircleShape,
                    variant = VeilGlassVariant.DOCK_PILL,
                    blurEnabled = blurEnabled && !drawerOpen,
                    modifier = Modifier
                        .fillMaxSize()
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onToggleControlCenter),
                ) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Icon(
                            imageVector = Icons.Rounded.MoreHoriz,
                            contentDescription = "控制中心",
                            tint = VeilColors.ActiveBlue,
                            modifier = Modifier.size(21.dp),
                        )
                    }
                }
            }
        }
    }
}
