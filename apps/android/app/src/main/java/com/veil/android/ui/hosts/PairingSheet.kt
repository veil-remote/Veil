package com.veil.android.ui.hosts

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.veil.android.session.ConnectionState
import com.veil.android.ui.components.VeilBottomCardOverlay
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import com.veil.protocol.MacUser

/**
 * Non-swipe-dismissible pairing modal:
 * 1) 6-digit segmented monospace PIN boxes (`48×56.dp`, `13.dp` radius) auto-submitting at 6 digits
 * 2) Slides cleanly into Mac avatar + login password + biometric unlock consent toggle
 */
@Composable
fun PairingSheet(
    visible: Boolean = true,
    targetAddress: String,
    connectionState: ConnectionState,
    pairingError: String?,
    canUseBiometric: Boolean,
    savePasswordConsent: Boolean,
    onSavePasswordConsentChange: (Boolean) -> Unit,
    onSubmitCode: (String) -> Unit,
    onSubmitPassword: (String) -> Unit,
    onCancel: () -> Unit,
) {
    val darkTheme = true
    val subBg = VeilColors.subcardBackground(darkTheme)
    val primaryText = VeilColors.primaryText(darkTheme)
    val secondaryText = VeilColors.secondaryText(darkTheme)
    val accentBlue = VeilColors.systemBlue(darkTheme)
    val hairline = VeilColors.hairline(darkTheme)
    val haptic = LocalHapticFeedback.current

    var pin by remember { mutableStateOf("") }
    var lastSubmittedPin by remember { mutableStateOf<String?>(null) }
    var password by remember { mutableStateOf("") }
    val pinFocus = remember { FocusRequester() }
    val pwdFocus = remember { FocusRequester() }

    LaunchedEffect(connectionState) {
        when (connectionState) {
            ConnectionState.PairingCodeRequired -> {
                if (pairingError != null) {
                    pin = ""
                    lastSubmittedPin = null
                }
                runCatching { pinFocus.requestFocus() }
            }
            is ConnectionState.PasswordRequired -> {
                runCatching { pwdFocus.requestFocus() }
            }
            else -> Unit
        }
    }

    val isPasswordStep = connectionState is ConnectionState.PasswordRequired
    val stepKey = if (isPasswordStep) "password" else "pin"

    VeilBottomCardOverlay(
        visible = visible,
        onDismiss = {},
        dismissible = false,
        compactCard = true,
        showGrabber = false,
    ) { _, _ ->
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 20.dp, end = 20.dp, top = 6.dp, bottom = 22.dp),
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
                            .background(subBg)
                            .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onCancel),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "取消配对",
                            tint = primaryText,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    Text(
                        text = if (isPasswordStep) "授权登录" else "配对 Mac",
                        color = primaryText,
                        fontSize = 16.5.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Spacer(Modifier.size(34.dp))
                }

                Spacer(Modifier.height(18.dp))

                AnimatedContent(
                    targetState = stepKey,
                    transitionSpec = {
                        (slideInHorizontally(VeilMotion.interactiveOffsetSpring) { it / 4 } + fadeIn(VeilMotion.interactiveSpring)) togetherWith
                            (slideOutHorizontally(VeilMotion.dismissOffsetSpring) { -it / 4 } + fadeOut(VeilMotion.dismissSpring))
                    },
                    label = "pairingStep",
                ) { step ->
                    if (step == "pin") {
                        Column(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Text(
                                text = "输入 Mac 屏幕上显示的 6 位配对码",
                                color = primaryText,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.Medium,
                            )
                            Text(
                                text = targetAddress,
                                color = secondaryText,
                                fontSize = 12.5.sp,
                            )

                            // Hidden numeric text field driving 6 segmented boxes
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable(
                                        interactionSource = remember { MutableInteractionSource() },
                                        indication = null,
                                    ) { runCatching { pinFocus.requestFocus() } },
                                contentAlignment = Alignment.Center,
                            ) {
                                BasicTextField(
                                    value = pin,
                                    onValueChange = { raw ->
                                        val digits = raw.filter(Char::isDigit).take(6)
                                        pin = digits
                                        if (digits.length == 6 && digits != lastSubmittedPin &&
                                            connectionState == ConnectionState.PairingCodeRequired
                                        ) {
                                            lastSubmittedPin = digits
                                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                            onSubmitCode(digits)
                                        }
                                    },
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                                    modifier = Modifier
                                        .size(1.dp)
                                        .alpha(0f)
                                        .focusRequester(pinFocus),
                                )

                                Row(
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    for (idx in 0 until 6) {
                                        val char = pin.getOrNull(idx)
                                        val isCurrent = idx == pin.length && pin.length < 6
                                        val popScaleState = animateFloatAsState(
                                            targetValue = if (char != null) 1f else 0.94f,
                                            animationSpec = VeilMotion.pressSpring,
                                            label = "pinPop$idx",
                                        )
                                        Box(
                                            modifier = Modifier
                                                .size(width = 44.dp, height = 56.dp)
                                                .graphicsLayer {
                                                    val s = popScaleState.value
                                                    scaleX = s
                                                    scaleY = s
                                                }
                                                .clip(RoundedCornerShape(13.dp))
                                                .background(subBg)
                                                .border(
                                                    width = if (isCurrent) 1.5.dp else 0.5.dp,
                                                    color = if (isCurrent) accentBlue else hairline,
                                                    shape = RoundedCornerShape(13.dp),
                                                ),
                                            contentAlignment = Alignment.Center,
                                        ) {
                                            Text(
                                                text = char?.toString() ?: "",
                                                color = primaryText,
                                                fontSize = 24.sp,
                                                fontWeight = FontWeight.Bold,
                                                fontFamily = FontFamily.Monospace,
                                            )
                                        }
                                    }
                                }
                            }

                            if (connectionState == ConnectionState.Connecting ||
                                connectionState == ConnectionState.PairingVerifying
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(16.dp),
                                        strokeWidth = 2.dp,
                                        color = accentBlue,
                                    )
                                    Text(
                                        text = if (connectionState == ConnectionState.Connecting) "正在连接主机…" else "正在校验配对码…",
                                        color = secondaryText,
                                        fontSize = 13.sp,
                                    )
                                }
                            }

                            if (!pairingError.isNullOrBlank()) {
                                Text(
                                    text = pairingError,
                                    color = VeilColors.ErrorRedList,
                                    fontSize = 13.sp,
                                )
                            } else if (connectionState is ConnectionState.Failed) {
                                Text(
                                    text = connectionState.message,
                                    color = VeilColors.ErrorRedList,
                                    fontSize = 13.sp,
                                )
                            }
                        }
                    } else {
                        val user: MacUser? = (connectionState as? ConnectionState.PasswordRequired)?.user
                        Column(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(64.dp)
                                    .clip(CircleShape)
                                    .background(subBg)
                                    .border(1.dp, hairline, CircleShape),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Person,
                                    contentDescription = null,
                                    tint = primaryText,
                                    modifier = Modifier.size(34.dp),
                                )
                            }
                            Text(
                                text = user?.name?.ifBlank { user.computerName } ?: "Mac 用户",
                                color = primaryText,
                                fontSize = 16.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(14.dp))
                                    .background(subBg)
                                    .padding(horizontal = 14.dp, vertical = 13.dp),
                            ) {
                                if (password.isEmpty()) {
                                    Text("输入 Mac 登录密码", color = secondaryText, fontSize = 14.5.sp)
                                }
                                BasicTextField(
                                    value = password,
                                    onValueChange = { password = it },
                                    singleLine = true,
                                    visualTransformation = PasswordVisualTransformation(),
                                    textStyle = TextStyle(color = primaryText, fontSize = 14.5.sp),
                                    cursorBrush = SolidColor(accentBlue),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .focusRequester(pwdFocus),
                                )
                            }

                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Text(
                                    text = if (canUseBiometric) "允许使用生物识别解锁" else "保存密码以便自动解锁",
                                    color = primaryText,
                                    fontSize = 13.5.sp,
                                )
                                Switch(
                                    checked = savePasswordConsent,
                                    onCheckedChange = onSavePasswordConsentChange,
                                    colors = SwitchDefaults.colors(
                                        checkedThumbColor = Color.White,
                                        checkedTrackColor = VeilColors.OnlineGreenList,
                                    ),
                                )
                            }

                            if (!pairingError.isNullOrBlank()) {
                                Text(
                                    text = pairingError,
                                    color = VeilColors.ErrorRedList,
                                    fontSize = 13.sp,
                                )
                            }

                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(46.dp)
                                    .clip(RoundedCornerShape(14.dp))
                                    .background(if (password.isNotEmpty()) accentBlue else accentBlue.copy(alpha = 0.4f))
                                    .veilClickable(VeilPressStyle.CONTROL, enabled = password.isNotEmpty()) {
                                        onSubmitPassword(password)
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text("验证并连接", color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                }
            }
        }
    }
