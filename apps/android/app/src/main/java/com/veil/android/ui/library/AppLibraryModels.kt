package com.veil.android.ui.library

import androidx.compose.runtime.Immutable
import com.veil.protocol.DockApp
import com.veil.protocol.LauncherApp
import com.veil.protocol.LauncherWindow

import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

/**
 * Window grouping for the App Library drawer (blueprint §2.3):
 * - Multi-window app groups first (descending window count)
 * - Then the active app group
 * - Then remaining groups preserving recent order
 * - Any group with >= 4 windows defaults to a 3-layer stacked card with count badge.
 */
@Immutable
data class WindowAppGroup(
    val key: String,
    val appName: String,
    val appPath: String?,
    val windows: List<LauncherWindow>,
) {
    val isStackable: Boolean get() = windows.size >= 4
}

/**
 * Pure top safe-area clearance calculator for the portrait `.bottom` drawer so the `.large` grabber
 * clears punch-hole cutouts and HyperOS/Android notification-shade gesture zones while pure `#000000`
 * background bleeds all the way to `y = 0`.
 */
object PortraitDrawerSafeArea {
    const val EXTRA_TOP_CLEARANCE_DP = 12f
    const val MIN_LARGE_TOP_INSET_DP = 56f
    const val GRABBER_HIT_HEIGHT_DP = 20f
    const val GRABBER_VISUAL_TOP_PADDING_DP = 6f

    fun computeTopSafeInsetDp(
        statusBarTopDp: Float,
        cutoutTopDp: Float,
        mandatoryGesturesTopDp: Float = 0f,
    ): Float {
        val rawMax = max(
            statusBarTopDp.coerceAtLeast(0f),
            max(cutoutTopDp.coerceAtLeast(0f), mandatoryGesturesTopDp.coerceAtLeast(0f)),
        )
        return max(MIN_LARGE_TOP_INSET_DP, rawMax + EXTRA_TOP_CLEARANCE_DP)
    }

    fun interpolatedTopSpacerDp(
        progress: Float,
        fullScreenEntry: Boolean,
        topSafeInsetDp: Float,
    ): Float {
        val safe = topSafeInsetDp.coerceAtLeast(0f)
        return if (fullScreenEntry) safe else safe * progress.coerceIn(0f, 1f)
    }
}

@Immutable
data class PlacedPortraitTile(
    val window: LauncherWindow,
    val overflowWindows: List<LauncherWindow>,
    val groupKey: String,
    val localXDp: Float,
    val localYDp: Float,
    val widthDp: Float,
    val cellHeightDp: Float,
    val thumbHeightDp: Float,
    val globalRowIndex: Int,
) {
    val isStackCard: Boolean get() = overflowWindows.isNotEmpty()
}

@Immutable
data class PlacedPortraitGroup(
    val group: WindowAppGroup,
    val xDp: Float,
    val yDp: Float,
    val widthDp: Float,
    val heightDp: Float,
    val tilesCanvasWidthDp: Float,
    val tilesCanvasHeightDp: Float,
    val laneIndex: Int,
    val internalRows: Int,
    val tiles: List<PlacedPortraitTile>,
    val isStackCollapsed: Boolean,
    val canCollapseStack: Boolean,
)

@Immutable
data class PortraitWindowReflowPlan(
    val targetRows: Int,
    val effectiveRows: Int,
    val canvasWidthDp: Float,
    val canvasHeightDp: Float,
    val groups: List<PlacedPortraitGroup>,
)

/**
 * Pure Kotlin port of iOS `DrawerWindowReflowPlanner` (`AppLibrarySheetView.swift:1392-1688`).
 * - `.peek`: compact 1-row horizontal scrolling strip
 * - `.large`: 2-row app-grouped reflow with true aspect widths clamped to `[0.58, 2.35]`
 * - Groups with `>= STACK_THRESHOLD` (4) windows collapse to a 3-layer stack card until expanded.
 */
object PortraitWindowReflowPlanner {
    const val CARD_THUMB_HEIGHT_DP = 96f
    const val CARD_CORNER_RADIUS_DP = 10f
    const val TITLE_BLOCK_HEIGHT_DP = 24f
    const val GROUP_HEADER_HEIGHT_DP = 22f
    const val HEADER_TO_TILES_SPACING_DP = 6f
    const val INTRA_GROUP_CARD_SPACING_DP = 8f
    const val INTER_GROUP_SPACING_DP = 14f
    const val LANE_VERTICAL_SPACING_DP = 12f
    const val INTERNAL_ROW_SPACING_DP = 10f
    const val MIN_ASPECT = 0.58f
    const val MAX_ASPECT = 2.35f
    const val DEFAULT_ASPECT = 1.6f
    const val STACK_THRESHOLD = 4
    const val EXPAND_TO_TWO_ROWS_PROGRESS = 0.72f
    const val COLLAPSE_TO_ONE_ROW_PROGRESS = 0.56f

    private data class TileSlot(
        val representative: LauncherWindow,
        val overflow: List<LauncherWindow>,
    )

    private data class GroupEntry(
        val group: WindowAppGroup,
        val slots: List<TileSlot>,
        val isStackCollapsed: Boolean,
        val canCollapseStack: Boolean,
    )

    fun tileWidthDp(
        window: LauncherWindow,
        cardHeightDp: Float = CARD_THUMB_HEIGHT_DP,
    ): Float {
        val rawRatio = if (window.width > 0.0 && window.height > 0.0) {
            (window.width / window.height).toFloat()
        } else {
            DEFAULT_ASPECT
        }
        val clampedRatio = rawRatio.coerceIn(MIN_ASPECT, MAX_ASPECT)
        val rawWidth = cardHeightDp * clampedRatio
        return round(rawWidth * 2f) / 2f
    }

    fun resolveTargetRows(
        progress: Float,
        fullScreenEntry: Boolean,
        currentRows: Int,
        availableHeightDp: Float = 600f,
    ): Int {
        if (availableHeightDp < 340f) return 1
        if (fullScreenEntry) return 2
        val p = progress.coerceIn(0f, 1f)
        return when {
            currentRows >= 2 && p <= COLLAPSE_TO_ONE_ROW_PROGRESS -> 1
            currentRows < 2 && p >= EXPAND_TO_TWO_ROWS_PROGRESS -> 2
            else -> currentRows.coerceIn(1, 2)
        }
    }

    private fun estimatedHeaderWidthDp(group: WindowAppGroup, showsCollapseButton: Boolean): Float {
        val countExtra = if (group.windows.size > 1) 26f else 0f
        val collapseExtra = if (showsCollapseButton) 52f else 0f
        val hasWideGlyph = group.appName.any { it.code >= 0x2E80 }
        val glyphAdvance = if (hasWideGlyph) 14.5f else 8.4f
        val textWidth = max(2, group.appName.length) * glyphAdvance
        return (30f + textWidth + countExtra + collapseExtra).coerceIn(76f, 260f)
    }

    fun plan(
        groups: List<WindowAppGroup>,
        targetRows: Int,
        stackThreshold: Int? = STACK_THRESHOLD,
        expandedGroupKeys: Set<String> = emptySet(),
        cardThumbHeightDp: Float = CARD_THUMB_HEIGHT_DP,
    ): PortraitWindowReflowPlan {
        val seenWindowIds = HashSet<UInt>()
        val entries = ArrayList<GroupEntry>(groups.size)

        for (group in groups) {
            val uniqueWindows = group.windows.filter { seenWindowIds.add(it.id) }
            if (uniqueWindows.isEmpty()) continue
            val dedupGroup = if (uniqueWindows.size == group.windows.size) group else group.copy(windows = uniqueWindows)
            val shouldStack = stackThreshold != null && stackThreshold >= 1 && uniqueWindows.size >= stackThreshold
            val isExpanded = group.key in expandedGroupKeys
            val slots: List<TileSlot>
            val isCollapsed: Boolean
            val canCollapse: Boolean
            if (shouldStack && !isExpanded) {
                slots = listOf(TileSlot(uniqueWindows.first(), uniqueWindows))
                isCollapsed = true
                canCollapse = false
            } else {
                slots = uniqueWindows.map { TileSlot(it, emptyList()) }
                isCollapsed = false
                canCollapse = shouldStack && isExpanded
            }
            entries.add(GroupEntry(dedupGroup, slots, isCollapsed, canCollapse))
        }

        val totalVisibleTiles = entries.sumOf { it.slots.size }
        val clampedTarget = max(1, targetRows)
        if (totalVisibleTiles == 0) {
            return PortraitWindowReflowPlan(clampedTarget, 0, 0f, 0f, emptyList())
        }

        val effectiveRows = min(clampedTarget, totalVisibleTiles)
        val tileCellH = cardThumbHeightDp + TITLE_BLOCK_HEIGHT_DP
        val chromeVert = GROUP_HEADER_HEIGHT_DP + HEADER_TO_TILES_SPACING_DP

        data class BuiltGroup(
            val tiles: List<PlacedPortraitTile>,
            val tilesWidthDp: Float,
            val tilesHeightDp: Float,
            val cardWidthDp: Float,
            val cardHeightDp: Float,
        )

        fun buildInternalTiles(entry: GroupEntry, internalRows: Int, firstGlobalRow: Int): BuiltGroup {
            val n = entry.slots.size
            val rows = internalRows.coerceIn(1, n)
            val colCount = (n + rows - 1) / rows
            val placedTiles = ArrayList<PlacedPortraitTile>(n)
            val rowCursors = FloatArray(rows)
            var maxRight = 0f

            for (col in 0 until colCount) {
                val startIdx = col * rows
                val endIdx = min(startIdx + rows, n)
                for (r in 0 until (endIdx - startIdx)) {
                    val slot = entry.slots[startIdx + r]
                    val w = tileWidthDp(slot.representative, cardThumbHeightDp)
                    val x = rowCursors[r]
                    val y = r * (tileCellH + INTERNAL_ROW_SPACING_DP)
                    placedTiles.add(
                        PlacedPortraitTile(
                            window = slot.representative,
                            overflowWindows = slot.overflow,
                            groupKey = entry.group.key,
                            localXDp = x,
                            localYDp = y,
                            widthDp = w,
                            cellHeightDp = tileCellH,
                            thumbHeightDp = cardThumbHeightDp,
                            globalRowIndex = firstGlobalRow + r,
                        ),
                    )
                    rowCursors[r] = x + w + INTRA_GROUP_CARD_SPACING_DP
                    maxRight = max(maxRight, x + w)
                }
            }
            val tilesHeight = rows * tileCellH + max(0, rows - 1) * INTERNAL_ROW_SPACING_DP
            val contentWidth = max(maxRight, estimatedHeaderWidthDp(entry.group, entry.canCollapseStack))
            return BuiltGroup(placedTiles, contentWidth, tilesHeight, contentWidth, chromeVert + tilesHeight)
        }

        val placedGroups = ArrayList<PlacedPortraitGroup>(entries.size)
        return if (entries.size >= effectiveRows) {
            val laneCount = effectiveRows
            val singleCardHeight = chromeVert + tileCellH
            val colCount = (entries.size + laneCount - 1) / laneCount
            val laneCursors = FloatArray(laneCount)
            var maxRightEdge = 0f

            for (col in 0 until colCount) {
                val startIdx = col * laneCount
                val endIdx = min(startIdx + laneCount, entries.size)
                for (lane in 0 until (endIdx - startIdx)) {
                    val entry = entries[startIdx + lane]
                    val built = buildInternalTiles(entry, internalRows = 1, firstGlobalRow = lane)
                    val x = laneCursors[lane]
                    val y = lane * (singleCardHeight + LANE_VERTICAL_SPACING_DP)
                    placedGroups.add(
                        PlacedPortraitGroup(
                            group = entry.group,
                            xDp = x,
                            yDp = y,
                            widthDp = built.cardWidthDp,
                            heightDp = built.cardHeightDp,
                            tilesCanvasWidthDp = built.tilesWidthDp,
                            tilesCanvasHeightDp = built.tilesHeightDp,
                            laneIndex = lane,
                            internalRows = 1,
                            tiles = built.tiles,
                            isStackCollapsed = entry.isStackCollapsed,
                            canCollapseStack = entry.canCollapseStack,
                        ),
                    )
                    laneCursors[lane] = x + built.cardWidthDp + INTER_GROUP_SPACING_DP
                    maxRightEdge = max(maxRightEdge, x + built.cardWidthDp)
                }
            }
            val totalHeight = laneCount * singleCardHeight + max(0, laneCount - 1) * LANE_VERTICAL_SPACING_DP
            PortraitWindowReflowPlan(clampedTarget, effectiveRows, maxRightEdge, totalHeight, placedGroups)
        } else {
            val laneCount = entries.size
            val internalRowsPerGroup = IntArray(laneCount) { 1 }
            var remaining = effectiveRows - laneCount
            while (remaining > 0) {
                var bestIdx = -1
                var bestSpare = 0
                for (i in 0 until laneCount) {
                    val spare = entries[i].slots.size - internalRowsPerGroup[i]
                    if (spare > bestSpare) {
                        bestSpare = spare
                        bestIdx = i
                    }
                }
                if (bestIdx < 0) break
                internalRowsPerGroup[bestIdx]++
                remaining--
            }
            var currentY = 0f
            var currentGlobalRow = 0
            var maxWidth = 0f
            for (i in 0 until laneCount) {
                val entry = entries[i]
                val rows = internalRowsPerGroup[i]
                val built = buildInternalTiles(entry, internalRows = rows, firstGlobalRow = currentGlobalRow)
                placedGroups.add(
                    PlacedPortraitGroup(
                        group = entry.group,
                        xDp = 0f,
                        yDp = currentY,
                        widthDp = built.cardWidthDp,
                        heightDp = built.cardHeightDp,
                        tilesCanvasWidthDp = built.tilesWidthDp,
                        tilesCanvasHeightDp = built.tilesHeightDp,
                        laneIndex = i,
                        internalRows = rows,
                        tiles = built.tiles,
                        isStackCollapsed = entry.isStackCollapsed,
                        canCollapseStack = entry.canCollapseStack,
                    ),
                )
                maxWidth = max(maxWidth, built.cardWidthDp)
                currentY += built.cardHeightDp + LANE_VERTICAL_SPACING_DP
                currentGlobalRow += rows
            }
            val totalHeight = max(0f, currentY - LANE_VERTICAL_SPACING_DP)
            PortraitWindowReflowPlan(clampedTarget, currentGlobalRow, maxWidth, totalHeight, placedGroups)
        }
    }
}

fun groupLauncherWindows(
    windows: List<LauncherWindow>,
    activeWindowId: UInt?,
    query: String,
): List<WindowAppGroup> {
    val q = query.trim().lowercase()
    val filtered = if (q.isEmpty()) {
        windows
    } else {
        windows.filter {
            it.title.lowercase().contains(q) || it.appName.lowercase().contains(q)
        }
    }
    val byApp = LinkedHashMap<String, MutableList<LauncherWindow>>()
    filtered.forEach { win ->
        val k = win.appPath?.lowercase()?.ifEmpty { null } ?: win.appName.lowercase()
        byApp.getOrPut(k) { ArrayList() }.add(win)
    }
    val activeKey = windows.firstOrNull { it.id == activeWindowId }?.let {
        it.appPath?.lowercase()?.ifEmpty { null } ?: it.appName.lowercase()
    }
    val orderIndex = HashMap<String, Int>()
    byApp.keys.forEachIndexed { idx, k -> orderIndex[k] = idx }

    return byApp.entries
        .map { (k, list) ->
            val first = list.first()
            WindowAppGroup(
                key = k,
                appName = first.appName,
                appPath = first.appPath,
                windows = list,
            )
        }
        .sortedWith(
            compareByDescending<WindowAppGroup> { it.windows.size > 1 }
                .thenByDescending { if (it.windows.size > 1) it.windows.size else 0 }
                .thenByDescending { it.key == activeKey }
                .thenBy { orderIndex[it.key] ?: Int.MAX_VALUE }
                .thenBy { it.key },
        )
}

fun filterDockApps(dock: List<DockApp>, query: String): List<DockApp> {
    val q = query.trim().lowercase()
    if (q.isEmpty()) return dock
    return dock.filter { it.name.lowercase().contains(q) || it.path.lowercase().contains(q) }
}

fun filterAllApps(apps: List<LauncherApp>, query: String): List<LauncherApp> {
    val q = query.trim().lowercase()
    if (q.isEmpty()) return apps
    return apps.filter {
        it.name.lowercase().contains(q) || it.fileName.lowercase().contains(q)
    }
}
