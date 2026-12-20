package com.veil.android.ui.hosts

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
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
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.discovery.DiscoveredHost
import com.veil.android.ui.components.VeilBottomCardOverlay
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.components.veilElasticOverscroll
import com.veil.android.ui.theme.VeilColors
import com.veil.protocol.Relay
import kotlinx.coroutines.launch

@Composable
fun AddHostSheet(
    visible: Boolean = true,
    discoveredHosts: List<DiscoveredHost>,
    isScanning: Boolean,
    onProbeHost: suspend (host: String, port: Int) -> Boolean,
    onPairAddress: (host: String, port: Int) -> Unit,
    onPairDiscovered: (DiscoveredHost) -> Unit,
    onDismiss: () -> Unit,
) {
    val darkTheme = true
    val groupBg = VeilColors.subcardBackground(darkTheme)
    val primaryText = VeilColors.primaryText(darkTheme)
    val secondaryText = VeilColors.secondaryText(darkTheme)
    val accentBlue = VeilColors.systemBlue(darkTheme)

    var hostInput by remember { mutableStateOf("") }
    var portInput by remember { mutableStateOf(Relay.DEFAULT_PORT.toString()) }
    var probing by remember { mutableStateOf(false) }
    var probeResult by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    val scope = rememberCoroutineScope()

    val pulseTransition = rememberInfiniteTransition(label = "lanPulse")
    val pulseAlphaState = pulseTransition.animateFloat(
        initialValue = 0.45f,
        targetValue = 1.0f,
        animationSpec = infiniteRepeatable(tween(900, easing = LinearEasing), RepeatMode.Reverse),
        label = "lanPulseAlpha",
    )

    fun parseInput(): Pair<String, Int> {
        val raw = hostInput.trim()
        val lastColon = raw.lastIndexOf(':')
        if (lastColon > 0 && raw.indexOf(']') < lastColon) {
            val h = raw.substring(0, lastColon).trim('[', ']')
            val p = raw.substring(lastColon + 1).toIntOrNull()
            if (p != null && p in 1..65535) return h to p
        }
        val port = portInput.trim().toIntOrNull()?.takeIf { it in 1..65535 } ?: Relay.DEFAULT_PORT
        return raw.trim('[', ']') to port
    }

    VeilBottomCardOverlay(
        visible = visible,
        onDismiss = onDismiss,
        dismissible = true,
        compactCard = false,
    ) { _, _ ->
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 18.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Box(
                    modifier = Modifier
                        .size(34.dp)
                        .clip(CircleShape)
                        .background(groupBg)
                        .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onDismiss),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = "关闭",
                        tint = primaryText,
                        modifier = Modifier.size(18.dp),
                    )
                }
                Text(
                    text = "添加 Mac",
                    color = primaryText,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.size(34.dp))
            }

            Spacer(Modifier.height(14.dp))

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .veilElasticOverscroll(Orientation.Vertical)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                    // Pulsing LAN scan status
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(groupBg)
                            .padding(horizontal = 14.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Wifi,
                            contentDescription = null,
                            tint = accentBlue,
                            modifier = Modifier
                                .size(18.dp)
                                .graphicsLayer { alpha = if (isScanning) pulseAlphaState.value else 0.7f },
                        )
                        Spacer(Modifier.width(10.dp))
                        Text(
                            text = if (isScanning) "正在扫描局域网中的 Mac…" else "局域网扫描已就绪",
                            color = primaryText,
                            fontSize = 13.5.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    }

                    if (discoveredHosts.isNotEmpty()) {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text("附近发现", color = secondaryText, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                            discoveredHosts.forEach { host ->
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(14.dp))
                                        .background(groupBg)
                                        .veilClickable(VeilPressStyle.ROW) { onPairDiscovered(host) }
                                        .padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Icon(
                                        imageVector = Icons.Rounded.DesktopMac,
                                        contentDescription = null,
                                        tint = accentBlue,
                                        modifier = Modifier.size(22.dp),
                                    )
                                    Spacer(Modifier.width(10.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = host.hostName ?: host.displayName,
                                            color = primaryText,
                                            fontSize = 14.5.sp,
                                            fontWeight = FontWeight.SemiBold,
                                        )
                                        Text(
                                            text = "${host.address}:${host.port}",
                                            color = secondaryText,
                                            fontSize = 12.sp,
                                        )
                                    }
                                    Box(
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .background(accentBlue)
                                            .padding(horizontal = 12.dp, vertical = 5.dp),
                                    ) {
                                        Text("配对", color = Color.White, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                                    }
                                }
                            }
                        }
                    }

                    // Manual IP:Port Form
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("手动输入地址", color = secondaryText, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(groupBg)
                                    .padding(horizontal = 12.dp, vertical = 12.dp),
                            ) {
                                if (hostInput.isEmpty()) {
                                    Text("例如 10.0.2.2:5988", color = secondaryText.copy(alpha = 0.7f), fontSize = 14.sp)
                                }
                                BasicTextField(
                                    value = hostInput,
                                    onValueChange = { incoming ->
                                        probeResult = null
                                        // Only auto-split host:port on multi-character paste so typing
                                        // `10.0.2.2:5988` character-by-character never scrambles focus/digits.
                                        if (incoming.length - hostInput.length > 1) {
                                            val trimmed = incoming.trim()
                                            val colon = trimmed.lastIndexOf(':')
                                            if (colon > 0 && trimmed.indexOf(']') < colon) {
                                                val maybePort = trimmed.substring(colon + 1)
                                                if (maybePort.isNotEmpty() && maybePort.all(Char::isDigit)) {
                                                    hostInput = trimmed.substring(0, colon)
                                                    portInput = maybePort.take(5)
                                                    return@BasicTextField
                                                }
                                            }
                                        }
                                        hostInput = incoming
                                    },
                                    singleLine = true,
                                    textStyle = TextStyle(color = primaryText, fontSize = 14.5.sp),
                                    cursorBrush = SolidColor(accentBlue),
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                            Box(
                                modifier = Modifier
                                    .width(82.dp)
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(groupBg)
                                    .padding(horizontal = 10.dp, vertical = 12.dp),
                            ) {
                                BasicTextField(
                                    value = portInput,
                                    onValueChange = { portInput = it.filter(Char::isDigit).take(5) },
                                    singleLine = true,
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                                    textStyle = TextStyle(color = primaryText, fontSize = 14.5.sp),
                                    cursorBrush = SolidColor(accentBlue),
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                        }

                        probeResult?.let { (ok, msg) ->
                            Text(
                                text = msg,
                                color = if (ok) VeilColors.OnlineGreenList else VeilColors.ErrorRedList,
                                fontSize = 12.5.sp,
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
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(groupBg)
                                    .veilClickable(VeilPressStyle.CONTROL, enabled = !probing && hostInput.isNotBlank()) {
                                        val (h, p) = parseInput()
                                        if (h.isBlank()) return@veilClickable
                                        probing = true
                                        probeResult = null
                                        scope.launch {
                                            val ok = onProbeHost(h, p)
                                            probing = false
                                            probeResult = ok to if (ok) "连接正常：$h:$p" else "无法连接：$h:$p"
                                        }
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                if (probing) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(16.dp),
                                        strokeWidth = 2.dp,
                                        color = accentBlue,
                                    )
                                } else {
                                    Text("测试连接", color = primaryText, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                }
                            }
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .height(44.dp)
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(if (hostInput.isNotBlank()) accentBlue else accentBlue.copy(alpha = 0.4f))
                                    .veilClickable(VeilPressStyle.CONTROL, enabled = hostInput.isNotBlank()) {
                                        val (h, p) = parseInput()
                                        if (h.isNotBlank()) onPairAddress(h, p)
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text("开始配对", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                }
            }
        }
    }
