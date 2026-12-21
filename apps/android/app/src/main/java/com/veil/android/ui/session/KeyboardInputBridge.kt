package com.veil.android.ui.session

import android.content.Context
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.KeyboardHide
import androidx.compose.material3.Icon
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
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import kotlinx.coroutines.delay
import com.veil.android.ui.components.KeycapGlyphText
import com.veil.android.ui.components.VeilGlassSurface
import com.veil.android.ui.components.VeilGlassVariant
import com.veil.android.ui.components.VeilPressStyle
import com.veil.android.ui.components.veilClickable
import com.veil.android.ui.theme.VeilColors
import com.veil.protocol.InputEvent
import com.veil.protocol.TextInputState
import com.veil.protocol.X11Keysyms
import dev.chrisbanes.haze.HazeState

/**
 * Computes vertical offset needed to keep focused text input visible above the IME
 * using 3-tier priority (blueprint §2.2): `caret -> frame -> recentTap` (5s expiry).
 */
fun computeKeyboardAvoidanceOffsetPx(
    keyboardHeightPx: Float,
    viewportHeightPx: Float,
    breathingGapPx: Float,
    textInputState: TextInputState?,
    recentTapNormalizedY: Float?,
    recentTapAgeMs: Long,
    videoTopPx: Float,
    videoHeightPx: Float,
): Float {
    if (keyboardHeightPx <= 0f || videoHeightPx <= 0f) return 0f
    val visibleBottomPx = viewportHeightPx - keyboardHeightPx - breathingGapPx
    val focusNormY = when {
        textInputState?.caret != null -> ((textInputState.caret!!.y + textInputState.caret!!.height)).toFloat()
        textInputState?.frame != null -> ((textInputState.frame!!.y + textInputState.frame!!.height)).toFloat()
        recentTapNormalizedY != null && recentTapAgeMs <= 5_000L -> recentTapNormalizedY
        else -> return 0f
    }.coerceIn(0f, 1f)
    val focusScreenY = videoTopPx + focusNormY * videoHeightPx
    return if (focusScreenY > visibleBottomPx) visibleBottomPx - focusScreenY else 0f
}

/**
 * Invisible IME bridge accepting CJK/Latin `commitText` via sentinel space trick so Backspace
 * works even when the buffer is empty.
 */
@Composable
fun HiddenKeyboardBridge(
    active: Boolean,
    onCommitText: (String) -> Unit,
    onSendKey: (UInt) -> Unit,
    modifier: Modifier = Modifier,
) {
    val focusRequester = remember { FocusRequester() }
    val keyboardController = LocalSoftwareKeyboardController.current
    val focusManager = LocalFocusManager.current
    val view = LocalView.current
    var value by remember { mutableStateOf(TextFieldValue(" ", selection = TextRange(1))) }
    var hasFocus by remember { mutableStateOf(false) }

    LaunchedEffect(active) {
        val imm = view.context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        if (active) {
            value = TextFieldValue(" ", selection = TextRange(1))
            runCatching { focusRequester.requestFocus() }
            keyboardController?.show()
            // Retry once if the IME window hasn't attached/shown after focus request (e.g. cold focus transition).
            delay(120L)
            val imeOpen = ViewCompat.getRootWindowInsets(view)
                ?.isVisible(WindowInsetsCompat.Type.ime()) == true
            if (!imeOpen) {
                runCatching { focusRequester.requestFocus() }
                keyboardController?.show()
                imm?.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)
            }
        } else {
            hasFocus = false
            keyboardController?.hide()
            imm?.hideSoftInputFromWindow(view.windowToken, 0)
            runCatching { focusManager.clearFocus(force = true) }
        }
    }

    if (active) {
        BasicTextField(
            value = value,
            onValueChange = { next ->
                val text = next.text
                if (text.isEmpty()) {
                    onSendKey(X11Keysyms.BACK_SPACE)
                } else if (text.length > 1) {
                    val committed = text.removePrefix(" ")
                    if (committed.contains('\n')) {
                        val parts = committed.split('\n')
                        parts.forEachIndexed { idx, part ->
                            if (part.isNotEmpty()) onCommitText(part)
                            if (idx < parts.lastIndex) onSendKey(X11Keysyms.RETURN)
                        }
                    } else if (committed.isNotEmpty()) {
                        onCommitText(committed)
                    }
                }
                value = TextFieldValue(" ", selection = TextRange(1))
            },
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
            keyboardActions = KeyboardActions(onSend = { onSendKey(X11Keysyms.RETURN) }),
            modifier = modifier
                .size(1.dp)
                .alpha(0f)
                .focusRequester(focusRequester)
                .onFocusChanged { state ->
                    hasFocus = state.isFocused
                    if (state.isFocused) {
                        keyboardController?.show()
                    }
                },
        )
    }
}

/**
 * Dual glass-cluster keyboard accessory bar (blueprint §2.2):
 * `46.dp` total height, `36.dp` glass pill height, `18.dp` corner radius, `8.dp` gap, `10.dp` margin.
 * Left scrollable chips: `Esc`, `Tab`, latchable `⌃ ⌥ ⌘ ⇧`, `⌘C`, `⌘V`, `粘贴`, `← ↓ ↑ →`.
 * Right fixed `36×36.dp` dismiss circle.
 */
@Composable
fun KeyboardAccessoryBar(
    hazeState: HazeState?,
    blurEnabled: Boolean,
    latchedModifiers: Set<UInt>,
    onToggleModifier: (UInt) -> Unit,
    onSendKey: (UInt) -> Unit,
    onSendCombo: (List<UInt>, UInt) -> Unit,
    onPasteLocalClipboard: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .height(46.dp)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        VeilGlassSurface(
            hazeState = hazeState,
            shape = RoundedCornerShape(18.dp),
            variant = VeilGlassVariant.KEYBOARD_BAR,
            blurEnabled = blurEnabled,
            modifier = Modifier
                .weight(1f)
                .height(36.dp),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxHeight()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                AccessoryChip("Esc", active = false) { onSendKey(X11Keysyms.ESCAPE) }
                AccessoryChip("Tab", active = false) { onSendKey(X11Keysyms.TAB) }
                AccessoryChip("⌃", active = X11Keysyms.CONTROL_LEFT in latchedModifiers) {
                    onToggleModifier(X11Keysyms.CONTROL_LEFT)
                }
                AccessoryChip("⌥", active = X11Keysyms.OPTION_LEFT in latchedModifiers) {
                    onToggleModifier(X11Keysyms.OPTION_LEFT)
                }
                AccessoryChip("⌘", active = X11Keysyms.COMMAND_LEFT in latchedModifiers) {
                    onToggleModifier(X11Keysyms.COMMAND_LEFT)
                }
                AccessoryChip("⇧", active = X11Keysyms.SHIFT_LEFT in latchedModifiers) {
                    onToggleModifier(X11Keysyms.SHIFT_LEFT)
                }
                AccessoryChip("⌘C", active = false) {
                    onSendCombo(listOf(X11Keysyms.COMMAND_LEFT), X11Keysyms.c)
                }
                AccessoryChip("⌘V", active = false) {
                    onSendCombo(listOf(X11Keysyms.COMMAND_LEFT), X11Keysyms.v)
                }
                AccessoryChip("粘贴", active = false, onClick = onPasteLocalClipboard)
                AccessoryChip("←", active = false) { onSendKey(X11Keysyms.LEFT) }
                AccessoryChip("↓", active = false) { onSendKey(X11Keysyms.DOWN) }
                AccessoryChip("↑", active = false) { onSendKey(X11Keysyms.UP) }
                AccessoryChip("→", active = false) { onSendKey(X11Keysyms.RIGHT) }
            }
        }

        Spacer(Modifier.width(8.dp))

        VeilGlassSurface(
            hazeState = hazeState,
            shape = CircleShape,
            variant = VeilGlassVariant.KEYBOARD_BAR,
            blurEnabled = blurEnabled,
            modifier = Modifier
                .size(36.dp)
                .veilClickable(VeilPressStyle.COMPACT_ICON, onClick = onDismiss),
        ) {
            Box(Modifier.fillMaxWidth().fillMaxHeight(), contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = Icons.Rounded.KeyboardHide,
                    contentDescription = "收起键盘",
                    tint = VeilColors.PrimaryTitle,
                    modifier = Modifier.size(18.dp),
                )
            }
        }
    }
}

@Composable
private fun AccessoryChip(
    label: String,
    active: Boolean,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .height(28.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(if (active) VeilColors.KeyboardModifierLatched else Color.Transparent)
            .veilClickable(VeilPressStyle.CONTROL, onClick = onClick)
            .padding(horizontal = 9.dp),
        contentAlignment = Alignment.Center,
    ) {
        KeycapGlyphText(
            text = label,
            color = if (active) Color.White else VeilColors.PrimaryTitle,
            fontSize = 12.5.sp,
        )
    }
}

/**
 * Pure policy keeping Android's portrait bottom drawer bar & software keyboard visibility synchronized
 * across Terminal -> Browser transitions, App Library open/close, and IME show failures.
 */
object SessionDockKeyboardPolicy {
    const val IME_ATTACH_RECOVERY_TIMEOUT_MS: Long = 750L

    fun shouldShowPortraitBottomBar(
        drawerOpen: Boolean,
        portraitGrabberDragging: Boolean,
        keyboardVisible: Boolean,
    ): Boolean = (!drawerOpen || portraitGrabberDragging) && !keyboardVisible

    fun shouldDismissKeyboardForOverlay(
        isActiveSession: Boolean,
        drawerOpen: Boolean,
        portraitGrabberDragging: Boolean,
        showReconnectingCard: Boolean,
        editingShortcutSlot: Boolean,
    ): Boolean = !isActiveSession || drawerOpen || portraitGrabberDragging || showReconnectingCard || editingShortcutSlot

    fun shouldAwaitImeAttachment(
        keyboardVisible: Boolean,
        imeBottomPx: Int,
        hardwareKeyboardAttached: Boolean,
        editingShortcutSlot: Boolean,
    ): Boolean = keyboardVisible && imeBottomPx <= 0 && !hardwareKeyboardAttached && !editingShortcutSlot
}
