package com.veil.android

import com.veil.android.audio.AudioTelemetry
import com.veil.android.discovery.DiscoveredHost
import com.veil.android.session.ConnectionState
import com.veil.android.session.SessionUiState
import com.veil.android.storage.AppSettings
import com.veil.android.storage.CustomMacShortcut
import com.veil.android.storage.HostShortcutConfig
import com.veil.android.storage.ShortcutAction
import com.veil.android.storage.ShortcutModifiers
import com.veil.android.storage.TrustedHost
import com.veil.android.ui.library.PortraitDrawerDetent
import com.veil.android.ui.library.WindowAppGroup
import com.veil.android.ui.session.UsableViewport
import com.veil.android.ui.session.VideoRectPx
import com.veil.android.ui.shortcuts.CutoutRectDp
import com.veil.android.ui.shortcuts.SideShortcutGeometry
import com.veil.android.ui.theme.VeilSpringPhysics
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.math.abs

class VeilSpringPhysicsTest {
    @Test
    fun `rubberBand is zero at origin, odd, strictly monotonic, resistive, and bounded`() {
        val dim = 600f
        assertEquals(0f, VeilSpringPhysics.rubberBand(0f, dim))
        assertEquals(0f, VeilSpringPhysics.rubberBand(Float.NaN, dim))
        assertEquals(0f, VeilSpringPhysics.rubberBand(Float.POSITIVE_INFINITY, dim))

        // Odd symmetry & resistance
        listOf(10f, 80f, 250f, 1200f).forEach { x ->
            val pos = VeilSpringPhysics.rubberBand(x, dim)
            val neg = VeilSpringPhysics.rubberBand(-x, dim)
            assertEquals(-pos, neg, 0.001f)
            assertTrue(pos > 0f && pos < x, "Expected 0 < rubberBand($x) < $x, got $pos")
            assertTrue(pos < dim, "Expected rubberBand($x) < $dim, got $pos")
        }

        // Strict monotonicity across [-2000, 2000]
        var prev = VeilSpringPhysics.rubberBand(-2000f, dim)
        for (x in -1950..2000 step 50) {
            val cur = VeilSpringPhysics.rubberBand(x.toFloat(), dim)
            assertTrue(cur > prev, "rubberBand must strictly increase at x=$x: $prev -> $cur")
            prev = cur
        }

        // Asymptotically bounded even for extreme overshoot
        val extreme = VeilSpringPhysics.rubberBand(1_000_000f, dim)
        assertTrue(extreme < dim && extreme > dim * 0.99f, "Expected bounded extreme near $dim, got $extreme")
        assertTrue(abs(VeilSpringPhysics.rubberBand(-1_000_000f, dim)) < dim)
    }

    @Test
    fun `project follows deceleration formula and handles non-finite input safely`() {
        assertEquals(200f, VeilSpringPhysics.project(200f, 0f), 0.001f)
        assertEquals(0f, VeilSpringPhysics.project(Float.NaN, 100f))
        assertEquals(200f, VeilSpringPhysics.project(200f, Float.POSITIVE_INFINITY), 0.001f)

        val expected = 100f + (1000f / 1000f) * 0.996f / (1f - 0.996f)
        assertEquals(expected, VeilSpringPhysics.project(100f, 1000f), 0.01f)
        assertTrue(VeilSpringPhysics.project(100f, 500f) > 100f)
        assertTrue(VeilSpringPhysics.project(100f, -500f) < 100f)
    }

    @Test
    fun `settlePortraitDrawerDetent resolves CLOSED, PEEK, and LARGE accurately`() {
        val peek = 1100f
        val closed = 2000f
        val dismissVel = 2400f
        val rejectVel = -1350f

        // Drag far below peek -> CLOSED
        assertEquals(
            PortraitDrawerDetent.CLOSED,
            VeilSpringPhysics.settlePortraitDrawerDetent(1500f, 0f, peek, closed, dismissVel, rejectVel),
        )
        // Fast downward flick from peek -> CLOSED
        assertEquals(
            PortraitDrawerDetent.CLOSED,
            VeilSpringPhysics.settlePortraitDrawerDetent(1150f, 2600f, peek, closed, dismissVel, rejectVel),
        )
        // Reverse velocity rejects dismiss and settles to PEEK when projection stays >= 0.55 * peek
        assertEquals(
            PortraitDrawerDetent.PEEK,
            VeilSpringPhysics.settlePortraitDrawerDetent(1200f, -2000f, peek, closed, dismissVel, rejectVel),
        )
        // Strong upward flick projects past 0.55 * peek -> LARGE
        assertEquals(
            PortraitDrawerDetent.LARGE,
            VeilSpringPhysics.settlePortraitDrawerDetent(1200f, -2800f, peek, closed, dismissVel, rejectVel),
        )
        // Near peek with gentle velocity -> PEEK
        assertEquals(
            PortraitDrawerDetent.PEEK,
            VeilSpringPhysics.settlePortraitDrawerDetent(1080f, 0f, peek, closed, dismissVel, rejectVel),
        )
    }

    @Test
    fun `settleLandscapeDrawerOpen and shouldDismissFloatingPanel obey fraction, velocity, and overshoot rules`() {
        val width = 800f
        val dismissVel = 2400f
        val rejectVel = -1350f

        assertTrue(VeilSpringPhysics.settleLandscapeDrawerOpen(-60f, 0f, width, dismissVel, rejectVel))
        assertTrue(VeilSpringPhysics.settleLandscapeDrawerOpen(120f, 0f, width, dismissVel, rejectVel))
        assertFalse(VeilSpringPhysics.settleLandscapeDrawerOpen(320f, 0f, width, dismissVel, rejectVel))
        assertFalse(VeilSpringPhysics.settleLandscapeDrawerOpen(80f, 2800f, width, dismissVel, rejectVel))
        assertTrue(VeilSpringPhysics.settleLandscapeDrawerOpen(180f, -1500f, width, dismissVel, rejectVel))

        // Floating panel (Control Center / Connection Bottom Card)
        assertFalse(VeilSpringPhysics.shouldDismissFloatingPanel(-50f, 0f, 300f, dismissVel))
        assertFalse(VeilSpringPhysics.shouldDismissFloatingPanel(40f, 0f, 300f, dismissVel))
        assertTrue(VeilSpringPhysics.shouldDismissFloatingPanel(120f, 0f, 300f, dismissVel))
        assertTrue(VeilSpringPhysics.shouldDismissFloatingPanel(20f, 2700f, 300f, dismissVel))
        assertFalse(VeilSpringPhysics.shouldDismissFloatingPanel(80f, -1600f, 300f, dismissVel))
    }

    @Test
    fun `core UI and state models carry Compose Immutable bytecode annotation`() {
        val classes = listOf(
            SessionUiState::class.java,
            ConnectionState::class.java,
            AudioTelemetry::class.java,
            TrustedHost::class.java,
            AppSettings::class.java,
            DiscoveredHost::class.java,
            ShortcutModifiers::class.java,
            CustomMacShortcut::class.java,
            ShortcutAction::class.java,
            HostShortcutConfig::class.java,
            WindowAppGroup::class.java,
            CutoutRectDp::class.java,
            SideShortcutGeometry::class.java,
            UsableViewport::class.java,
            VideoRectPx::class.java,
        )
        val marker = "Landroidx/compose/runtime/Immutable;".toByteArray(Charsets.UTF_8)
        classes.forEach { clazz ->
            val resourcePath = "/" + clazz.name.replace('.', '/') + ".class"
            val bytes = clazz.getResourceAsStream(resourcePath)?.use { it.readBytes() }
                ?: error("Could not load bytecode for ${clazz.name}")
            assertTrue(
                bytes.containsSubarray(marker),
                "Expected @Immutable annotation in bytecode of ${clazz.name}",
            )
        }
    }

    private fun ByteArray.containsSubarray(needle: ByteArray): Boolean {
        if (needle.isEmpty()) return true
        outer@ for (i in 0..this.size - needle.size) {
            for (j in needle.indices) {
                if (this[i + j] != needle[j]) continue@outer
            }
            return true
        }
        return false
    }
}
