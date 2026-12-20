package com.veil.android.ui.library

import android.graphics.Bitmap
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.animateIntOffsetAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.MoreHoriz
import com.veil.android.ui.components.VeilGlassSurface
import com.veil.android.ui.components.VeilGlassVariant
import dev.chrisbanes.haze.HazeState
import androidx.compose.material.icons.rounded.Apps
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.rememberCachedImageBitmap
import com.veil.android.ui.components.rememberVeilFlingBehavior
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.components.veilElasticOverscroll
import com.veil.android.ui.components.veilPressScale
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.protocol.DockApp
import com.veil.protocol.LauncherApp
import com.veil.protocol.LauncherContents
import com.veil.protocol.LauncherWindow
import com.veil.protocol.MenuItem
import kotlinx.coroutines.flow.StateFlow
import kotlin.math.abs
import kotlin.math.roundToInt

enum class PortraitDrawerDetent {
    CLOSED,
    PEEK,
    LARGE,
    FULL_SCREEN_ENTRY,
}

/** Shared layout constants exported for unit-test regression checks. */
object AppLibraryLayout {
    const val PHONE_WINDOWS_WEIGHT = 0.38f
    const val PHONE_DOCK_WEIGHT = 0.19f
    const val PHONE_APPS_WEIGHT = 0.43f

    const val TABLET_WINDOWS_WEIGHT = 0.40f
    const val TABLET_DOCK_WEIGHT = 0.15f
    const val TABLET_APPS_WEIGHT = 0.45f

    const val WINDOW_GRID_COLUMNS = 2
    const val PHONE_ALL_APPS_COLUMNS = 3
    const val TABLET_ALL_APPS_COLUMNS = 5
    const val PORTRAIT_ALL_APPS_COLUMNS = 4
    const val SKELETON_SHIMMER_MS = 1200
    const val SKELETON_CROSSFADE_MS = 300
    const val WINDOW_CARD_ASPECT = 1.18f
}

/**
 * Portrait `.bottom` interactive drawer:
 * - Zero-recomposition deferred reads via [progressProvider] & [translationYProvider]
 * - Uses `Modifier.offset { ... }` for placement phase compatibility with `sharedBounds`
 * - `.peek (45%)` near-black glass `28.dp` radius -> `.large (100%)` pure `#000000` `0.dp` radius
 * - Spring-animated skeleton crossfade, `LazyRow` windows & dock with elastic overscroll,
 *   real [VelocityTracker] drag release inertia, and leaf-isolated cached image bitmaps.
 */
@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun PortraitAppLibraryDrawer(
    launcher: LauncherContents?,
    activeWindowId: UInt?,
    progressProvider: () -> Float, // 0f = peek, 1f = large/fullScreen
    fullScreenEntry: Boolean,
    translationYProvider: () -> Float,
    isDragging: Boolean,
    topSafeInsetDp: Dp = PortraitDrawerSafeArea.MIN_LARGE_TOP_INSET_DP.dp,
    dockMenu: Pair<String, List<MenuItem>>?,
    searchQuery: String,
    controlCenterOpen: Boolean = false,
    hazeState: HazeState? = null,
    sharedTransitionScope: SharedTransitionScope? = null,
    assetVersionFlow: StateFlow<Long>? = null,
    isFetchingThumbnailsFlow: StateFlow<Boolean>? = null,
    onSearchQueryChange: (String) -> Unit,
    thumbnailForWindow: (UInt) -> Bitmap?,
    isThumbnailRejected: (UInt) -> Boolean = { false },
    iconForPath: (String) -> Bitmap?,
    onRenderedThumbnailChanged: (UInt, Boolean) -> Unit = { _, _ -> },
    onSelectWindow: (LauncherWindow) -> Unit,
    onCloseWindow: (LauncherWindow) -> Unit,
    onOpenApp: (String) -> Unit,
    onLongPressDock: (DockApp) -> Unit,
    onPressDockMenuItem: (path: String, item: List<Int>, title: String) -> Unit,
    onDismissDockMenu: () -> Unit,
    onToggleControlCenter: () -> Unit = {},
    onToggleDetent: () -> Unit = {},
    onDragStart: () -> Unit = {},
    onDragDelta: (Float) -> Unit,
    onDragEnd: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val showSearchBar by remember(fullScreenEntry) {
        derivedStateOf { fullScreenEntry || progressProvider() > 0.02f }
    }
    var activeWindowRows by remember(fullScreenEntry) {
        mutableIntStateOf(if (fullScreenEntry) 2 else 1)
    }
    val currentProgressProvider by rememberUpdatedState(progressProvider)
    LaunchedEffect(fullScreenEntry) {
        snapshotFlow { currentProgressProvider() }.collect { p ->
            activeWindowRows = PortraitWindowReflowPlanner.resolveTargetRows(
                progress = p,
                fullScreenEntry = fullScreenEntry,
                currentRows = activeWindowRows,
            )
        }
    }

    val currentOnToggleDetent by rememberUpdatedState(onToggleDetent)
    val currentOnDragStart by rememberUpdatedState(onDragStart)
    val currentOnDragDelta by rememberUpdatedState(onDragDelta)
    val currentOnDragEnd by rememberUpdatedState(onDragEnd)

    val groups = remember(launcher?.windows, activeWindowId, searchQuery) {
        groupLauncherWindows(launcher?.windows.orEmpty(), activeWindowId, searchQuery)
    }
    val dockApps = remember(launcher?.dock, searchQuery) {
        filterDockApps(launcher?.dock.orEmpty(), searchQuery)
    }
    val allApps = remember(launcher?.apps, searchQuery) {
        filterAllApps(launcher?.apps.orEmpty(), searchQuery)
    }
    val expandedStacks = remember { mutableStateMapOf<String, Boolean>() }
    val flingBehavior = rememberVeilFlingBehavior()
    var nestedDraggingSheet by remember { mutableStateOf(false) }

    // iOS UISheetPresentationController-style pull-down from list scroll top directly drags the sheet.
    val sheetNestedScroll = remember(onDragStart, onDragDelta, onDragEnd) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source != NestedScrollSource.UserInput || !nestedDraggingSheet) return Offset.Zero
                if (available.y != 0f) {
                    onDragDelta(available.y)
                    return Offset(0f, available.y)
                }
                return Offset.Zero
            }

            override fun onPostScroll(
                consumed: Offset,
                available: Offset,
                source: NestedScrollSource,
            ): Offset {
                if (source != NestedScrollSource.UserInput) return Offset.Zero
                if (!nestedDraggingSheet && available.y > 0.5f) {
                    nestedDraggingSheet = true
                    onDragStart()
                }
                if (nestedDraggingSheet && available.y != 0f) {
                    onDragDelta(available.y)
                    return Offset(0f, available.y)
                }
                return Offset.Zero
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                if (!nestedDraggingSheet) return Velocity.Zero
                nestedDraggingSheet = false
                onDragEnd(available.y)
                return Velocity(0f, available.y)
            }
        }
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .offset { IntOffset(0, translationYProvider().roundToInt()) }
            .graphicsLayer {
                val p = if (fullScreenEntry) 1f else progressProvider().coerceIn(0f, 1f)
                val cornerPx = if (fullScreenEntry || p >= 0.992f) 0f else (24f * (1f - p)).dp.toPx()
                shape = if (cornerPx <= 0.5f) {
                    RoundedCornerShape(0.dp)
                } else {
                    RoundedCornerShape(topStart = cornerPx, topEnd = cornerPx)
                }
                clip = true
                // Full-width flush (0dp horizontal inset) across all detents.
                scaleX = 1f
            }
            .drawBehind {
                val p = if (fullScreenEntry) 1f else progressProvider().coerceIn(0f, 1f)
                val isLarge = fullScreenEntry || p >= 0.992f
                drawRect(color = VeilColors.PureBlack)
                if (!isLarge) {
                    val stroke = Color.White.copy(alpha = 0.12f * (1f - p))
                    if (stroke.alpha > 0.005f) {
                        val rPx = (24f * (1f - p)).dp.toPx()
                        drawRoundRect(
                            color = stroke,
                            topLeft = Offset(0.5f, 0.5f),
                            size = Size(size.width - 1f, size.height + rPx),
                            cornerRadius = CornerRadius(rPx, rPx),
                            style = Stroke(width = 0.6.dp.toPx()),
                        )
                    }
                }
            },
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .navigationBarsPadding()
                .imePadding(),
        ) {
            // Dynamic zero-recomposition top safe-area spacer clearing K80 punch-hole & HyperOS gesture strip
            // while the outer pure `#000000` background stays full-bleed to y = 0.
            Spacer(
                modifier = Modifier
                    .fillMaxWidth()
                    .layout { measurable, constraints ->
                        val h = PortraitDrawerSafeArea.interpolatedTopSpacerDp(
                            progress = currentProgressProvider(),
                            fullScreenEntry = fullScreenEntry,
                            topSafeInsetDp = topSafeInsetDp.value,
                        ).dp.roundToPx().coerceAtLeast(0)
                        val placeable = measurable.measure(constraints.copy(minHeight = h, maxHeight = h))
                        layout(placeable.width, h) { placeable.place(0, 0) }
                    },
            )

            // Tight grabber visual zone positioned strictly below cutout & system gesture area.
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(PortraitDrawerSafeArea.GRABBER_HIT_HEIGHT_DP.dp)
                    .pointerInput(Unit) {
                        val velocityTracker = VelocityTracker()
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false)
                            val touchSlop = viewConfiguration.touchSlop * 0.5f
                            var dragging = false
                            var totalDy = 0f
                            var lastY = down.position.y
                            velocityTracker.resetTracking()
                            velocityTracker.addPointerInputChange(down)

                            try {
                                while (true) {
                                    val event = awaitPointerEvent()
                                    val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                    if (!change.pressed) {
                                        velocityTracker.addPointerInputChange(change)
                                        if (dragging) {
                                            currentOnDragEnd(velocityTracker.calculateVelocity().y)
                                        } else if (!fullScreenEntry) {
                                            currentOnToggleDetent()
                                        }
                                        break
                                    }
                                    val dy = change.position.y - lastY
                                    lastY = change.position.y
                                    totalDy += dy
                                    velocityTracker.addPointerInputChange(change)
                                    if (!dragging && abs(totalDy) >= touchSlop) {
                                        dragging = true
                                        currentOnDragStart()
                                        currentOnDragDelta(totalDy)
                                        change.consume()
                                    } else if (dragging) {
                                        if (dy != 0f) {
                                            currentOnDragDelta(dy)
                                        }
                                        change.consume()
                                    }
                                }
                            } catch (t: Throwable) {
                                if (dragging) currentOnDragEnd(0f)
                                throw t
                            }
                        }
                    },
                contentAlignment = Alignment.TopCenter,
            ) {
                Box(
                    modifier = Modifier
                        .padding(top = PortraitDrawerSafeArea.GRABBER_VISUAL_TOP_PADDING_DP.dp)
                        .size(width = 38.dp, height = 4.5.dp)
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.48f)),
                )
            }

            Crossfade(
                targetState = launcher != null,
                animationSpec = VeilMotion.controlSpring,
                modifier = Modifier
                    .weight(1f)
                    .nestedScroll(sheetNestedScroll),
                label = "portraitLibraryCrossfade",
            ) { hasLauncher ->
                if (!hasLauncher) {
                    PortraitSkeletonContent()
                } else {
                    LazyColumn(
                        modifier = Modifier
                            .fillMaxSize()
                            .veilElasticOverscroll(
                                orientation = Orientation.Vertical,
                                allowStartOverscroll = false,
                            ),
                        flingBehavior = flingBehavior,
                        contentPadding = PaddingValues(top = 2.dp, bottom = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(16.dp),
                    ) {
                        if (groups.isNotEmpty()) {
                            item(key = "windows_section", contentType = "windows_section") {
                                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Box(modifier = Modifier.padding(horizontal = 16.dp)) {
                                        SectionHeader("窗口", count = launcher?.windows?.size ?: 0)
                                    }
                                    PortraitGroupedWindowsSection(
                                        groups = groups,
                                        activeWindowId = activeWindowId,
                                        targetRows = activeWindowRows,
                                        searchQuery = searchQuery,
                                        expandedStacks = expandedStacks,
                                        isDragging = isDragging,
                                        density = density,
                                        flingBehavior = flingBehavior,
                                        assetVersionFlow = assetVersionFlow,
                                        isFetchingThumbnailsFlow = isFetchingThumbnailsFlow,
                                        thumbnailForWindow = thumbnailForWindow,
                                        isThumbnailRejected = isThumbnailRejected,
                                        iconForPath = iconForPath,
                                        onRenderedThumbnailChanged = onRenderedThumbnailChanged,
                                        onSelectWindow = onSelectWindow,
                                        onCloseWindow = onCloseWindow,
                                    )
                                }
                            }
                        }

                        if (dockApps.isNotEmpty()) {
                            item(key = "dock_section", contentType = "dock_section") {
                                Column(
                                    modifier = Modifier.padding(horizontal = 16.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    SectionHeader("程序坞", count = dockApps.size)
                                    Box(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clip(RoundedCornerShape(22.dp))
                                            .background(Color.White.copy(alpha = 0.10f))
                                            .padding(horizontal = 6.dp, vertical = 10.dp),
                                    ) {
                                        LazyRow(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .veilElasticOverscroll(Orientation.Horizontal, maxSpanDp = 120.dp),
                                            flingBehavior = flingBehavior,
                                            contentPadding = PaddingValues(horizontal = 6.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                                        ) {
                                            items(
                                                items = dockApps,
                                                key = { it.path },
                                                contentType = { "dock_tile" },
                                            ) { app ->
                                                DockAppTile(
                                                    app = app,
                                                    assetVersionFlow = assetVersionFlow,
                                                    lookupIcon = { iconForPath(app.path) },
                                                    iconSize = 50.dp,
                                                    dockMenu = dockMenu?.takeIf { it.first == app.path }?.second,
                                                    onTap = { onOpenApp(app.path) },
                                                    onLongPress = { onLongPressDock(app) },
                                                    onPressMenuItem = { itemPath, title ->
                                                        onPressDockMenuItem(app.path, itemPath, title)
                                                    },
                                                    onDismissMenu = onDismissDockMenu,
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if (allApps.isNotEmpty()) {
                            item(key = "apps_header", contentType = "section_header") {
                                Box(modifier = Modifier.padding(horizontal = 16.dp)) {
                                    SectionHeader("全部应用", count = allApps.size)
                                }
                            }
                            val rows = allApps.chunked(AppLibraryLayout.PORTRAIT_ALL_APPS_COLUMNS)
                            items(
                                items = rows,
                                key = { "prow:${it.first().path}" },
                                contentType = { "all_apps_row" },
                            ) { rowApps ->
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 16.dp),
                                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                                ) {
                                    rowApps.forEach { app ->
                                        Box(modifier = Modifier.weight(1f), contentAlignment = Alignment.TopCenter) {
                                            AllAppGridItem(
                                                app = app,
                                                assetVersionFlow = assetVersionFlow,
                                                lookupIcon = { iconForPath(app.path) },
                                                iconSize = 56.dp,
                                                onClick = { onOpenApp(app.path) },
                                            )
                                        }
                                    }
                                    repeat(AppLibraryLayout.PORTRAIT_ALL_APPS_COLUMNS - rowApps.size) {
                                        Spacer(modifier = Modifier.weight(1f))
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Bottom search bar + circular "…" Control Center button (visible from Frame 1 in FULL_SCREEN_ENTRY)
            if (showSearchBar) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .graphicsLayer {
                            val p = if (fullScreenEntry) 1f else progressProvider().coerceIn(0f, 1f)
                            alpha = if (fullScreenEntry) 1f else ((p - 0.35f) / 0.55f).coerceIn(0f, 1f)
                        }
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    LibrarySearchField(
                        query = searchQuery,
                        onQueryChange = onSearchQueryChange,
                        background = VeilColors.LibrarySearchSurface,
                        modifier = Modifier.weight(1f).height(44.dp),
                    )
                    val sharedCcMod = if (sharedTransitionScope != null && !controlCenterOpen) {
                        with(sharedTransitionScope) {
                            Modifier.sharedElementWithCallerManagedVisibility(
                                sharedContentState = rememberSharedContentState("control_center_panel"),
                                visible = true,
                                boundsTransform = { _, _ -> VeilMotion.sharedElementSpring },
                            )
                        }
                    } else Modifier
                    VeilGlassSurface(
                        hazeState = hazeState,
                        shape = CircleShape,
                        variant = VeilGlassVariant.DOCK_PILL,
                        blurEnabled = false,
                        modifier = Modifier
                            .size(44.dp)
                            .then(sharedCcMod)
                            .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onToggleControlCenter),
                    ) {
                        Box(
                            modifier = Modifier.fillMaxSize(),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.MoreHoriz,
                                contentDescription = "控制中心",
                                tint = if (controlCenterOpen) VeilColors.ActiveBlue else VeilColors.PrimaryTitle,
                                modifier = Modifier.size(21.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * Landscape `.trailing` 3-column pure-black drawer matching iOS `AppLibrarySheetView`:
 * - Top search bar hidden by default (only expands when rail `🔍` is tapped)
 * - Windows (`38%` phone / `40%` tablet): 2-column compact grid (`1.18:1`), titles BELOW thumbnails
 * - Dock (`19%` phone / `15%` tablet): independent centered rounded capsule (`White@0.10`, `22.dp` radius)
 * - All Apps (`43%` phone / `45%` tablet): clean 3-column phone / 5-column tablet grid
 * - Full-direction horizontal drag: leftward rubber-band overshoot + rightward velocity-inheriting dismiss.
 */
@Composable
fun LandscapeAppLibraryDrawer(
    launcher: LauncherContents?,
    activeWindowId: UInt?,
    isTablet: Boolean,
    rightRailClearance: Dp,
    dockMenu: Pair<String, List<MenuItem>>?,
    searchExpanded: Boolean,
    searchQuery: String,
    focusSearchTrigger: Int,
    assetVersionFlow: StateFlow<Long>? = null,
    isFetchingThumbnailsFlow: StateFlow<Boolean>? = null,
    onSearchQueryChange: (String) -> Unit,
    thumbnailForWindow: (UInt) -> Bitmap?,
    isThumbnailRejected: (UInt) -> Boolean = { false },
    iconForPath: (String) -> Bitmap?,
    onRenderedThumbnailChanged: (UInt, Boolean) -> Unit = { _, _ -> },
    onSelectWindow: (LauncherWindow) -> Unit,
    onCloseWindow: (LauncherWindow) -> Unit,
    onOpenApp: (String) -> Unit,
    onLongPressDock: (DockApp) -> Unit,
    onPressDockMenuItem: (path: String, item: List<Int>, title: String) -> Unit,
    onDismissDockMenu: () -> Unit,
    onDragStartX: () -> Unit = {},
    onDragDeltaX: (Float) -> Unit = {},
    onDragEndX: (Float) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val searchFocus = remember { FocusRequester() }
    LaunchedEffect(focusSearchTrigger, searchExpanded) {
        if (searchExpanded && focusSearchTrigger > 0) {
            runCatching { searchFocus.requestFocus() }
        }
    }

    val groups = remember(launcher?.windows, activeWindowId, searchQuery) {
        groupLauncherWindows(launcher?.windows.orEmpty(), activeWindowId, searchQuery)
    }
    val dockApps = remember(launcher?.dock, searchQuery) {
        filterDockApps(launcher?.dock.orEmpty(), searchQuery)
    }
    val allApps = remember(launcher?.apps, searchQuery) {
        filterAllApps(launcher?.apps.orEmpty(), searchQuery)
    }
    val expandedStacks = remember { mutableStateMapOf<String, Boolean>() }
    val flingBehavior = rememberVeilFlingBehavior()

    val windowsWeight = if (isTablet) AppLibraryLayout.TABLET_WINDOWS_WEIGHT else AppLibraryLayout.PHONE_WINDOWS_WEIGHT
    val dockWeight = if (isTablet) AppLibraryLayout.TABLET_DOCK_WEIGHT else AppLibraryLayout.PHONE_DOCK_WEIGHT
    val appsWeight = if (isTablet) AppLibraryLayout.TABLET_APPS_WEIGHT else AppLibraryLayout.PHONE_APPS_WEIGHT
    val allAppsCols = if (isTablet) AppLibraryLayout.TABLET_ALL_APPS_COLUMNS else AppLibraryLayout.PHONE_ALL_APPS_COLUMNS

    val showSearch = searchExpanded || searchQuery.isNotEmpty()

    Box(
        modifier = modifier
            .fillMaxHeight()
            .clip(RoundedCornerShape(topStart = 24.dp, bottomStart = 24.dp))
            .background(VeilColors.PureBlack)
            .pointerInput(Unit) {
                val velocityTracker = VelocityTracker()
                detectHorizontalDragGestures(
                    onDragStart = {
                        velocityTracker.resetTracking()
                        onDragStartX()
                    },
                    onDragEnd = { onDragEndX(velocityTracker.calculateVelocity().x) },
                    onDragCancel = { onDragEndX(0f) },
                    onHorizontalDrag = { change, dragAmount ->
                        change.consume()
                        velocityTracker.addPointerInputChange(change)
                        onDragDeltaX(dragAmount)
                    },
                )
            },
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(start = 16.dp, end = rightRailClearance, top = 14.dp, bottom = 14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Optional search bar — collapsed by default so all 3 columns own full height
            AnimatedVisibility(
                visible = showSearch,
                enter = fadeIn(VeilMotion.controlSpring) + expandVertically(VeilMotion.interactiveSizeSpring),
                exit = fadeOut(VeilMotion.dismissSpring) + shrinkVertically(VeilMotion.dismissSizeSpring),
            ) {
                LibrarySearchField(
                    query = searchQuery,
                    onQueryChange = onSearchQueryChange,
                    background = VeilColors.LibrarySearchLandscape,
                    focusRequester = searchFocus,
                    modifier = Modifier.fillMaxWidth().height(38.dp),
                )
            }

            Crossfade(
                targetState = launcher != null,
                animationSpec = VeilMotion.controlSpring,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                label = "landscapeLibraryCrossfade",
            ) { hasLauncher ->
                if (!hasLauncher) {
                    LandscapeSkeletonContent(
                        windowsWeight = windowsWeight,
                        dockWeight = dockWeight,
                        appsWeight = appsWeight,
                        allAppsCols = allAppsCols,
                    )
                } else {
                    Row(
                        modifier = Modifier.fillMaxSize(),
                        horizontalArrangement = Arrangement.spacedBy(15.dp),
                    ) {
                        // Column 1: Windows — 2-column compact grid with titles BELOW thumbnails
                        Column(
                            modifier = Modifier.weight(windowsWeight).fillMaxHeight(),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            SectionHeader("窗口", count = launcher?.windows?.size ?: 0)
                            val flatEntries = remember(groups, expandedStacks.toMap()) {
                                buildList {
                                    groups.forEach { g ->
                                        val expanded = expandedStacks[g.key] == true
                                        if (g.isStackable && !expanded) {
                                            add(WindowGridEntry.Stack(g))
                                        } else {
                                            g.windows.forEach { add(WindowGridEntry.Single(it)) }
                                        }
                                    }
                                }
                            }
                            LazyVerticalGrid(
                                columns = GridCells.Fixed(AppLibraryLayout.WINDOW_GRID_COLUMNS),
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                verticalArrangement = Arrangement.spacedBy(12.dp),
                                contentPadding = PaddingValues(bottom = 14.dp),
                                flingBehavior = flingBehavior,
                                modifier = Modifier
                                    .weight(1f)
                                    .veilElasticOverscroll(Orientation.Vertical),
                            ) {
                                items(
                                    items = flatEntries,
                                    key = { entry ->
                                        when (entry) {
                                            is WindowGridEntry.Stack -> "stack:${entry.group.key}"
                                            is WindowGridEntry.Single -> "win:${entry.window.id}"
                                        }
                                    },
                                    contentType = { entry ->
                                        when (entry) {
                                            is WindowGridEntry.Stack -> "window_stack"
                                            is WindowGridEntry.Single -> "window_card"
                                        }
                                    },
                                ) { entry ->
                                    when (entry) {
                                        is WindowGridEntry.Stack -> {
                                            val firstWin = entry.group.windows.first()
                                            StackedWindowCard(
                                                group = entry.group,
                                                activeWindowId = activeWindowId,
                                                thumbnailKey = firstWin.id,
                                                appIconPath = firstWin.appPath,
                                                assetVersionFlow = assetVersionFlow,
                                                isFetchingThumbnailsFlow = isFetchingThumbnailsFlow,
                                                isRejected = isThumbnailRejected(firstWin.id),
                                                lookupThumbnail = { thumbnailForWindow(firstWin.id) },
                                                lookupIcon = { firstWin.appPath?.let(iconForPath) },
                                                onRenderedThumbnailChanged = onRenderedThumbnailChanged,
                                                fillWidth = true,
                                                onExpand = { expandedStacks[entry.group.key] = true },
                                            )
                                        }
                                        is WindowGridEntry.Single -> WindowThumbnailCard(
                                            window = entry.window,
                                            isActive = entry.window.id == activeWindowId,
                                            thumbnailKey = entry.window.id,
                                            assetVersionFlow = assetVersionFlow,
                                            isFetchingThumbnailsFlow = isFetchingThumbnailsFlow,
                                            isRejected = isThumbnailRejected(entry.window.id),
                                            lookupThumbnail = { thumbnailForWindow(entry.window.id) },
                                            lookupIcon = { entry.window.appPath?.let(iconForPath) },
                                            onRenderedThumbnailChanged = onRenderedThumbnailChanged,
                                            fillWidth = true,
                                            cornerRadius = 10.dp,
                                            onClick = { onSelectWindow(entry.window) },
                                            onClose = { onCloseWindow(entry.window) },
                                        )
                                    }
                                }
                            }
                        }

                        // Column 2: Dock — independent centered rounded capsule (`White@0.10`, `22.dp` radius)
                        Column(
                            modifier = Modifier.weight(dockWeight).fillMaxHeight(),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            SectionHeader("程序坞", count = dockApps.size)
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(22.dp))
                                    .background(Color.White.copy(alpha = 0.10f))
                                    .padding(10.dp),
                                contentAlignment = Alignment.TopCenter,
                            ) {
                                LazyVerticalGrid(
                                    columns = GridCells.Fixed(2),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                    contentPadding = PaddingValues(bottom = 6.dp),
                                    flingBehavior = flingBehavior,
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .veilElasticOverscroll(Orientation.Vertical),
                                ) {
                                    items(
                                        items = dockApps,
                                        key = { it.path },
                                        contentType = { "dock_tile" },
                                    ) { app ->
                                        DockAppTile(
                                            app = app,
                                            assetVersionFlow = assetVersionFlow,
                                            lookupIcon = { iconForPath(app.path) },
                                            iconSize = if (isTablet) 50.dp else 46.dp,
                                            dockMenu = dockMenu?.takeIf { it.first == app.path }?.second,
                                            onTap = { onOpenApp(app.path) },
                                            onLongPress = { onLongPressDock(app) },
                                            onPressMenuItem = { itemPath, title ->
                                                onPressDockMenuItem(app.path, itemPath, title)
                                            },
                                            onDismissMenu = onDismissDockMenu,
                                        )
                                    }
                                }
                            }
                        }

                        // Column 3: All Apps — clean 3-col phone / 5-col tablet
                        Column(
                            modifier = Modifier.weight(appsWeight).fillMaxHeight(),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            SectionHeader("全部应用", count = allApps.size)
                            LazyVerticalGrid(
                                columns = GridCells.Fixed(allAppsCols),
                                horizontalArrangement = Arrangement.spacedBy(14.dp),
                                verticalArrangement = Arrangement.spacedBy(14.dp),
                                contentPadding = PaddingValues(bottom = 14.dp),
                                flingBehavior = flingBehavior,
                                modifier = Modifier
                                    .weight(1f)
                                    .veilElasticOverscroll(Orientation.Vertical),
                            ) {
                                items(
                                    items = allApps,
                                    key = { it.path },
                                    contentType = { "all_app_tile" },
                                ) { app ->
                                    AllAppGridItem(
                                        app = app,
                                        assetVersionFlow = assetVersionFlow,
                                        lookupIcon = { iconForPath(app.path) },
                                        iconSize = if (isTablet) 52.dp else 50.dp,
                                        onClick = { onOpenApp(app.path) },
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private sealed interface WindowGridEntry {
    data class Single(val window: LauncherWindow) : WindowGridEntry
    data class Stack(val group: WindowAppGroup) : WindowGridEntry
}

/**
 * iOS-aligned portrait grouped windows section:
 * - `.peek`: compact 1-row horizontal strip
 * - `.large`: spring-animated 2-row app-grouped reflow (`PortraitWindowReflowPlanner`)
 * - Exact true-aspect `96.dp`-tall rounded-`10.dp` cards with `8.dp` intra-group / `14.dp` inter-group spacing.
 */
@Composable
private fun PortraitGroupedWindowsSection(
    groups: List<WindowAppGroup>,
    activeWindowId: UInt?,
    targetRows: Int,
    searchQuery: String,
    expandedStacks: MutableMap<String, Boolean>,
    isDragging: Boolean,
    density: androidx.compose.ui.unit.Density,
    flingBehavior: androidx.compose.foundation.gestures.FlingBehavior,
    assetVersionFlow: StateFlow<Long>?,
    isFetchingThumbnailsFlow: StateFlow<Boolean>?,
    thumbnailForWindow: (UInt) -> Bitmap?,
    isThumbnailRejected: (UInt) -> Boolean,
    iconForPath: (String) -> Bitmap?,
    onRenderedThumbnailChanged: (UInt, Boolean) -> Unit,
    onSelectWindow: (LauncherWindow) -> Unit,
    onCloseWindow: (LauncherWindow) -> Unit,
) {
    val expandedKeysSnapshot = expandedStacks.entries
        .filter { it.value }
        .mapTo(HashSet()) { it.key }
    val plan = remember(groups, targetRows, expandedKeysSnapshot, searchQuery) {
        PortraitWindowReflowPlanner.plan(
            groups = groups,
            targetRows = targetRows,
            stackThreshold = if (searchQuery.isNotBlank()) null else PortraitWindowReflowPlanner.STACK_THRESHOLD,
            expandedGroupKeys = expandedKeysSnapshot,
        )
    }
    val scrollState = rememberScrollState()
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(scrollState, flingBehavior = flingBehavior)
            .veilElasticOverscroll(Orientation.Horizontal, maxSpanDp = 140.dp)
            .animateContentSize(animationSpec = VeilMotion.interactiveSizeSpring),
    ) {
        Box(
            modifier = Modifier
                .padding(horizontal = 16.dp)
                .size(width = plan.canvasWidthDp.dp, height = plan.canvasHeightDp.dp),
        ) {
            plan.groups.forEach { placedGroup ->
                key(placedGroup.group.key) {
                    val targetOffset = with(density) {
                        IntOffset(placedGroup.xDp.dp.roundToPx(), placedGroup.yDp.dp.roundToPx())
                    }
                    val animatedOffset by animateIntOffsetAsState(
                        targetValue = targetOffset,
                        animationSpec = VeilMotion.interactiveOffsetSpring,
                        label = "portraitGroupOffset_${placedGroup.group.key}",
                    )
                    PortraitWindowGroupBlock(
                        placedGroup = placedGroup,
                        activeWindowId = activeWindowId,
                        isDragging = isDragging,
                        density = density,
                        assetVersionFlow = assetVersionFlow,
                        isFetchingThumbnailsFlow = isFetchingThumbnailsFlow,
                        thumbnailForWindow = thumbnailForWindow,
                        isThumbnailRejected = isThumbnailRejected,
                        iconForPath = iconForPath,
                        onRenderedThumbnailChanged = onRenderedThumbnailChanged,
                        onExpandStack = { expandedStacks[placedGroup.group.key] = true },
                        onCollapseStack = { expandedStacks[placedGroup.group.key] = false },
                        onSelectWindow = onSelectWindow,
                        onCloseWindow = onCloseWindow,
                        modifier = Modifier
                            .offset { animatedOffset }
                            .size(width = placedGroup.widthDp.dp, height = placedGroup.heightDp.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun PortraitWindowGroupBlock(
    placedGroup: PlacedPortraitGroup,
    activeWindowId: UInt?,
    isDragging: Boolean,
    density: androidx.compose.ui.unit.Density,
    assetVersionFlow: StateFlow<Long>?,
    isFetchingThumbnailsFlow: StateFlow<Boolean>?,
    thumbnailForWindow: (UInt) -> Bitmap?,
    isThumbnailRejected: (UInt) -> Boolean,
    iconForPath: (String) -> Bitmap?,
    onRenderedThumbnailChanged: (UInt, Boolean) -> Unit,
    onExpandStack: () -> Unit,
    onCollapseStack: () -> Unit,
    onSelectWindow: (LauncherWindow) -> Unit,
    onCloseWindow: (LauncherWindow) -> Unit,
    modifier: Modifier = Modifier,
) {
    val group = placedGroup.group
    val appIcon = rememberCachedImageBitmap(
        key = group.appPath,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = false,
        lookup = { group.appPath?.let(iconForPath) },
    )
    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(PortraitWindowReflowPlanner.HEADER_TO_TILES_SPACING_DP.dp),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(PortraitWindowReflowPlanner.GROUP_HEADER_HEIGHT_DP.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(16.dp)
                    .clip(RoundedCornerShape(4.dp))
                    .background(Color.White.copy(alpha = 0.12f)),
                contentAlignment = Alignment.Center,
            ) {
                if (appIcon != null) {
                    Image(
                        bitmap = appIcon,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize(),
                    )
                } else {
                    Icon(
                        imageVector = Icons.Rounded.DesktopMac,
                        contentDescription = null,
                        tint = Color.White.copy(alpha = 0.55f),
                        modifier = Modifier.size(11.dp),
                    )
                }
            }
            Text(
                text = group.appName,
                color = VeilColors.PrimaryTitle,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false),
            )
            if (group.windows.size > 1) {
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.14f))
                        .padding(horizontal = 5.dp, vertical = 1.dp),
                ) {
                    Text(
                        text = group.windows.size.toString(),
                        color = VeilColors.SecondaryText,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
            if (placedGroup.canCollapseStack) {
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.12f))
                        .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onCollapseStack)
                        .padding(horizontal = 7.dp, vertical = 2.dp),
                ) {
                    Text(
                        text = "收起",
                        color = VeilColors.PrimaryTitle,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Medium,
                    )
                }
            }
        }

        Box(
            modifier = Modifier.size(
                width = placedGroup.tilesCanvasWidthDp.dp,
                height = placedGroup.tilesCanvasHeightDp.dp,
            ),
        ) {
            placedGroup.tiles.forEach { tile ->
                val tileKey = if (tile.isStackCard) "pstack:${tile.groupKey}" else "pwin:${tile.window.id}"
                key(tileKey) {
                    val targetTileOffset = with(density) {
                        IntOffset(tile.localXDp.dp.roundToPx(), tile.localYDp.dp.roundToPx())
                    }
                    val animTileOffset by animateIntOffsetAsState(
                        targetValue = targetTileOffset,
                        animationSpec = VeilMotion.interactiveOffsetSpring,
                        label = "portraitTileOffset_$tileKey",
                    )
                    if (tile.isStackCard) {
                        StackedWindowCard(
                            group = group,
                            activeWindowId = activeWindowId,
                            thumbnailKey = tile.window.id,
                            appIconPath = tile.window.appPath,
                            assetVersionFlow = assetVersionFlow,
                            isFetchingThumbnailsFlow = isFetchingThumbnailsFlow,
                            isRejected = isThumbnailRejected(tile.window.id),
                            lookupThumbnail = { thumbnailForWindow(tile.window.id) },
                            lookupIcon = { tile.window.appPath?.let(iconForPath) },
                            onRenderedThumbnailChanged = onRenderedThumbnailChanged,
                            cardWidth = tile.widthDp.dp,
                            thumbHeight = tile.thumbHeightDp.dp,
                            onExpand = { if (!isDragging) onExpandStack() },
                            modifier = Modifier.offset { animTileOffset },
                        )
                    } else {
                        WindowThumbnailCard(
                            window = tile.window,
                            isActive = tile.window.id == activeWindowId,
                            thumbnailKey = tile.window.id,
                            assetVersionFlow = assetVersionFlow,
                            isFetchingThumbnailsFlow = isFetchingThumbnailsFlow,
                            isRejected = isThumbnailRejected(tile.window.id),
                            lookupThumbnail = { thumbnailForWindow(tile.window.id) },
                            lookupIcon = { tile.window.appPath?.let(iconForPath) },
                            onRenderedThumbnailChanged = onRenderedThumbnailChanged,
                            cardWidth = tile.widthDp.dp,
                            thumbHeight = tile.thumbHeightDp.dp,
                            cornerRadius = PortraitWindowReflowPlanner.CARD_CORNER_RADIUS_DP.dp,
                            onClick = { onSelectWindow(tile.window) },
                            onClose = { onCloseWindow(tile.window) },
                            modifier = Modifier.offset { animTileOffset },
                        )
                    }
                }
            }
        }
    }
}

/**
 * Infinite decorative shimmer brush — the ONLY `tween` retained in AppLibraryDrawer.
 */
@Composable
private fun rememberSkeletonBrush(): Brush {
    val transition = rememberInfiniteTransition(label = "librarySkeletonShimmer")
    val shift by transition.animateFloat(
        initialValue = -0.6f,
        targetValue = 1.6f,
        animationSpec = infiniteRepeatable(
            animation = tween(AppLibraryLayout.SKELETON_SHIMMER_MS, easing = LinearEasing),
            repeatMode = RepeatMode.Restart,
        ),
        label = "shimmerShift",
    )
    return Brush.linearGradient(
        colors = listOf(VeilColors.SkeletonStart, VeilColors.SkeletonEnd, VeilColors.SkeletonStart),
        start = Offset(shift * 600f, 0f),
        end = Offset(shift * 600f + 280f, 220f),
    )
}

@Composable
private fun LandscapeSkeletonContent(
    windowsWeight: Float,
    dockWeight: Float,
    appsWeight: Float,
    allAppsCols: Int,
) {
    val brush = rememberSkeletonBrush()
    Row(
        modifier = Modifier.fillMaxSize(),
        horizontalArrangement = Arrangement.spacedBy(15.dp),
    ) {
        Column(modifier = Modifier.weight(windowsWeight), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(52.dp, 14.dp).clip(CircleShape).background(brush))
            repeat(2) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    repeat(2) {
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Box(
                                Modifier
                                    .fillMaxWidth()
                                    .aspectRatio(AppLibraryLayout.WINDOW_CARD_ASPECT)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(brush),
                            )
                            Box(Modifier.fillMaxWidth(0.7f).height(10.dp).clip(CircleShape).background(brush))
                        }
                    }
                }
            }
        }
        Column(
            modifier = Modifier.weight(dockWeight),
            verticalArrangement = Arrangement.spacedBy(10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(Modifier.size(44.dp, 14.dp).clip(CircleShape).background(brush))
            Box(
                Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(22.dp))
                    .background(brush),
            )
        }
        Column(modifier = Modifier.weight(appsWeight), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(64.dp, 14.dp).clip(CircleShape).background(brush))
            repeat(3) {
                Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    repeat(allAppsCols) {
                        Column(
                            modifier = Modifier.weight(1f),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(Modifier.size(50.dp).clip(RoundedCornerShape(13.dp)).background(brush))
                            Box(Modifier.fillMaxWidth(0.75f).height(9.dp).clip(CircleShape).background(brush))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PortraitSkeletonContent() {
    val brush = rememberSkeletonBrush()
    Column(
        modifier = Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(52.dp, 14.dp).clip(CircleShape).background(brush))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                repeat(2) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Box(
                            Modifier
                                .size(width = 148.dp, height = 124.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .background(brush),
                        )
                        Box(Modifier.size(90.dp, 10.dp).clip(CircleShape).background(brush))
                    }
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(76.dp).clip(RoundedCornerShape(22.dp)).background(brush))
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            repeat(3) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    repeat(4) {
                        Column(
                            modifier = Modifier.weight(1f),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(Modifier.size(56.dp).clip(RoundedCornerShape(14.dp)).background(brush))
                            Box(Modifier.fillMaxWidth(0.7f).height(9.dp).clip(CircleShape).background(brush))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SectionHeader(title: String, count: Int) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            text = title,
            color = VeilColors.PrimaryTitle,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
        )
        Text(
            text = count.toString(),
            color = VeilColors.CountText,
            fontSize = 12.sp,
            fontWeight = FontWeight.Medium,
        )
    }
}

@Composable
private fun WindowPreviewSurface(
    thumbnail: ImageBitmap?,
    appIcon: ImageBitmap?,
    contentDescription: String,
    isFetchingThumbnails: Boolean,
    isRejected: Boolean,
    modifier: Modifier = Modifier,
) {
    val hadInitial = remember { thumbnail != null }
    val imageAlpha by animateFloatAsState(
        targetValue = if (thumbnail != null) 1f else 0f,
        animationSpec = VeilMotion.controlSpring,
        label = "windowThumbFadeIn",
    )
    Box(modifier = modifier) {
        if (thumbnail == null || (!hadInitial && imageAlpha < 0.99f)) {
            if (isFetchingThumbnails && !isRejected) {
                val brush = rememberSkeletonBrush()
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(brush),
                ) {
                    if (appIcon != null) {
                        Image(
                            bitmap = appIcon,
                            contentDescription = null,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .padding(6.dp)
                                .size(16.dp)
                                .clip(RoundedCornerShape(4.dp))
                                .graphicsLayer { alpha = 0.55f },
                        )
                    }
                }
            } else {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(
                            Brush.verticalGradient(
                                colors = listOf(Color(0xFF23252B), Color(0xFF17181C)),
                            ),
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    if (appIcon != null) {
                        Image(
                            bitmap = appIcon,
                            contentDescription = null,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier
                                .size(34.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .graphicsLayer { alpha = 0.90f },
                        )
                    } else {
                        Icon(
                            imageVector = Icons.Rounded.DesktopMac,
                            contentDescription = null,
                            tint = Color.White.copy(alpha = 0.28f),
                            modifier = Modifier.size(22.dp),
                        )
                    }
                }
            }
        }
        if (thumbnail != null) {
            Image(
                bitmap = thumbnail,
                contentDescription = contentDescription,
                contentScale = ContentScale.Crop,
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer { alpha = if (hadInitial) 1f else imageAlpha },
            )
        }
    }
}

@Composable
private fun WindowThumbnailCard(
    window: LauncherWindow,
    isActive: Boolean,
    thumbnailKey: UInt,
    assetVersionFlow: StateFlow<Long>?,
    isFetchingThumbnailsFlow: StateFlow<Boolean>? = null,
    isRejected: Boolean = false,
    lookupThumbnail: () -> Bitmap?,
    lookupIcon: () -> Bitmap? = { null },
    onRenderedThumbnailChanged: (UInt, Boolean) -> Unit = { _, _ -> },
    cornerRadius: Dp,
    fillWidth: Boolean = false,
    cardWidth: Dp = 148.dp,
    thumbHeight: Dp? = null,
    onClick: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val thumbnail = rememberCachedImageBitmap(
        key = thumbnailKey,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = true,
        lookup = lookupThumbnail,
    )
    val appIcon = rememberCachedImageBitmap(
        key = window.appPath,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = false,
        lookup = lookupIcon,
    )
    val isFetching = if (isFetchingThumbnailsFlow != null) {
        val fetching by isFetchingThumbnailsFlow.collectAsState()
        fetching
    } else {
        false
    }
    DisposableEffect(thumbnailKey, thumbnail != null) {
        onRenderedThumbnailChanged(thumbnailKey, thumbnail != null)
        onDispose { }
    }
    val borderColor = if (isActive) VeilColors.WindowBorderActive else VeilColors.WindowBorderInactive
    val borderWidth = if (isActive) 1.5.dp else 0.75.dp
    val widthModifier = if (fillWidth) Modifier.fillMaxWidth() else Modifier.width(cardWidth)
    val thumbSizeModifier = if (thumbHeight != null) {
        Modifier.fillMaxWidth().height(thumbHeight)
    } else {
        Modifier.fillMaxWidth().aspectRatio(AppLibraryLayout.WINDOW_CARD_ASPECT)
    }

    Column(
        modifier = modifier.then(widthModifier).veilClickable(VeilPressStyle.TILE, onClick = onClick),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Box(
            modifier = thumbSizeModifier
                .clip(RoundedCornerShape(cornerRadius))
                .background(VeilColors.WindowPlaceholderDark)
                .border(borderWidth, borderColor, RoundedCornerShape(cornerRadius)),
        ) {
            WindowPreviewSurface(
                thumbnail = thumbnail,
                appIcon = appIcon,
                contentDescription = window.title,
                isFetchingThumbnails = isFetching,
                isRejected = isRejected,
                modifier = Modifier.fillMaxSize(),
            )

            // Close × button in top-end corner
            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(5.dp)
                    .size(20.dp)
                    .clip(CircleShape)
                    .background(Color.Black.copy(alpha = 0.62f))
                    .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onClose),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = "关闭窗口",
                    tint = Color.White,
                    modifier = Modifier.size(12.dp),
                )
            }
        }

        // Clean single-line title BELOW thumbnail
        Text(
            text = window.title.ifBlank { window.appName },
            color = if (isActive) Color.White else VeilColors.PrimaryTitle,
            fontSize = 10.5.sp,
            fontWeight = if (isActive) FontWeight.SemiBold else FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 2.dp),
        )
    }
}

@Composable
private fun StackedWindowCard(
    group: WindowAppGroup,
    activeWindowId: UInt?,
    thumbnailKey: UInt,
    appIconPath: String? = null,
    assetVersionFlow: StateFlow<Long>?,
    isFetchingThumbnailsFlow: StateFlow<Boolean>? = null,
    isRejected: Boolean = false,
    lookupThumbnail: () -> Bitmap?,
    lookupIcon: () -> Bitmap? = { null },
    onRenderedThumbnailChanged: (UInt, Boolean) -> Unit = { _, _ -> },
    fillWidth: Boolean = false,
    cardWidth: Dp = 148.dp,
    thumbHeight: Dp? = null,
    onExpand: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val thumbnail = rememberCachedImageBitmap(
        key = thumbnailKey,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = true,
        lookup = lookupThumbnail,
    )
    val appIcon = rememberCachedImageBitmap(
        key = appIconPath ?: group.appPath,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = false,
        lookup = lookupIcon,
    )
    val isFetching = if (isFetchingThumbnailsFlow != null) {
        val fetching by isFetchingThumbnailsFlow.collectAsState()
        fetching
    } else {
        false
    }
    DisposableEffect(thumbnailKey, thumbnail != null) {
        onRenderedThumbnailChanged(thumbnailKey, thumbnail != null)
        onDispose { }
    }
    val first = group.windows.first()
    val isActive = group.windows.any { it.id == activeWindowId }
    val widthModifier = if (fillWidth) Modifier.fillMaxWidth() else Modifier.width(cardWidth)
    val thumbSizeModifier = if (thumbHeight != null) {
        Modifier.fillMaxWidth().height(thumbHeight)
    } else {
        Modifier.fillMaxWidth().aspectRatio(AppLibraryLayout.WINDOW_CARD_ASPECT)
    }

    Column(
        modifier = modifier.then(widthModifier).veilClickable(VeilPressStyle.TILE, onClick = onExpand),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Box(
            modifier = thumbSizeModifier,
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(start = 10.dp, top = 6.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.Black.copy(alpha = 0.28f))
                    .border(0.75.dp, VeilColors.WindowBorderInactive, RoundedCornerShape(10.dp)),
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(start = 5.dp, end = 5.dp, top = 3.dp, bottom = 3.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.Black.copy(alpha = 0.48f))
                    .border(0.75.dp, VeilColors.WindowBorderInactive, RoundedCornerShape(10.dp)),
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(end = 10.dp, bottom = 6.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(VeilColors.WindowPlaceholderDark)
                    .border(
                        if (isActive) 1.5.dp else 0.75.dp,
                        if (isActive) VeilColors.WindowBorderActive else VeilColors.WindowBorderInactive,
                        RoundedCornerShape(10.dp),
                    ),
            ) {
                WindowPreviewSurface(
                    thumbnail = thumbnail,
                    appIcon = appIcon,
                    contentDescription = first.appName,
                    isFetchingThumbnails = isFetching,
                    isRejected = isRejected,
                    modifier = Modifier.fillMaxSize(),
                )
                Box(
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(5.dp)
                        .clip(CircleShape)
                        .background(VeilColors.StackBadgeBg)
                        .border(0.5.dp, Color.White.copy(alpha = 0.16f), CircleShape)
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                ) {
                    Text(
                        text = "${group.windows.size}",
                        color = VeilColors.PrimaryTitle,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
        Text(
            text = first.appName,
            color = VeilColors.PrimaryTitle,
            fontSize = 10.5.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 2.dp),
        )
    }
}

@Composable
private fun DockAppTile(
    app: DockApp,
    assetVersionFlow: StateFlow<Long>?,
    lookupIcon: () -> Bitmap?,
    iconSize: Dp,
    dockMenu: List<MenuItem>?,
    onTap: () -> Unit,
    onLongPress: () -> Unit,
    onPressMenuItem: (path: List<Int>, title: String) -> Unit,
    onDismissMenu: () -> Unit,
) {
    val icon = rememberCachedImageBitmap(
        key = app.path,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = false,
        lookup = lookupIcon,
    )
    val haptic = LocalHapticFeedback.current
    var isPressed by remember { mutableStateOf(false) }

    Box(contentAlignment = Alignment.Center) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier
                .veilPressScale(VeilPressStyle.TILE, pressed = isPressed)
                .pointerInput(app.path) {
                    detectTapGestures(
                        onPress = {
                            isPressed = true
                            try {
                                tryAwaitRelease()
                            } finally {
                                isPressed = false
                            }
                        },
                        onTap = { onTap() },
                        onLongPress = {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            onLongPress()
                        },
                    )
                },
        ) {
            Box(
                modifier = Modifier
                    .size(iconSize)
                    .clip(RoundedCornerShape(12.dp))
                    .background(if (icon != null) Color.Transparent else Color.White.copy(alpha = 0.08f)),
                contentAlignment = Alignment.Center,
            ) {
                if (icon != null) {
                    Image(
                        bitmap = icon,
                        contentDescription = app.name,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize(),
                    )
                } else {
                    Icon(
                        imageVector = Icons.Rounded.Apps,
                        contentDescription = null,
                        tint = Color.White.copy(alpha = 0.6f),
                        modifier = Modifier.size(22.dp),
                    )
                }
            }
            Box(
                modifier = Modifier
                    .size(4.dp)
                    .clip(CircleShape)
                    .background(if (app.isRunning) VeilColors.PrimaryTitle else Color.Transparent),
            )
        }

        DropdownMenu(
            expanded = dockMenu != null,
            onDismissRequest = onDismissMenu,
            modifier = Modifier.background(Color(0xFF1F2126)),
        ) {
            val items = dockMenu.orEmpty()
            if (items.isEmpty()) {
                DropdownMenuItem(
                    text = { Text("打开 ${app.name}", color = VeilColors.PrimaryTitle) },
                    onClick = { onDismissMenu(); onTap() },
                )
            } else {
                items.forEachIndexed { idx, item ->
                    if (item.isSeparator) {
                        HorizontalDivider(color = VeilColors.GroupDivider)
                    } else {
                        val isQuit = item.title.contains("退出") || item.title.lowercase().contains("quit")
                        DropdownMenuItem(
                            enabled = item.isEnabled,
                            text = {
                                Text(
                                    text = item.title,
                                    color = when {
                                        !item.isEnabled -> VeilColors.CountText
                                        isQuit -> VeilColors.ErrorRedSession
                                        else -> VeilColors.PrimaryTitle
                                    },
                                    fontSize = 13.5.sp,
                                )
                            },
                            onClick = {
                                onDismissMenu()
                                onPressMenuItem(listOf(idx), item.title)
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun AllAppGridItem(
    app: LauncherApp,
    assetVersionFlow: StateFlow<Long>?,
    lookupIcon: () -> Bitmap?,
    iconSize: Dp,
    onClick: () -> Unit,
) {
    val icon = rememberCachedImageBitmap(
        key = app.path,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = false,
        lookup = lookupIcon,
    )
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(5.dp),
        modifier = Modifier.veilClickable(VeilPressStyle.TILE, onClick = onClick),
    ) {
        Box(
            modifier = Modifier
                .size(iconSize)
                .clip(RoundedCornerShape(13.dp))
                .background(if (icon != null) Color.Transparent else Color.White.copy(alpha = 0.08f)),
            contentAlignment = Alignment.Center,
        ) {
            if (icon != null) {
                Image(
                    bitmap = icon,
                    contentDescription = app.name,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize(),
                )
            } else {
                Icon(
                    imageVector = Icons.Rounded.Apps,
                    contentDescription = null,
                    tint = Color.White.copy(alpha = 0.5f),
                    modifier = Modifier.size(22.dp),
                )
            }
        }
        Text(
            text = app.name,
            color = VeilColors.PrimaryTitle,
            fontSize = 11.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

@Composable
private fun LibrarySearchField(
    query: String,
    onQueryChange: (String) -> Unit,
    background: Color,
    focusRequester: FocusRequester? = null,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .clip(CircleShape)
            .background(background)
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            imageVector = Icons.Rounded.Search,
            contentDescription = null,
            tint = VeilColors.SecondaryText,
            modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(8.dp))
        Box(modifier = Modifier.weight(1f)) {
            if (query.isEmpty()) {
                Text("搜索窗口或应用", color = VeilColors.SecondaryText, fontSize = 13.5.sp)
            }
            BasicTextField(
                value = query,
                onValueChange = onQueryChange,
                singleLine = true,
                textStyle = TextStyle(color = VeilColors.PrimaryTitle, fontSize = 13.5.sp),
                cursorBrush = SolidColor(VeilColors.LibraryActiveBlue),
                modifier = Modifier
                    .fillMaxWidth()
                    .then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier),
            )
        }
        AnimatedVisibility(
            visible = query.isNotEmpty(),
            enter = fadeIn(VeilMotion.pressSpring) + scaleIn(VeilMotion.pressSpring, 0.72f),
            exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.72f),
        ) {
            Box(
                modifier = Modifier
                    .size(20.dp)
                    .clip(CircleShape)
                    .background(Color.White.copy(alpha = 0.25f))
                    .veilClickable(VeilPressStyle.COMPACT_ICON) { onQueryChange("") },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Rounded.Close, "清除", tint = Color.Black, modifier = Modifier.size(12.dp))
            }
        }
    }
}
