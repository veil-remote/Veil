package com.veil.android.ui.session

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.ui.components.KeycapGlyphText
import com.veil.android.ui.components.VeilGlassSurface
import com.veil.android.ui.components.VeilGlassVariant
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.components.veilElasticOverscroll
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.android.ui.theme.VeilSpringPhysics
import com.veil.protocol.MenuBar
import com.veil.protocol.MenuItem
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.launch
import kotlin.math.floor
import kotlin.math.max

/**
 * Navigation state for the hierarchical macOS menu bar popover (1:1 port of iOS
 * `MenuBarNavigationState` in `NativeMenuBarPopoverView.swift`).
 */
@Immutable
data class MenuBarNavigationState(
    val selectedTopIndex: Int? = null,
    val submenuPath: List<Int> = emptyList(),
) {
    val isAtRoot: Boolean get() = selectedTopIndex == null
    val depth: Int get() = if (selectedTopIndex == null) 0 else 1 + submenuPath.size

    fun pushTopMenu(index: Int): MenuBarNavigationState =
        MenuBarNavigationState(selectedTopIndex = index, submenuPath = emptyList())

    fun pushSubmenu(itemIndex: Int): MenuBarNavigationState =
        if (selectedTopIndex == null) this else copy(submenuPath = submenuPath + itemIndex)

    fun pop(): MenuBarNavigationState = when {
        selectedTopIndex == null -> this
        submenuPath.isEmpty() -> MenuBarNavigationState()
        else -> copy(submenuPath = submenuPath.dropLast(1))
    }

    fun reset(): MenuBarNavigationState = MenuBarNavigationState()

    fun currentItems(fetchedMenus: Map<Int, List<MenuItem>>): List<MenuItem>? {
        val topIndex = selectedTopIndex ?: return null
        var items: List<MenuItem> = fetchedMenus[topIndex] ?: return null
        for (idx in submenuPath) {
            if (idx !in items.indices) return emptyList()
            items = items[idx].submenu ?: return emptyList()
        }
        return items
    }

    fun fullPressPath(itemIndex: Int): List<Int>? {
        val topIndex = selectedTopIndex ?: return null
        return buildList(2 + submenuPath.size) {
            add(topIndex)
            addAll(submenuPath)
            add(itemIndex)
        }
    }

    fun breadcrumbTitle(titles: List<String>, fetchedMenus: Map<Int, List<MenuItem>>): String {
        val topIndex = selectedTopIndex ?: return ""
        val topTitle = titles.getOrNull(topIndex)?.takeIf { it.isNotBlank() } ?: if (topIndex == 0) "Apple" else ""
        if (submenuPath.isEmpty()) return topTitle
        var currentTitle = topTitle
        var items: List<MenuItem> = fetchedMenus[topIndex] ?: return currentTitle
        for (idx in submenuPath) {
            val item = items.getOrNull(idx) ?: break
            if (item.title.isNotBlank()) {
                currentTitle = item.title
            }
            items = item.submenu ?: break
        }
        return currentTitle
    }
}

/**
 * Pure JVM-testable sizing & anchoring constants matching iOS `MenuBarPopoverLayout`.
 */
object MenuBarPopoverLayout {
    const val ROOT_MIN_WIDTH_DP = 198f
    const val ROOT_MAX_WIDTH_DP = 214f
    const val SUBMENU_MIN_WIDTH_DP = 214f
    const val SUBMENU_MAX_WIDTH_DP = 340f
    const val TABLET_MAX_TOTAL_WIDTH_DP = 560f
    const val CORNER_RADIUS_DP = 20f
    const val ROW_HEIGHT_DP = 44f
    const val HORIZONTAL_PADDING_DP = 14f
    const val MARK_COLUMN_WIDTH_DP = 16f
    const val POPOVER_SCREEN_MARGIN_DP = 14f
    const val DIVIDER_HEIGHT_DP = 0.5f

    fun maxHeightDp(screenHeightDp: Float): Float =
        max(180f, floor(screenHeightDp * 0.55f))

    fun estimateTextWidthDp(text: String, fontSizeSp: Float): Float {
        var total = 0f
        for (ch in text) {
            total += when {
                ch.code >= 0x2E80 -> fontSizeSp
                ch == ' ' -> fontSizeSp * 0.28f
                ch.isUpperCase() -> fontSizeSp * 0.68f
                else -> fontSizeSp * 0.56f
            }
        }
        return total
    }

    fun rootColumnWidthDp(titles: List<String>, maxAllowedDp: Float): Float {
        val safeMax = max(ROOT_MIN_WIDTH_DP, maxAllowedDp.coerceAtMost(ROOT_MAX_WIDTH_DP))
        val widest = titles.maxOfOrNull { title ->
            estimateTextWidthDp(if (title == "Apple") "Apple" else title, 16.5f)
        } ?: 80f
        val chrome = HORIZONTAL_PADDING_DP * 2f + 16f + 10f
        return (widest + chrome).coerceIn(ROOT_MIN_WIDTH_DP, safeMax)
    }

    fun submenuColumnWidthDp(
        items: List<MenuItem>?,
        headerTitle: String,
        maxAllowedDp: Float,
    ): Float {
        val safeMax = max(SUBMENU_MIN_WIDTH_DP, maxAllowedDp.coerceAtMost(SUBMENU_MAX_WIDTH_DP))
        val headerNeed = HORIZONTAL_PADDING_DP * 2f + 22f + estimateTextWidthDp(headerTitle, 16.5f)
        if (items.isNullOrEmpty()) {
            return headerNeed.coerceIn(SUBMENU_MIN_WIDTH_DP, safeMax)
        }
        val hasMarks = items.any { !it.mark.isNullOrEmpty() }
        val markExtra = if (hasMarks) MARK_COLUMN_WIDTH_DP + 6f else 0f
        val widestRow = items.filter { !it.isSeparator }.maxOfOrNull { item ->
            val titleW = estimateTextWidthDp(item.title, 16f)
            val trailingW = when {
                !item.submenu.isNullOrEmpty() -> 24f
                !item.shortcut.isNullOrEmpty() -> 16f + estimateTextWidthDp(item.shortcut.orEmpty(), 13f) + 12f
                else -> 0f
            }
            HORIZONTAL_PADDING_DP * 2f + markExtra + titleW + trailingW
        } ?: SUBMENU_MIN_WIDTH_DP
        return max(headerNeed, widestRow).coerceIn(SUBMENU_MIN_WIDTH_DP, safeMax)
    }

    fun totalPopoverWidthDp(
        isRegularWidth: Boolean,
        screenWidthDp: Float,
        navState: MenuBarNavigationState,
        titles: List<String>,
        fetchedMenus: Map<Int, List<MenuItem>>,
    ): Float {
        val available = max(ROOT_MIN_WIDTH_DP, screenWidthDp - POPOVER_SCREEN_MARGIN_DP * 2f)
        val rootW = rootColumnWidthDp(titles, available)
        if (navState.isAtRoot) {
            return rootW
        }
        val headerTitle = navState.breadcrumbTitle(titles, fetchedMenus)
        val items = navState.currentItems(fetchedMenus)
        val subW = submenuColumnWidthDp(items, headerTitle, available)
        return if (isRegularWidth) {
            (rootW + 1f + subW).coerceAtMost(minOf(TABLET_MAX_TOTAL_WIDTH_DP, available))
        } else {
            subW.coerceAtMost(available)
        }
    }

    fun clampedLeadingOffsetDp(
        popoverWidthDp: Float,
        anchorTrailingXDp: Float,
        containerInnerWidthDp: Float,
    ): Float {
        val maxLeading = (containerInnerWidthDp - popoverWidthDp).coerceAtLeast(0f)
        return (anchorTrailingXDp - popoverWidthDp).coerceIn(0f, maxLeading)
    }
}

/**
 * 1:1 Android port of iOS `NativeMenuBarPopoverView`:
 * - Compact vertical root list (`Apple` vector silhouette + hairline divider + `›` chevrons)
 * - In-place hierarchical push/pop submenu navigation with `< Back` header
 * - Leading mark column (only reserved when any sibling has a mark) & right-aligned shortcut glyphs
 * - Tablet two-column split when `isTablet && !navState.isAtRoot`
 * - Downward drag-to-dismiss with upward rubber-band overshoot.
 */
@Composable
fun NativeMenuBarPopover(
    menuBar: MenuBar?,
    fetchedMenus: Map<Int, List<MenuItem>>,
    loadingMenuIndices: Set<Int>,
    menuError: String?,
    navState: MenuBarNavigationState,
    isTablet: Boolean,
    popoverWidth: Dp,
    maxHeight: Dp,
    hazeState: HazeState?,
    blurEnabled: Boolean,
    onNavStateChange: (MenuBarNavigationState) -> Unit,
    onFetchMenu: (pid: Int, index: Int) -> Unit,
    onPressItem: (pid: Int, path: List<Int>) -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val dragOffsetY = remember { Animatable(0f) }
    var rawDragY by remember { mutableFloatStateOf(0f) }
    val dismissDistancePx = with(density) { 72.dp.toPx() }
    val dismissVelocityPx = with(density) { 600.dp.toPx() }

    val dragModifier = Modifier.pointerInput(Unit) {
        val velocityTracker = VelocityTracker()
        detectVerticalDragGestures(
            onDragStart = {
                rawDragY = dragOffsetY.value
                velocityTracker.resetTracking()
                scope.launch { dragOffsetY.stop() }
            },
            onVerticalDrag = { change, dragAmount ->
                change.consume()
                velocityTracker.addPointerInputChange(change)
                rawDragY += dragAmount
                val mapped = if (rawDragY < 0f) {
                    VeilSpringPhysics.rubberBand(rawDragY, 260f)
                } else {
                    rawDragY
                }
                scope.launch { dragOffsetY.snapTo(mapped) }
            },
            onDragEnd = {
                val vy = velocityTracker.calculateVelocity().y
                val offset = dragOffsetY.value
                rawDragY = 0f
                if (offset >= dismissDistancePx || vy >= dismissVelocityPx) {
                    onDismiss()
                } else {
                    scope.launch {
                        dragOffsetY.animateTo(0f, VeilMotion.interactivePixelSpring, initialVelocity = vy)
                    }
                }
            },
            onDragCancel = {
                rawDragY = 0f
                scope.launch { dragOffsetY.animateTo(0f, VeilMotion.interactivePixelSpring) }
            },
        )
    }

    val shape = RoundedCornerShape(MenuBarPopoverLayout.CORNER_RADIUS_DP.dp)
    val dividerColor = Color.White.copy(alpha = 0.16f)

    VeilGlassSurface(
        hazeState = hazeState,
        shape = shape,
        variant = VeilGlassVariant.CONTROL_CENTER,
        blurEnabled = blurEnabled,
        modifier = modifier
            .width(if (menuBar == null) 204.dp else popoverWidth)
            .heightIn(max = maxHeight)
            .graphicsLayer { translationY = dragOffsetY.value },
    ) {
        if (menuBar == null) {
            Row(
                modifier = Modifier
                    .then(dragModifier)
                    .fillMaxWidth()
                    .height(76.dp)
                    .padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                CircularProgressIndicator(
                    modifier = Modifier.size(16.dp),
                    strokeWidth = 2.dp,
                    color = VeilColors.PrimaryTitle,
                )
                Text(
                    text = "正在获取菜单栏…",
                    color = VeilColors.SecondaryText,
                    fontSize = 14.sp,
                )
            }
            return@VeilGlassSurface
        }

        val selectTopMenu: (Int) -> Unit = { index ->
            val next = navState.pushTopMenu(index)
            onNavStateChange(next)
            if (index !in fetchedMenus && index !in loadingMenuIndices) {
                onFetchMenu(menuBar.pid, index)
            }
        }

        if (isTablet && !navState.isAtRoot) {
            val rootColWidth = MenuBarPopoverLayout.rootColumnWidthDp(
                titles = menuBar.titles,
                maxAllowedDp = MenuBarPopoverLayout.ROOT_MAX_WIDTH_DP,
            ).dp
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = maxHeight),
            ) {
                MenuBarRootColumn(
                    titles = menuBar.titles,
                    selectedIndex = navState.selectedTopIndex,
                    dividerColor = dividerColor,
                    dragModifier = dragModifier,
                    onSelectTopMenu = selectTopMenu,
                    modifier = Modifier.width(rootColWidth),
                )
                Box(
                    modifier = Modifier
                        .width(0.5.dp)
                        .fillMaxHeight()
                        .background(dividerColor),
                )
                MenuBarSubmenuColumn(
                    pid = menuBar.pid,
                    titles = menuBar.titles,
                    fetchedMenus = fetchedMenus,
                    loadingMenuIndices = loadingMenuIndices,
                    menuError = menuError,
                    navState = navState,
                    showBackHeader = navState.depth > 1,
                    dividerColor = dividerColor,
                    dragModifier = dragModifier,
                    onBack = { onNavStateChange(navState.pop()) },
                    onPushSubmenu = { itemIdx -> onNavStateChange(navState.pushSubmenu(itemIdx)) },
                    onRetryFetch = { topIdx -> onFetchMenu(menuBar.pid, topIdx) },
                    onPressItem = { path ->
                        onDismiss()
                        onPressItem(menuBar.pid, path)
                    },
                    modifier = Modifier.weight(1f),
                )
            }
        } else {
            AnimatedContent(
                targetState = navState,
                transitionSpec = {
                    val forward = targetState.depth > initialState.depth ||
                        (targetState.depth == initialState.depth && targetState.selectedTopIndex != initialState.selectedTopIndex)
                    if (forward) {
                        (slideInHorizontally(VeilMotion.interactiveOffsetSpring) { (it * 0.28f).toInt() } +
                            fadeIn(VeilMotion.controlSpring)) togetherWith
                            (slideOutHorizontally(VeilMotion.dismissOffsetSpring) { -(it * 0.22f).toInt() } +
                                fadeOut(VeilMotion.dismissSpring))
                    } else {
                        (slideInHorizontally(VeilMotion.interactiveOffsetSpring) { -(it * 0.28f).toInt() } +
                            fadeIn(VeilMotion.controlSpring)) togetherWith
                            (slideOutHorizontally(VeilMotion.dismissOffsetSpring) { (it * 0.22f).toInt() } +
                                fadeOut(VeilMotion.dismissSpring))
                    }
                },
                label = "nativeMenuBarNav",
            ) { state ->
                if (state.isAtRoot) {
                    MenuBarRootColumn(
                        titles = menuBar.titles,
                        selectedIndex = null,
                        dividerColor = dividerColor,
                        dragModifier = dragModifier,
                        onSelectTopMenu = selectTopMenu,
                        modifier = Modifier.fillMaxWidth(),
                    )
                } else {
                    MenuBarSubmenuColumn(
                        pid = menuBar.pid,
                        titles = menuBar.titles,
                        fetchedMenus = fetchedMenus,
                        loadingMenuIndices = loadingMenuIndices,
                        menuError = menuError,
                        navState = state,
                        showBackHeader = true,
                        dividerColor = dividerColor,
                        dragModifier = dragModifier,
                        onBack = { onNavStateChange(state.pop()) },
                        onPushSubmenu = { itemIdx -> onNavStateChange(state.pushSubmenu(itemIdx)) },
                        onRetryFetch = { topIdx -> onFetchMenu(menuBar.pid, topIdx) },
                        onPressItem = { path ->
                            onDismiss()
                            onPressItem(menuBar.pid, path)
                        },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
        }
    }
}

@Composable
private fun MenuBarRootColumn(
    titles: List<String>,
    selectedIndex: Int?,
    dividerColor: Color,
    dragModifier: Modifier,
    onSelectTopMenu: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .veilElasticOverscroll(Orientation.Vertical, maxSpanDp = 120.dp)
            .verticalScroll(rememberScrollState())
            .padding(vertical = 6.dp),
    ) {
        titles.forEachIndexed { index, rawTitle ->
            val isApple = index == 0 && (rawTitle.equals("Apple", ignoreCase = true) || rawTitle == "\uF8FF" || rawTitle.isBlank())
            val isSelected = selectedIndex == index
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .then(if (index == 0) dragModifier else Modifier)
                    .height(MenuBarPopoverLayout.ROW_HEIGHT_DP.dp)
                    .padding(horizontal = 6.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(if (isSelected) Color.White.copy(alpha = 0.14f) else Color.Transparent)
                    .veilClickable(VeilPressStyle.ROW) { onSelectTopMenu(index) }
                    .padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                if (isApple) {
                    AppleLogoGlyph(
                        color = VeilColors.PrimaryTitle,
                        modifier = Modifier.size(16.dp),
                    )
                } else {
                    Text(
                        text = rawTitle,
                        color = VeilColors.PrimaryTitle,
                        fontSize = 16.5.sp,
                        fontWeight = FontWeight.Normal,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                }
                Spacer(Modifier.width(8.dp))
                Icon(
                    imageVector = Icons.Rounded.ChevronRight,
                    contentDescription = null,
                    tint = Color.White.copy(alpha = 0.45f),
                    modifier = Modifier.size(17.dp),
                )
            }
            if (index == 0 && titles.size > 1) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = MenuBarPopoverLayout.HORIZONTAL_PADDING_DP.dp, vertical = 4.dp)
                        .height(MenuBarPopoverLayout.DIVIDER_HEIGHT_DP.dp)
                        .background(dividerColor),
                )
            }
        }
    }
}

@Composable
private fun MenuBarSubmenuColumn(
    pid: Int,
    titles: List<String>,
    fetchedMenus: Map<Int, List<MenuItem>>,
    loadingMenuIndices: Set<Int>,
    menuError: String?,
    navState: MenuBarNavigationState,
    showBackHeader: Boolean,
    dividerColor: Color,
    dragModifier: Modifier,
    onBack: () -> Unit,
    onPushSubmenu: (Int) -> Unit,
    onRetryFetch: (Int) -> Unit,
    onPressItem: (List<Int>) -> Unit,
    modifier: Modifier = Modifier,
) {
    val topIndex = navState.selectedTopIndex ?: return
    val isLoading = topIndex in loadingMenuIndices && topIndex !in fetchedMenus
    val items = navState.currentItems(fetchedMenus)
    val headerTitle = navState.breadcrumbTitle(titles, fetchedMenus)
    val isAppleHeader = navState.submenuPath.isEmpty() && topIndex == 0 &&
        (headerTitle.equals("Apple", ignoreCase = true) || headerTitle == "\uF8FF")

    Column(modifier = modifier) {
        if (showBackHeader) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .then(dragModifier)
                    .height(MenuBarPopoverLayout.ROW_HEIGHT_DP.dp)
                    .veilClickable(VeilPressStyle.ROW, onClick = onBack)
                    .padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.ChevronLeft,
                    contentDescription = "返回",
                    tint = VeilColors.PrimaryTitle,
                    modifier = Modifier.size(20.dp),
                )
                if (isAppleHeader) {
                    AppleLogoGlyph(
                        color = VeilColors.PrimaryTitle,
                        modifier = Modifier.size(15.dp),
                    )
                } else {
                    Text(
                        text = headerTitle,
                        color = VeilColors.PrimaryTitle,
                        fontSize = 16.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(MenuBarPopoverLayout.DIVIDER_HEIGHT_DP.dp)
                    .background(dividerColor),
            )
        }

        when {
            isLoading -> {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(72.dp)
                        .padding(horizontal = MenuBarPopoverLayout.HORIZONTAL_PADDING_DP.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.dp,
                        color = VeilColors.PrimaryTitle,
                    )
                    Text("加载中…", color = VeilColors.SecondaryText, fontSize = 14.5.sp)
                }
            }
            items == null && menuError != null -> {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(menuError, color = VeilColors.SecondaryText, fontSize = 13.5.sp)
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .background(Color.White.copy(alpha = 0.14f))
                            .veilClickable(VeilPressStyle.CONTROL) { onRetryFetch(topIndex) }
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                    ) {
                        Text("重试", color = VeilColors.PrimaryTitle, fontSize = 13.5.sp, fontWeight = FontWeight.Medium)
                    }
                }
            }
            items.isNullOrEmpty() -> {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(64.dp)
                        .padding(horizontal = MenuBarPopoverLayout.HORIZONTAL_PADDING_DP.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    Text("无可用菜单项", color = VeilColors.SecondaryText, fontSize = 14.sp)
                }
            }
            else -> {
                val hasMarks = items.any { !it.mark.isNullOrEmpty() }
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .veilElasticOverscroll(Orientation.Vertical, maxSpanDp = 160.dp)
                        .verticalScroll(rememberScrollState())
                        .padding(vertical = 6.dp),
                ) {
                    items.forEachIndexed { itemIdx, item ->
                        if (item.isSeparator) {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = MenuBarPopoverLayout.HORIZONTAL_PADDING_DP.dp, vertical = 5.dp)
                                    .height(MenuBarPopoverLayout.DIVIDER_HEIGHT_DP.dp)
                                    .background(dividerColor),
                            )
                        } else {
                            val hasSubmenu = !item.submenu.isNullOrEmpty()
                            val interactive = item.isEnabled || hasSubmenu
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = MenuBarPopoverLayout.ROW_HEIGHT_DP.dp)
                                    .padding(horizontal = 6.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .alpha(if (item.isEnabled) 1f else 0.35f)
                                    .veilClickable(VeilPressStyle.ROW, enabled = interactive) {
                                        if (hasSubmenu) {
                                            onPushSubmenu(itemIdx)
                                        } else {
                                            val pressPath = navState.fullPressPath(itemIdx) ?: return@veilClickable
                                            onPressItem(pressPath)
                                        }
                                    }
                                    .padding(horizontal = 8.dp, vertical = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                if (hasMarks) {
                                    Box(
                                        modifier = Modifier.width(MenuBarPopoverLayout.MARK_COLUMN_WIDTH_DP.dp),
                                        contentAlignment = Alignment.CenterStart,
                                    ) {
                                        when (val mark = item.mark) {
                                            "✓" -> Icon(
                                                imageVector = Icons.Rounded.Check,
                                                contentDescription = null,
                                                tint = VeilColors.PrimaryTitle,
                                                modifier = Modifier.size(14.dp),
                                            )
                                            null, "" -> Unit
                                            else -> Text(
                                                text = mark,
                                                color = VeilColors.PrimaryTitle,
                                                fontSize = 14.sp,
                                                fontWeight = FontWeight.Medium,
                                            )
                                        }
                                    }
                                    Spacer(Modifier.width(6.dp))
                                }
                                Text(
                                    text = item.title,
                                    color = VeilColors.PrimaryTitle,
                                    fontSize = 16.sp,
                                    fontWeight = FontWeight.Normal,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                                if (hasSubmenu) {
                                    Spacer(Modifier.width(8.dp))
                                    Icon(
                                        imageVector = Icons.Rounded.ChevronRight,
                                        contentDescription = null,
                                        tint = Color.White.copy(alpha = 0.45f),
                                        modifier = Modifier.size(17.dp),
                                    )
                                } else {
                                    item.shortcut?.takeIf { it.isNotEmpty() }?.let { shortcut ->
                                        Spacer(Modifier.width(12.dp))
                                        KeycapGlyphText(
                                            text = shortcut,
                                            color = VeilColors.SecondaryText,
                                            fontSize = 13.sp,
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
}

/**
 * Vector monochrome Apple logo silhouette (avoids rendering `\uF8FF` Private-Use-Area tofu on Android).
 */
@Composable
private fun AppleLogoGlyph(
    color: Color,
    modifier: Modifier = Modifier,
) {
    Canvas(modifier = modifier) {
        val sx = size.width / 24f
        val sy = size.height / 24f
        val leaf = Path().apply {
            moveTo(15.2f * sx, 2.2f * sy)
            cubicTo(13.8f * sx, 2.3f * sy, 12.1f * sx, 3.2f * sy, 11.4f * sx, 4.4f * sy)
            cubicTo(10.8f * sx, 5.4f * sy, 10.7f * sx, 6.6f * sy, 10.9f * sx, 7.1f * sy)
            cubicTo(12.5f * sx, 7.2f * sy, 14.1f * sx, 6.2f * sy, 14.8f * sx, 5.0f * sy)
            cubicTo(15.5f * sx, 3.9f * sy, 15.4f * sx, 2.7f * sy, 15.2f * sx, 2.2f * sy)
            close()
        }
        val body = Path().apply {
            moveTo(18.7f * sx, 12.9f * sy)
            cubicTo(18.7f * sx, 10.5f * sy, 20.6f * sx, 9.2f * sy, 20.7f * sx, 9.1f * sy)
            cubicTo(19.6f * sx, 7.5f * sy, 17.9f * sx, 7.3f * sy, 17.3f * sx, 7.2f * sy)
            cubicTo(15.8f * sx, 7.1f * sy, 14.3f * sx, 8.1f * sy, 13.5f * sx, 8.1f * sy)
            cubicTo(12.7f * sx, 8.1f * sy, 11.5f * sx, 7.2f * sy, 10.2f * sx, 7.3f * sy)
            cubicTo(8.5f * sx, 7.3f * sy, 6.9f * sx, 8.3f * sy, 6.0f * sx, 9.8f * sy)
            cubicTo(4.2f * sx, 12.9f * sy, 5.5f * sx, 17.5f * sy, 7.2f * sx, 20.0f * sy)
            cubicTo(8.1f * sx, 21.2f * sy, 9.1f * sx, 22.5f * sy, 10.4f * sx, 22.5f * sy)
            cubicTo(11.7f * sx, 22.4f * sy, 12.2f * sx, 21.7f * sy, 13.7f * sx, 21.7f * sy)
            cubicTo(15.2f * sx, 21.7f * sy, 15.6f * sx, 22.5f * sy, 17.0f * sx, 22.5f * sy)
            cubicTo(18.3f * sx, 22.4f * sy, 19.2f * sx, 21.3f * sy, 20.0f * sx, 20.1f * sy)
            cubicTo(21.0f * sx, 18.7f * sy, 21.4f * sx, 17.3f * sy, 21.4f * sx, 17.2f * sy)
            cubicTo(21.3f * sx, 17.2f * sy, 18.7f * sx, 16.2f * sy, 18.7f * sx, 12.9f * sy)
            close()
        }
        drawPath(leaf, color = color)
        drawPath(body, color = color)
    }
}
