package com.veil.android

import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.TweenSpec
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import com.veil.android.ui.theme.VeilColors
import com.veil.android.ui.theme.VeilMotion
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.File

class VeilMotionTest {
    @Test
    fun `all spring tokens are low-stiffness iOS-calibrated springs with explicit thresholds`() {
        val interactive = VeilMotion.interactiveSpring
        val interactivePx = VeilMotion.interactivePixelSpring
        val shared = VeilMotion.sharedElementSpring
        val sharedScalar = VeilMotion.sharedElementScalarSpring
        val control = VeilMotion.controlSpring
        val controlPx = VeilMotion.controlPixelSpring
        val press = VeilMotion.pressSpring
        val rubber = VeilMotion.rubberReturnSpring
        val dismiss = VeilMotion.dismissSpring
        val dismissPx = VeilMotion.dismissPixelSpring

        val allSpecs: List<SpringSpec<*>> = listOf(
            interactive, interactivePx, shared, sharedScalar,
            control, controlPx, press, rubber, dismiss, dismissPx,
        )
        allSpecs.forEach { spec ->
            assertTrue(
                spec.dampingRatio in 0.75f..0.88f,
                "Expected dampingRatio in [0.75, 0.88], got ${spec.dampingRatio}",
            )
        }

        // Exact calibrated parameters
        assertEquals(0.82f, interactive.dampingRatio, 0.0001f)
        assertEquals(280f, interactive.stiffness, 0.1f)
        assertEquals(0.84f, shared.dampingRatio, 0.0001f)
        assertEquals(320f, shared.stiffness, 0.1f)
        assertEquals(0.82f, control.dampingRatio, 0.0001f)
        assertEquals(380f, control.stiffness, 0.1f)
        assertEquals(0.78f, press.dampingRatio, 0.0001f)
        assertEquals(520f, press.stiffness, 0.1f)
        assertEquals(0.78f, rubber.dampingRatio, 0.0001f)
        assertEquals(340f, rubber.stiffness, 0.1f)
        assertEquals(0.86f, dismiss.dampingRatio, 0.0001f)
        assertEquals(460f, dismiss.stiffness, 0.1f)

        // Explicit thresholds (never Compose's coarse 0.01f default)
        assertEquals(0.001f, interactive.visibilityThreshold)
        assertEquals(0.5f, interactivePx.visibilityThreshold)
        assertEquals(Rect(0.5f, 0.5f, 0.5f, 0.5f), shared.visibilityThreshold)
        assertEquals(0.001f, sharedScalar.visibilityThreshold)
        assertEquals(0.001f, control.visibilityThreshold)
        assertEquals(0.5f, controlPx.visibilityThreshold)
        assertEquals(0.001f, press.visibilityThreshold)
        assertEquals(0.5f, rubber.visibilityThreshold)
        assertEquals(0.001f, dismiss.visibilityThreshold)
        assertEquals(0.5f, dismissPx.visibilityThreshold)

        // Host-card <-> session shared-element transition springs
        val hostShared = VeilMotion.hostSessionSharedBoundsSpring
        val routeEnter = VeilMotion.sessionRouteEnterSpring
        val routeExit = VeilMotion.sessionRouteExitSpring
        assertEquals(0.88f, hostShared.dampingRatio, 0.0001f)
        assertEquals(240f, hostShared.stiffness, 0.1f)
        assertEquals(Rect(0.5f, 0.5f, 0.5f, 0.5f), hostShared.visibilityThreshold)
        assertEquals(0.88f, routeEnter.dampingRatio, 0.0001f)
        assertEquals(320f, routeEnter.stiffness, 0.1f)
        assertEquals(0.001f, routeEnter.visibilityThreshold)
        assertEquals(0.88f, routeExit.dampingRatio, 0.0001f)
        assertEquals(360f, routeExit.stiffness, 0.1f)
        assertEquals(0.001f, routeExit.visibilityThreshold)
    }

    @Test
    fun `VeilMotion exposes zero tween methods or TweenSpec return types`() {
        val methods = VeilMotion::class.java.declaredMethods
        methods.forEach { method ->
            assertFalse(
                method.name.contains("tween", ignoreCase = true),
                "VeilMotion must not expose tween helper: ${method.name}",
            )
            assertFalse(
                TweenSpec::class.java.isAssignableFrom(method.returnType),
                "VeilMotion must not return TweenSpec from: ${method.name}",
            )
        }
    }

    @Test
    fun `UI sources contain tween only inside infinite decorative shimmer or pulse loops`() {
        val uiDir = locateUiSourceDir()
        val offending = mutableListOf<String>()
        uiDir.walkTopDown()
            .filter { it.isFile && it.extension == "kt" }
            .forEach { file ->
                val text = file.readText()
                val lines = text.lines()
                lines.forEachIndexed { idx, line ->
                    if (line.contains("tween(") || line.contains("TweenSpec")) {
                        val windowStart = (idx - 3).coerceAtLeast(0)
                        val windowEnd = (idx + 2).coerceAtMost(lines.lastIndex)
                        val context = lines.subList(windowStart, windowEnd + 1).joinToString("\n")
                        if (!context.contains("infiniteRepeatable")) {
                            offending.add("${file.name}:${idx + 1}: ${line.trim()}")
                        }
                    }
                }
            }
        assertTrue(offending.isEmpty(), "Non-infinite tween usage found:\n${offending.joinToString("\n")}")
    }

    @Test
    fun `drawer velocity projection rubber band and dismiss thresholds stay accurate`() {
        val proj = VeilMotion.projectedOffset(current = 100f, velocityPxPerSec = 500f)
        assertEquals(100f + 0.5f * 0.996f / 0.004f, proj, 0.01f)

        val rb = VeilMotion.rubberBand(offset = -100f, dimension = 800f)
        assertTrue(rb < 0f && rb > -100f)
        assertEquals(0f, VeilMotion.rubberBand(0f, 800f))

        assertTrue(VeilMotion.shouldDismissDrawer(0.35f, 0f, 2400f, -1350f))
        assertTrue(VeilMotion.shouldDismissDrawer(0.10f, 2500f, 2400f, -1350f))
        assertFalse(VeilMotion.shouldDismissDrawer(0.25f, -1500f, 2400f, -1350f))
        assertFalse(VeilMotion.shouldDismissDrawer(0.15f, 100f, 2400f, -1350f))
    }

    @Test
    fun `dark theme palette constants match pure-black iOS appearance`() {
        assertEquals(Color(0xFF000000), VeilColors.PureBlack)
        assertEquals(Color(0xFF000000), VeilColors.pageBackground(darkTheme = true))
        assertEquals(Color(0xFF1C1C1E), VeilColors.bottomCardBackground(darkTheme = true))
        assertEquals(Color(0xFF2C2C2E), VeilColors.bottomCardPill(darkTheme = true))
        assertEquals(Color(0xFF0A84FF), VeilColors.systemBlue(darkTheme = true))
    }

    private fun locateUiSourceDir(): File {
        val candidates = listOf(
            File("src/main/java/com/veil/android/ui"),
            File("app/src/main/java/com/veil/android/ui"),
        )
        return candidates.firstOrNull { it.isDirectory }
            ?: error("Could not locate ui source dir from ${File(".").absolutePath}")
    }
}
