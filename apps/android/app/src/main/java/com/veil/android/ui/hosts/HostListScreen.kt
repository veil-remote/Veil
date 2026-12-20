package com.veil.android.ui.hosts

import android.graphics.Bitmap
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ViewList
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.discovery.DiscoveredHost
import com.veil.android.storage.TrustedHost
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.rememberCachedImageBitmap
import com.veil.android.ui.components.rememberVeilFlingBehavior
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.components.veilElasticOverscroll
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import kotlinx.coroutines.flow.StateFlow

private enum class HostStatusKind {
    CONNECTED,
    CONNECTING,
    ONLINE_LOCKED,
    ONLINE,
    OFFLINE,
    ERROR,
}

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun HostListScreen(
    hosts: List<TrustedHost>,
    discoveredHosts: List<DiscoveredHost>,
    reachableHostKeys: Set<String> = emptySet(),
    activeHostKey: String?,
    lastSessionHostKey: String? = null,
    liftedHostKey: String? = null,
    inSession: Boolean = false,
    isConnecting: Boolean,
    isStreaming: Boolean,
    lockedHostKey: String?,
    errorHostKey: String?,
    errorMessage: String?,
    hideBottomBar: Boolean,
    isGridView: Boolean = true,
    onToggleViewMode: () -> Unit = {},
    gridState: LazyGridState = rememberLazyGridState(),
    listState: LazyListState = rememberLazyListState(),
    assetVersionFlow: StateFlow<Long>? = null,
    previewForHost: (TrustedHost) -> Bitmap?,
    onConnectHost: (TrustedHost) -> Unit,
    onPairDiscovered: (DiscoveredHost) -> Unit,
    onEditHost: (TrustedHost) -> Unit,
    onTogglePin: (TrustedHost) -> Unit,
    onDeleteHost: (TrustedHost) -> Unit,
    onOpenAddHost: () -> Unit,
    onOpenSettings: () -> Unit,
    sharedTransitionScope: SharedTransitionScope? = null,
    animatedVisibilityScope: AnimatedVisibilityScope? = null,
    modifier: Modifier = Modifier,
) {
    val darkTheme = true
    val pageBg = VeilColors.pageBackground(darkTheme)
    val cardBg = VeilColors.cardBackground(darkTheme)
    val primaryText = VeilColors.primaryText(darkTheme)
    val secondaryText = VeilColors.secondaryText(darkTheme)
    val hairline = VeilColors.hairline(darkTheme)
    val accentBlue = VeilColors.systemBlue(darkTheme)

    var searchQuery by remember { mutableStateOf("") }

    val discoveredKeys = remember(discoveredHosts) {
        discoveredHosts.map { it.hostKey.trim().lowercase() }.filter { it.isNotEmpty() }.toSet()
    }
    val trustedKeys = remember(hosts) {
        hosts.map { it.hostKey.trim().lowercase() }.toSet()
    }
    val unpairedNearby = remember(discoveredHosts, trustedKeys) {
        discoveredHosts.filter { it.hostKey.isEmpty() || it.hostKey.lowercase() !in trustedKeys }
    }

    val sortedFilteredHosts = remember(hosts, discoveredKeys, reachableHostKeys, activeHostKey, isStreaming, searchQuery) {
        val q = searchQuery.trim().lowercase()
        hosts
            .filter { host ->
                q.isEmpty() ||
                    host.displayName.lowercase().contains(q) ||
                    host.name.lowercase().contains(q) ||
                    host.addresses.any { it.lowercase().contains(q) }
            }
            .sortedWith(
                compareByDescending<TrustedHost> { it.isPinned }
                    .thenByDescending {
                        val k = it.hostKey.lowercase()
                        k in discoveredKeys || k in reachableHostKeys || (k == activeHostKey && isStreaming)
                    }
                    .thenByDescending { it.lastConnectedAtMs },
            )
    }

    fun statusOf(host: TrustedHost): Pair<HostStatusKind, String> {
        val key = host.hostKey.lowercase()
        return when {
            key == errorHostKey && !errorMessage.isNullOrBlank() -> HostStatusKind.ERROR to errorMessage
            key == activeHostKey && isConnecting -> HostStatusKind.CONNECTING to "正在连接…"
            key == lockedHostKey -> HostStatusKind.ONLINE_LOCKED to "在线 · 已锁屏"
            key == activeHostKey && isStreaming -> HostStatusKind.CONNECTED to "已连接"
            key in discoveredKeys || key in reachableHostKeys -> HostStatusKind.ONLINE to "在线"
            else -> HostStatusKind.OFFLINE to "离线"
        }
    }

    LaunchedEffect(lastSessionHostKey, isGridView, sortedFilteredHosts) {
        val targetKey = lastSessionHostKey?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return@LaunchedEffect
        val idx = sortedFilteredHosts.indexOfFirst { it.hostKey.trim().lowercase() == targetKey }
        if (idx < 0) return@LaunchedEffect
        if (isGridView) {
            val isVisible = gridState.layoutInfo.visibleItemsInfo.any { it.index == idx }
            if (!isVisible) {
                gridState.scrollToItem(idx)
            }
        } else {
            val isVisible = listState.layoutInfo.visibleItemsInfo.any { it.index == idx }
            if (!isVisible) {
                listState.scrollToItem(idx)
            }
        }
    }

    val flingBehavior = rememberVeilFlingBehavior()

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .background(pageBg)
            .statusBarsPadding(),
    ) {
        val isCompactLandscape = maxWidth > maxHeight && maxHeight < 500.dp
        val containerMaxWidth = maxWidth

        Column(modifier = Modifier.fillMaxSize()) {
            // Header
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = if (isCompactLandscape) 8.dp else 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "Veil",
                    color = primaryText,
                    fontSize = if (isCompactLandscape) 22.sp else 32.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = (-0.5).sp,
                )
                Box(
                    modifier = Modifier
                        .size(36.dp)
                        .clip(CircleShape)
                        .background(cardBg)
                        .border(0.5.dp, hairline, CircleShape)
                        .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onOpenSettings),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Settings,
                        contentDescription = "设置",
                        tint = primaryText,
                        modifier = Modifier.size(19.dp),
                    )
                }
            }

            // Nearby LAN Discovery Banner
            AnimatedVisibility(
                visible = unpairedNearby.isNotEmpty(),
                enter = fadeIn(VeilMotion.interactiveSpring) + scaleIn(VeilMotion.interactiveSpring, 0.96f),
                exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.96f),
            ) {
                val first = unpairedNearby.firstOrNull() ?: return@AnimatedVisibility
                Column {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 4.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .background(cardBg)
                            .border(0.5.dp, hairline, RoundedCornerShape(16.dp))
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(32.dp)
                                .clip(CircleShape)
                                .background(accentBlue.copy(alpha = 0.14f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Wifi,
                                contentDescription = null,
                                tint = accentBlue,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = "附近发现 ${first.hostName ?: first.displayName}",
                                color = primaryText,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = if (unpairedNearby.size > 1) {
                                    "${first.address}:${first.port} · 共 ${unpairedNearby.size} 台"
                                } else {
                                    "${first.address}:${first.port}"
                                },
                                color = secondaryText,
                                fontSize = 12.sp,
                                maxLines = 1,
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Box(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(accentBlue)
                                .veilClickable(VeilPressStyle.CONTROL) { onPairDiscovered(first) }
                                .padding(horizontal = 14.dp, vertical = 7.dp),
                        ) {
                            Text(
                                text = "配对",
                                color = Color.White,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                    Spacer(Modifier.height(6.dp))
                }
            }

            // Host Grid / List / Empty State
            if (sortedFilteredHosts.isEmpty()) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .padding(bottom = 84.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.DesktopMac,
                            contentDescription = null,
                            tint = secondaryText.copy(alpha = 0.55f),
                            modifier = Modifier.size(48.dp),
                        )
                        Text(
                            text = if (searchQuery.isBlank()) "还没有已配对的 Mac" else "没有匹配的设备",
                            color = primaryText,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = if (searchQuery.isBlank()) {
                                "点击下方「+」扫描附近或输入 ip:port 配对"
                            } else {
                                "试试更换关键词"
                            },
                            color = secondaryText,
                            fontSize = 13.sp,
                        )
                        if (searchQuery.isBlank()) {
                            Spacer(Modifier.height(4.dp))
                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(accentBlue)
                                    .veilClickable(VeilPressStyle.CONTROL, onClick = onOpenAddHost)
                                    .padding(horizontal = 18.dp, vertical = 10.dp),
                            ) {
                                Text(
                                    text = "添加 Mac",
                                    color = Color.White,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.SemiBold,
                                )
                            }
                        }
                    }
                }
            } else {
                AnimatedContent(
                    targetState = isGridView,
                    transitionSpec = {
                        (fadeIn(VeilMotion.interactiveSpring) + scaleIn(VeilMotion.interactiveSpring, 0.97f)) togetherWith
                            (fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.97f))
                    },
                    modifier = Modifier.weight(1f),
                    label = "hostLayoutMode",
                ) { grid ->
                    if (grid) {
                        val cols = if (containerMaxWidth >= 700.dp) 3 else 2
                        LazyVerticalGrid(
                            state = gridState,
                            columns = GridCells.Fixed(cols),
                            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 96.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                            flingBehavior = flingBehavior,
                            modifier = Modifier
                                .fillMaxSize()
                                .veilElasticOverscroll(Orientation.Vertical),
                        ) {
                            items(
                                items = sortedFilteredHosts,
                                key = { it.hostKey },
                                contentType = { "host_grid_card" },
                            ) { host ->
                                val (kind, label) = statusOf(host)
                                val isLifted = liftedHostKey != null && liftedHostKey == host.hostKey.trim().lowercase()
                                HostGridCard(
                                    host = host,
                                    statusKind = kind,
                                    statusLabel = label,
                                    isLifted = isLifted,
                                    inSession = inSession,
                                    assetVersionFlow = assetVersionFlow,
                                    lookupPreview = { previewForHost(host) },
                                    darkTheme = darkTheme,
                                    sharedTransitionScope = sharedTransitionScope,
                                    onClick = { onConnectHost(host) },
                                    onEdit = { onEditHost(host) },
                                    onTogglePin = { onTogglePin(host) },
                                    onDelete = { onDeleteHost(host) },
                                )
                            }
                        }
                    } else {
                        LazyColumn(
                            state = listState,
                            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 96.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                            flingBehavior = flingBehavior,
                            modifier = Modifier
                                .fillMaxSize()
                                .veilElasticOverscroll(Orientation.Vertical),
                        ) {
                            items(
                                items = sortedFilteredHosts,
                                key = { it.hostKey },
                                contentType = { "host_list_row" },
                            ) { host ->
                                val (kind, label) = statusOf(host)
                                val isLifted = liftedHostKey != null && liftedHostKey == host.hostKey.trim().lowercase()
                                HostListRow(
                                    host = host,
                                    statusKind = kind,
                                    statusLabel = label,
                                    isLifted = isLifted,
                                    inSession = inSession,
                                    assetVersionFlow = assetVersionFlow,
                                    lookupPreview = { previewForHost(host) },
                                    darkTheme = darkTheme,
                                    sharedTransitionScope = sharedTransitionScope,
                                    onClick = { onConnectHost(host) },
                                    onEdit = { onEditHost(host) },
                                    onTogglePin = { onTogglePin(host) },
                                    onDelete = { onDeleteHost(host) },
                                )
                            }
                        }
                    }
                }
            }
        }

        // Bottom 3-Segment Floating Capsule (View Toggle / Search / +)
        AnimatedVisibility(
            visible = !hideBottomBar,
            enter = fadeIn(VeilMotion.interactiveSpring) + scaleIn(VeilMotion.interactiveSpring, 0.94f),
            exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.94f),
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .navigationBarsPadding()
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(50.dp)
                    .shadow(
                        elevation = 10.dp,
                        shape = CircleShape,
                        ambientColor = Color.Black.copy(alpha = if (darkTheme) 0.35f else 0.12f),
                        spotColor = Color.Black.copy(alpha = if (darkTheme) 0.35f else 0.12f),
                    )
                    .clip(CircleShape)
                    .background(cardBg)
                    .border(0.5.dp, hairline, CircleShape)
                    .padding(horizontal = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier
                        .size(38.dp)
                        .clip(CircleShape)
                        .background(VeilColors.subcardBackground(darkTheme))
                        .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onToggleViewMode),
                    contentAlignment = Alignment.Center,
                ) {
                    AnimatedContent(
                        targetState = isGridView,
                        transitionSpec = {
                            (fadeIn(VeilMotion.controlSpring) + scaleIn(VeilMotion.controlSpring, 0.72f)) togetherWith
                                (fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.72f))
                        },
                        label = "viewToggleIcon",
                    ) { grid ->
                        Icon(
                            imageVector = if (grid) Icons.AutoMirrored.Rounded.ViewList else Icons.Rounded.GridView,
                            contentDescription = "切换视图",
                            tint = primaryText,
                            modifier = Modifier.size(19.dp),
                        )
                    }
                }

                Spacer(Modifier.width(8.dp))

                Row(
                    modifier = Modifier
                        .weight(1f)
                        .height(36.dp)
                        .clip(CircleShape)
                        .background(VeilColors.subcardBackground(darkTheme))
                        .padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Search,
                        contentDescription = null,
                        tint = secondaryText,
                        modifier = Modifier.size(16.dp),
                    )
                    Spacer(Modifier.width(6.dp))
                    Box(modifier = Modifier.weight(1f)) {
                        if (searchQuery.isEmpty()) {
                            Text("搜索 Mac", color = secondaryText, fontSize = 14.sp)
                        }
                        BasicTextField(
                            value = searchQuery,
                            onValueChange = { searchQuery = it },
                            singleLine = true,
                            textStyle = TextStyle(color = primaryText, fontSize = 14.sp),
                            cursorBrush = SolidColor(accentBlue),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    AnimatedVisibility(
                        visible = searchQuery.isNotEmpty(),
                        enter = fadeIn(VeilMotion.pressSpring) + scaleIn(VeilMotion.pressSpring, 0.72f),
                        exit = fadeOut(VeilMotion.dismissSpring) + scaleOut(VeilMotion.dismissSpring, 0.72f),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(20.dp)
                                .clip(CircleShape)
                                .background(secondaryText.copy(alpha = 0.35f))
                                .veilClickable(VeilPressStyle.COMPACT_ICON) { searchQuery = "" },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Close,
                                contentDescription = "清除",
                                tint = cardBg,
                                modifier = Modifier.size(12.dp),
                            )
                        }
                    }
                }

                Spacer(Modifier.width(8.dp))

                Box(
                    modifier = Modifier
                        .size(38.dp)
                        .clip(CircleShape)
                        .background(accentBlue)
                        .veilClickable(VeilPressStyle.CONTROL, onClick = onOpenAddHost),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Add,
                        contentDescription = "添加设备",
                        tint = Color.White,
                        modifier = Modifier.size(21.dp),
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
private fun HostGridCard(
    host: TrustedHost,
    statusKind: HostStatusKind,
    statusLabel: String,
    isLifted: Boolean,
    inSession: Boolean,
    assetVersionFlow: StateFlow<Long>?,
    lookupPreview: () -> Bitmap?,
    darkTheme: Boolean,
    sharedTransitionScope: SharedTransitionScope?,
    onClick: () -> Unit,
    onEdit: () -> Unit,
    onTogglePin: () -> Unit,
    onDelete: () -> Unit,
) {
    val cardBg = VeilColors.cardBackground(darkTheme)
    val hairline = VeilColors.hairline(darkTheme)
    val primaryText = VeilColors.primaryText(darkTheme)
    val secondaryText = VeilColors.secondaryText(darkTheme)
    var menuExpanded by remember { mutableStateOf(false) }

    val cardCornerDp = 16.dp
    val normalizedHostKey = host.hostKey.trim().lowercase()
    val cardVisible = !inSession && !isLifted

    Box(modifier = Modifier.fillMaxWidth()) {
        // Recessed in-place slot preserves grid geometry and dims originating card while lifted.
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(cardCornerDp))
                .background(cardBg.copy(alpha = 0.26f))
                .border(0.5.dp, hairline.copy(alpha = 0.35f), RoundedCornerShape(cardCornerDp))
                .padding(8.5.dp),
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(16f / 10f)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.White.copy(alpha = 0.03f)),
            )
            Spacer(Modifier.height(8.dp))
            Box(
                modifier = Modifier
                    .fillMaxWidth(0.55f)
                    .height(14.dp)
                    .clip(RoundedCornerShape(4.dp))
                    .background(Color.White.copy(alpha = 0.04f)),
            )
            Spacer(Modifier.height(18.dp))
        }

        AnimatedVisibility(
            visible = cardVisible,
            enter = fadeIn(VeilMotion.interactiveSpring),
            exit = fadeOut(VeilMotion.dismissSpring),
            modifier = Modifier.fillMaxWidth(),
        ) {
            val sharedCardMod = if (sharedTransitionScope != null) {
                with(sharedTransitionScope) {
                    Modifier.sharedBounds(
                        sharedContentState = rememberSharedContentState("host-card-$normalizedHostKey"),
                        animatedVisibilityScope = this@AnimatedVisibility,
                        boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                        resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                            contentScale = ContentScale.Crop,
                            alignment = Alignment.Center,
                        ),
                        clipInOverlayDuringTransition = OverlayClip(RoundedCornerShape(cardCornerDp)),
                        zIndexInOverlay = 4f,
                    )
                }
            } else Modifier

            val sharedThumbMod = if (sharedTransitionScope != null) {
                with(sharedTransitionScope) {
                    Modifier.sharedElement(
                        state = rememberSharedContentState("host-thumb-$normalizedHostKey"),
                        animatedVisibilityScope = this@AnimatedVisibility,
                        boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                        zIndexInOverlay = 5f,
                    )
                }
            } else Modifier

            val sharedTitleMod = if (sharedTransitionScope != null) {
                with(sharedTransitionScope) {
                    Modifier.sharedBounds(
                        sharedContentState = rememberSharedContentState("host-title-$normalizedHostKey"),
                        animatedVisibilityScope = this@AnimatedVisibility,
                        boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                        zIndexInOverlay = 5f,
                    )
                }
            } else Modifier

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .then(sharedCardMod)
                    .clip(RoundedCornerShape(cardCornerDp))
                    .background(cardBg)
                    .border(0.5.dp, hairline, RoundedCornerShape(cardCornerDp))
                    .veilClickable(VeilPressStyle.CARD, onClick = onClick)
                    .padding(8.5.dp),
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .aspectRatio(16f / 10f)
                        .then(sharedThumbMod),
                ) {
                    HostPreviewThumbnail(
                        hostKey = host.hostKey,
                        hostName = host.displayName,
                        isPinned = host.isPinned,
                        assetVersionFlow = assetVersionFlow,
                        lookupPreview = lookupPreview,
                        darkTheme = darkTheme,
                        hairline = hairline,
                        secondaryText = secondaryText,
                        modifier = Modifier.fillMaxSize(),
                    )
                }

                Spacer(Modifier.height(8.dp))

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = host.displayName,
                            color = primaryText,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = sharedTitleMod,
                        )
                        Spacer(Modifier.height(2.dp))
                        HostStatusRow(statusKind, statusLabel, secondaryText)
                    }
                    Box {
                        Box(
                            modifier = Modifier
                                .size(28.dp)
                                .clip(CircleShape)
                                .veilClickable(VeilPressStyle.COMPACT_ICON) { menuExpanded = true },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.MoreHoriz,
                                contentDescription = "更多",
                                tint = secondaryText,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                        HostContextMenu(
                            expanded = menuExpanded,
                            isPinned = host.isPinned,
                            darkTheme = darkTheme,
                            onDismiss = { menuExpanded = false },
                            onEdit = onEdit,
                            onTogglePin = onTogglePin,
                            onDelete = onDelete,
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
private fun HostListRow(
    host: TrustedHost,
    statusKind: HostStatusKind,
    statusLabel: String,
    isLifted: Boolean,
    inSession: Boolean,
    assetVersionFlow: StateFlow<Long>?,
    lookupPreview: () -> Bitmap?,
    darkTheme: Boolean,
    sharedTransitionScope: SharedTransitionScope?,
    onClick: () -> Unit,
    onEdit: () -> Unit,
    onTogglePin: () -> Unit,
    onDelete: () -> Unit,
) {
    val cardBg = VeilColors.cardBackground(darkTheme)
    val hairline = VeilColors.hairline(darkTheme)
    val primaryText = VeilColors.primaryText(darkTheme)
    val secondaryText = VeilColors.secondaryText(darkTheme)
    var menuExpanded by remember { mutableStateOf(false) }

    val cardCornerDp = 18.dp
    val normalizedHostKey = host.hostKey.trim().lowercase()
    val cardVisible = !inSession && !isLifted

    Box(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(cardCornerDp))
                .background(cardBg.copy(alpha = 0.26f))
                .border(0.5.dp, hairline.copy(alpha = 0.35f), RoundedCornerShape(cardCornerDp))
                .padding(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier
                    .size(width = 112.dp, height = 65.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.White.copy(alpha = 0.03f)),
            )
            Spacer(Modifier.width(12.dp))
            Box(Modifier.weight(1f).height(40.dp))
        }

        AnimatedVisibility(
            visible = cardVisible,
            enter = fadeIn(VeilMotion.interactiveSpring),
            exit = fadeOut(VeilMotion.dismissSpring),
            modifier = Modifier.fillMaxWidth(),
        ) {
            val sharedCardMod = if (sharedTransitionScope != null) {
                with(sharedTransitionScope) {
                    Modifier.sharedBounds(
                        sharedContentState = rememberSharedContentState("host-card-$normalizedHostKey"),
                        animatedVisibilityScope = this@AnimatedVisibility,
                        boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                        resizeMode = SharedTransitionScope.ResizeMode.ScaleToBounds(
                            contentScale = ContentScale.Crop,
                            alignment = Alignment.Center,
                        ),
                        clipInOverlayDuringTransition = OverlayClip(RoundedCornerShape(cardCornerDp)),
                        zIndexInOverlay = 4f,
                    )
                }
            } else Modifier

            val sharedThumbMod = if (sharedTransitionScope != null) {
                with(sharedTransitionScope) {
                    Modifier.sharedElement(
                        state = rememberSharedContentState("host-thumb-$normalizedHostKey"),
                        animatedVisibilityScope = this@AnimatedVisibility,
                        boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                        zIndexInOverlay = 5f,
                    )
                }
            } else Modifier

            val sharedTitleMod = if (sharedTransitionScope != null) {
                with(sharedTransitionScope) {
                    Modifier.sharedBounds(
                        sharedContentState = rememberSharedContentState("host-title-$normalizedHostKey"),
                        animatedVisibilityScope = this@AnimatedVisibility,
                        boundsTransform = { _, _ -> VeilMotion.hostSessionSharedBoundsSpring },
                        zIndexInOverlay = 5f,
                    )
                }
            } else Modifier

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .then(sharedCardMod)
                    .clip(RoundedCornerShape(cardCornerDp))
                    .background(cardBg)
                    .border(0.5.dp, hairline, RoundedCornerShape(cardCornerDp))
                    .veilClickable(VeilPressStyle.CARD, onClick = onClick)
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier
                        .size(width = 112.dp, height = 65.dp)
                        .then(sharedThumbMod),
                ) {
                    HostPreviewThumbnail(
                        hostKey = host.hostKey,
                        hostName = host.displayName,
                        isPinned = false,
                        assetVersionFlow = assetVersionFlow,
                        lookupPreview = lookupPreview,
                        darkTheme = darkTheme,
                        hairline = hairline,
                        secondaryText = secondaryText,
                        modifier = Modifier.fillMaxSize(),
                    )
                }
                Spacer(Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            text = host.displayName,
                            color = primaryText,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = sharedTitleMod,
                        )
                        if (host.isPinned) {
                            Spacer(Modifier.width(5.dp))
                            Icon(
                                imageVector = Icons.Rounded.PushPin,
                                contentDescription = "已置顶",
                                tint = secondaryText,
                                modifier = Modifier.size(12.dp),
                            )
                        }
                    }
                    HostStatusRow(statusKind, statusLabel, secondaryText)
                    host.addresses.firstOrNull()?.let { addr ->
                        Text(
                            text = addr,
                            color = secondaryText.copy(alpha = 0.72f),
                            fontSize = 11.5.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                Box {
                    Box(
                        modifier = Modifier
                            .size(32.dp)
                            .clip(CircleShape)
                            .veilClickable(VeilPressStyle.COMPACT_ICON) { menuExpanded = true },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.MoreHoriz,
                            contentDescription = "更多",
                            tint = secondaryText,
                            modifier = Modifier.size(19.dp),
                        )
                    }
                    HostContextMenu(
                        expanded = menuExpanded,
                        isPinned = host.isPinned,
                        darkTheme = darkTheme,
                        onDismiss = { menuExpanded = false },
                        onEdit = onEdit,
                        onTogglePin = onTogglePin,
                        onDelete = onDelete,
                    )
                }
            }
        }
    }
}

@Composable
private fun HostPreviewThumbnail(
    hostKey: String,
    hostName: String,
    isPinned: Boolean,
    assetVersionFlow: StateFlow<Long>?,
    lookupPreview: () -> Bitmap?,
    darkTheme: Boolean,
    hairline: Color,
    secondaryText: Color,
    modifier: Modifier = Modifier,
) {
    val preview = rememberCachedImageBitmap(
        key = hostKey,
        assetVersionFlow = assetVersionFlow,
        keepObservingAfterHit = true,
        lookup = lookupPreview,
    )
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(10.dp))
            .background(if (darkTheme) VeilColors.WindowPlaceholderDark else VeilColors.WindowPlaceholderLight)
            .border(0.5.dp, hairline, RoundedCornerShape(10.dp)),
        contentAlignment = Alignment.Center,
    ) {
        if (preview != null) {
            Image(
                bitmap = preview,
                contentDescription = hostName,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Icon(
                imageVector = Icons.Rounded.DesktopMac,
                contentDescription = null,
                tint = secondaryText.copy(alpha = 0.45f),
                modifier = Modifier.size(28.dp),
            )
        }
        if (isPinned) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(6.dp)
                    .size(20.dp)
                    .clip(CircleShape)
                    .background(Color.Black.copy(alpha = 0.55f)),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Rounded.PushPin,
                    contentDescription = "已置顶",
                    tint = Color.White,
                    modifier = Modifier.size(11.dp),
                )
            }
        }
    }
}

@Composable
private fun HostStatusRow(
    kind: HostStatusKind,
    label: String,
    secondaryColor: Color,
) {
    val dotColor = when (kind) {
        HostStatusKind.CONNECTED,
        HostStatusKind.CONNECTING,
        HostStatusKind.ONLINE_LOCKED,
        HostStatusKind.ONLINE,
        -> VeilColors.OnlineGreenList
        HostStatusKind.ERROR -> VeilColors.ErrorRedList
        HostStatusKind.OFFLINE -> secondaryColor.copy(alpha = 0.5f)
    }
    val textColor = if (kind == HostStatusKind.ERROR) VeilColors.ErrorRedList else secondaryColor
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(
            modifier = Modifier
                .size(7.dp)
                .clip(CircleShape)
                .background(dotColor),
        )
        Spacer(Modifier.width(5.dp))
        Text(
            text = label,
            color = textColor,
            fontSize = 12.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun HostContextMenu(
    expanded: Boolean,
    isPinned: Boolean,
    darkTheme: Boolean,
    onDismiss: () -> Unit,
    onEdit: () -> Unit,
    onTogglePin: () -> Unit,
    onDelete: () -> Unit,
) {
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        modifier = Modifier.background(if (darkTheme) Color(0xFF22242A) else Color.White),
    ) {
        DropdownMenuItem(
            text = { Text("编辑设备", color = VeilColors.primaryText(darkTheme)) },
            onClick = { onDismiss(); onEdit() },
        )
        DropdownMenuItem(
            text = { Text(if (isPinned) "取消置顶" else "置顶", color = VeilColors.primaryText(darkTheme)) },
            onClick = { onDismiss(); onTogglePin() },
        )
        DropdownMenuItem(
            text = { Text("删除", color = VeilColors.ErrorRedList) },
            onClick = { onDismiss(); onDelete() },
        )
    }
}
