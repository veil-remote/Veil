import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

final class M3BRefinementTests: XCTestCase {
  func testSafeAreaMetricsIPhone17AndMaxPopoverHeight() {
    let iphone17 = SessionSafeAreaMetrics(topInset: 59, bottomInset: 34)
    XCTAssertEqual(iphone17.capsuleBottomOffsetFromScreen, 48, accuracy: 0.001)
    XCTAssertEqual(iphone17.clearanceAboveHomeIndicator, 35, accuracy: 0.001)
    XCTAssertGreaterThanOrEqual(iphone17.clearanceAboveHomeIndicator, 34)
    XCTAssertEqual(iphone17.drawerPreviewTopInset, 67, accuracy: 0.001)
    XCTAssertEqual(iphone17.drawerOpenTopInset, 135, accuracy: 0.001)
    XCTAssertEqual(iphone17.drawerBottomPadding, 42, accuracy: 0.001)

    let maxPopover = iphone17.maxPopoverHeight(screenHeight: 874, reservedBottomHeight: 112)
    XCTAssertLessThanOrEqual(maxPopover, 874 - 59 - 16 - 48)
    XCTAssertGreaterThan(maxPopover, 400)
  }

  func testMenuBarNavigationMultiLevelDrilldownAndSeparatorIndexPaths() {
    let titles = ["Apple", "访达", "文件", "编辑"]
    let fetched: [Int: [MenuItem]] = [
      2: [
        MenuItem(title: "新建访达窗口", isEnabled: true, shortcut: "⌘N"),
        MenuItem(title: "", isEnabled: false), // separator at index 1
        MenuItem(
          title: "分享",
          isEnabled: true,
          submenu: [
            MenuItem(title: "隔空投送", isEnabled: true),
            MenuItem(
              title: "更多选项",
              isEnabled: true,
              submenu: [
                MenuItem(title: "备忘录", isEnabled: true, shortcut: "⌥⌘S"),
              ]
            ),
          ]
        ),
      ],
    ]

    var nav = MenuBarNavigationState()
    XCTAssertTrue(nav.isAtRoot)
    XCTAssertEqual(nav.depth, 0)
    XCTAssertNil(nav.currentItems(fetchedMenus: fetched))

    nav.pushTopMenu(index: 2)
    XCTAssertFalse(nav.isAtRoot)
    XCTAssertEqual(nav.depth, 1)
    XCTAssertEqual(nav.breadcrumbTitle(titles: titles, fetchedMenus: fetched), "文件")
    XCTAssertEqual(nav.currentItems(fetchedMenus: fetched)?.count, 3)

    // Drill into "分享" (index 2, preserving separator at index 1)
    nav.pushSubmenu(index: 2)
    XCTAssertEqual(nav.depth, 2)
    XCTAssertEqual(nav.breadcrumbTitle(titles: titles, fetchedMenus: fetched), "分享")
    XCTAssertEqual(nav.currentItems(fetchedMenus: fetched)?.count, 2)

    // Drill into "更多选项" (index 1)
    nav.pushSubmenu(index: 1)
    XCTAssertEqual(nav.depth, 3)
    XCTAssertEqual(nav.breadcrumbTitle(titles: titles, fetchedMenus: fetched), "更多选项")
    XCTAssertEqual(nav.fullPressPath(itemIndex: 0), [2, 2, 1, 0])

    nav.pop()
    XCTAssertEqual(nav.depth, 2)
    nav.pop()
    XCTAssertEqual(nav.depth, 1)
    nav.pop()
    XCTAssertTrue(nav.isAtRoot)
  }

  func testDrawerGesturePhysicsGateDampingThresholdsAndDepthTransform() {
    XCTAssertFalse(DrawerGesturePhysics.isVerticalDrawerIntent(translation: CGSize(width: 90, height: -20)))
    XCTAssertTrue(DrawerGesturePhysics.isVerticalDrawerIntent(translation: CGSize(width: 8, height: -48)))

    // Damped negative resistance below 0 and rubber-band above 1
    let under = DrawerGesturePhysics.progress(startProgress: 0, translationY: 100, travelDistance: 500)
    XCTAssertLessThan(under, 0)
    XCTAssertGreaterThan(under, -0.05)

    let over = DrawerGesturePhysics.progress(startProgress: 1, translationY: -200, travelDistance: 500)
    XCTAssertGreaterThan(over, 1.0)
    XCTAssertLessThan(over, 1.08)

    // Reject shallow swipe without fling velocity; accept deliberate drag or fling
    XCTAssertFalse(DrawerGesturePhysics.shouldSettleOpen(startProgress: 0, currentProgress: 0.14, predictedEndDeltaY: -20, travelDistance: 600))
    XCTAssertTrue(DrawerGesturePhysics.shouldSettleOpen(startProgress: 0, currentProgress: 0.32, predictedEndDeltaY: -10, travelDistance: 600))
    XCTAssertTrue(DrawerGesturePhysics.shouldSettleOpen(startProgress: 0, currentProgress: 0.12, predictedEndDeltaY: -180, travelDistance: 600))

    // Closing thresholds
    XCTAssertFalse(DrawerGesturePhysics.shouldSettleOpen(startProgress: 1, currentProgress: 0.65, predictedEndDeltaY: 20, travelDistance: 600))
    XCTAssertTrue(DrawerGesturePhysics.shouldSettleOpen(startProgress: 1, currentProgress: 0.88, predictedEndDeltaY: 20, travelDistance: 600))

    let closedDepth = DrawerGesturePhysics.videoDepthTransform(progress: 0)
    XCTAssertEqual(closedDepth.scale, 1.0, accuracy: 0.001)
    XCTAssertEqual(closedDepth.cornerRadius, 0, accuracy: 0.001)
    XCTAssertEqual(closedDepth.dimOpacity, 0, accuracy: 0.001)

    let openDepth = DrawerGesturePhysics.videoDepthTransform(progress: 1.0)
    XCTAssertEqual(openDepth.scale, 0.88, accuracy: 0.001)
    XCTAssertEqual(openDepth.cornerRadius, 26, accuracy: 0.001)
    XCTAssertEqual(openDepth.dimOpacity, 0.42, accuracy: 0.001)
  }

  func testWindowGroupHeaderLayoutStickyOffsetClamping() {
    XCTAssertEqual(
      WindowGroupHeaderLayout.stickyLeadingOffset(cardMinXInScroll: 20, cardWidth: 320, headerWidth: 90, horizontalPadding: 12),
      0,
      accuracy: 0.001
    )
    XCTAssertEqual(
      WindowGroupHeaderLayout.stickyLeadingOffset(cardMinXInScroll: -85, cardWidth: 320, headerWidth: 90, horizontalPadding: 12),
      85,
      accuracy: 0.001
    )
    // Clamps cleanly before card right edge (320 - 90 - 24 = 206)
    XCTAssertEqual(
      WindowGroupHeaderLayout.stickyLeadingOffset(cardMinXInScroll: -350, cardWidth: 320, headerWidth: 90, horizontalPadding: 12),
      206,
      accuracy: 0.001
    )
  }

  func testLauncherIconCacheRejectsDegenerateBlankWhiteThumbnail() async {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilBlankThumb-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let whiteImg = makeSolidImage(color: .white, size: CGSize(width: 240, height: 160))
    XCTAssertTrue(LauncherIconCache.isDegenerateBlankThumbnail(whiteImg))

    let roundedRimWhiteImg = makeRoundedCornerBlankWhiteImage(size: CGSize(width: 240, height: 160))
    XCTAssertTrue(LauncherIconCache.isDegenerateBlankThumbnail(roundedRimWhiteImg))

    let texturedImg = makeWindowLikeImage(size: CGSize(width: 240, height: 160))
    XCTAssertFalse(LauncherIconCache.isDegenerateBlankThumbnail(texturedImg))

    let cache = LauncherIconCache(cacheDirectory: tempDir)
    if let whiteJPEG = whiteImg.jpegData(compressionQuality: 0.8) {
      cache.storeWindowThumbnail(whiteJPEG, for: 9001)
      let loaded = await cache.loadOrAwaitWindowThumbnail(for: 9001)
      XCTAssertNil(loaded)
    }
    if let realJPEG = texturedImg.jpegData(compressionQuality: 0.8) {
      cache.storeWindowThumbnail(realJPEG, for: 9002)
      let loaded = await cache.loadOrAwaitWindowThumbnail(for: 9002)
      XCTAssertNotNil(loaded)
    }
  }

  @MainActor
  func testSessionMenuBarSupportAndErrorStateHandling() {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilMenuSupport-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try! TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.menusupport.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      iconCache: LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    )

    XCTAssertFalse(session.supportsMenuBar)

    let infoWithMenu = HostInfo(
      computerName: "TestMac",
      platform: .macos,
      features: [.launcher, .menuBar],
      controller: nil,
      locked: nil
    )
    session.handleControlResponseForTesting(.hello(host: infoWithMenu))
    XCTAssertTrue(session.supportsMenuBar)

    session.handleControlResponseForTesting(.menuBar(MenuBar(pid: 77, appName: "访达", titles: ["Apple", "访达", "文件"])))
    session.handleControlResponseForTesting(.menu(pid: 77, index: 2, items: [
      MenuItem(title: "新建访达窗口", isEnabled: true, shortcut: "⌘N"),
    ]))
    XCTAssertEqual(session.fetchedMenus[2]?.first?.shortcut, "⌘N")
    XCTAssertNil(session.menuError)

    session.handleControlResponseForTesting(.menuFailed(message: "App 没有响应"))
    XCTAssertEqual(session.menuError, "App 没有响应")
  }

  private func makeSolidImage(color: UIColor, size: CGSize) -> UIImage {
    UIGraphicsImageRenderer(size: size).image { ctx in
      color.setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
    }
  }

  private func makeRoundedCornerBlankWhiteImage(size: CGSize) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.opaque = false
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
      UIColor.clear.setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
      let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4), cornerRadius: 18)
      UIColor.white.setFill()
      path.fill()
    }
  }

  private func makeWindowLikeImage(size: CGSize) -> UIImage {
    UIGraphicsImageRenderer(size: size).image { ctx in
      UIColor.white.setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
      UIColor(white: 0.85, alpha: 1.0).setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: size.width * 0.28, height: size.height))
      UIColor.systemBlue.setFill()
      ctx.fill(CGRect(x: 16, y: 36, width: 42, height: 18))
      UIColor.darkGray.setFill()
      ctx.fill(CGRect(x: size.width * 0.34, y: 36, width: 120, height: 12))
      ctx.fill(CGRect(x: size.width * 0.34, y: 58, width: 96, height: 12))
    }
  }
}
