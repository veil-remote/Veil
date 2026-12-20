package com.veil.android

import com.veil.android.ui.session.MenuBarNavigationState
import com.veil.android.ui.session.MenuBarPopoverLayout
import com.veil.protocol.MenuItem
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class NativeMenuBarTest {
    private val sampleTitles = listOf("Apple", "Safari", "文件", "编辑", "显示")
    private val sampleMenus = mapOf(
        2 to listOf(
            MenuItem("新建窗口", isEnabled = true, shortcut = "⌘N"),
            MenuItem("共享", isEnabled = true, submenu = listOf(
                MenuItem("隔空投送", isEnabled = true),
                MenuItem("更多", isEnabled = true, submenu = listOf(
                    MenuItem("邮件", isEnabled = true, mark = "✓"),
                )),
            )),
            MenuItem("", isEnabled = false), // separator
            MenuItem("关闭", isEnabled = false, shortcut = "⌘W"),
        ),
    )

    @Test
    fun `navigation state handles push pop recursive submenus and press paths`() {
        val root = MenuBarNavigationState()
        assertTrue(root.isAtRoot)
        assertEquals(0, root.depth)
        assertNull(root.currentItems(sampleMenus))
        assertNull(root.fullPressPath(0))

        val fileMenu = root.pushTopMenu(2)
        assertFalse(fileMenu.isAtRoot)
        assertEquals(1, fileMenu.depth)
        assertEquals("文件", fileMenu.breadcrumbTitle(sampleTitles, sampleMenus))
        assertEquals(listOf(2, 0), fileMenu.fullPressPath(0))
        assertEquals(4, fileMenu.currentItems(sampleMenus)?.size)

        val shareSubmenu = fileMenu.pushSubmenu(1)
        assertEquals(2, shareSubmenu.depth)
        assertEquals("共享", shareSubmenu.breadcrumbTitle(sampleTitles, sampleMenus))
        assertEquals(listOf(2, 1, 0), shareSubmenu.fullPressPath(0))
        assertEquals(listOf("隔空投送", "更多"), shareSubmenu.currentItems(sampleMenus)?.map { it.title })

        val deepSubmenu = shareSubmenu.pushSubmenu(1)
        assertEquals(3, deepSubmenu.depth)
        assertEquals("更多", deepSubmenu.breadcrumbTitle(sampleTitles, sampleMenus))
        assertEquals(listOf(2, 1, 1, 0), deepSubmenu.fullPressPath(0))
        assertEquals("✓", deepSubmenu.currentItems(sampleMenus)?.first()?.mark)

        assertEquals(shareSubmenu, deepSubmenu.pop())
        assertEquals(fileMenu, shareSubmenu.pop())
        assertEquals(root, fileMenu.pop())
        assertEquals(root, root.pop())
    }

    @Test
    fun `popover layout matches iOS sizing bounds and clamps anchor offset`() {
        assertEquals(MenuBarPopoverLayout.ROOT_MIN_WIDTH_DP, MenuBarPopoverLayout.totalPopoverWidthDp(
            isRegularWidth = false,
            screenWidthDp = 402f,
            navState = MenuBarNavigationState(),
            titles = listOf("Apple", "文件"),
            fetchedMenus = sampleMenus,
        ).coerceAtLeast(MenuBarPopoverLayout.ROOT_MIN_WIDTH_DP))

        val phoneSubW = MenuBarPopoverLayout.totalPopoverWidthDp(
            isRegularWidth = false,
            screenWidthDp = 402f,
            navState = MenuBarNavigationState(selectedTopIndex = 2),
            titles = sampleTitles,
            fetchedMenus = sampleMenus,
        )
        assertTrue(phoneSubW in MenuBarPopoverLayout.SUBMENU_MIN_WIDTH_DP..MenuBarPopoverLayout.SUBMENU_MAX_WIDTH_DP)

        val tabletSplitW = MenuBarPopoverLayout.totalPopoverWidthDp(
            isRegularWidth = true,
            screenWidthDp = 1024f,
            navState = MenuBarNavigationState(selectedTopIndex = 2),
            titles = sampleTitles,
            fetchedMenus = sampleMenus,
        )
        assertTrue(tabletSplitW > phoneSubW)
        assertTrue(tabletSplitW <= MenuBarPopoverLayout.TABLET_MAX_TOTAL_WIDTH_DP)

        assertEquals(473f, MenuBarPopoverLayout.maxHeightDp(860f), 0.1f)
        assertEquals(180f, MenuBarPopoverLayout.maxHeightDp(200f), 0.1f)

        // Right-aligned to anchorTrailingXDp=300, clamped within [0, container-width]
        assertEquals(86f, MenuBarPopoverLayout.clampedLeadingOffsetDp(214f, 300f, 370f), 0.1f)
        assertEquals(0f, MenuBarPopoverLayout.clampedLeadingOffsetDp(280f, 200f, 370f), 0.1f)
        assertEquals(156f, MenuBarPopoverLayout.clampedLeadingOffsetDp(214f, 400f, 370f), 0.1f)
    }
}
