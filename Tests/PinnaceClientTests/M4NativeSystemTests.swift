import PinnaceProtocol
import SwiftUI
import UIKit
import XCTest
@testable import PinnaceClient

final class M4NativeSystemTests: XCTestCase {
  @MainActor
  func testVideoContainerFrameMatchesSafeAreaLayoutFrameAcrossPortraitAndLandscapeRotation() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    window.rootViewController = vc
    window.isHidden = false
    window.layoutIfNeeded()

    let base = window.safeAreaInsets
    // Target iPhone 17 portrait insets (top 62pt, bottom 34pt) relative to window's base safe area.
    vc.additionalSafeAreaInsets = UIEdgeInsets(
      top: 62 - base.top,
      left: -base.left,
      bottom: 34 - base.bottom,
      right: -base.right
    )
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.view.frame = window.bounds
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()

    let expectedPortrait = vc.view.safeAreaLayoutGuide.layoutFrame
    XCTAssertEqual(vc.view.backgroundColor, .black)
    XCTAssertEqual(vc.videoContainerView.backgroundColor, .black)
    XCTAssertTrue(vc.videoContainerView.clipsToBounds)
    XCTAssertGreaterThan(expectedPortrait.minY, 0)
    XCTAssertLessThan(expectedPortrait.maxY, 874)
    XCTAssertEqual(vc.videoContainerView.frame, expectedPortrait)
    XCTAssertEqual(vc.videoContainerView.frame, CGRect(x: 0, y: 62, width: 402, height: 778))
    XCTAssertEqual(vc.videoView.frame, CGRect(x: 0, y: 0, width: 402, height: 778))

    // Landscape rotation updates videoContainerView synchronously with safeAreaLayoutGuide.layoutFrame.
    window.bounds = CGRect(x: 0, y: 0, width: 874, height: 402)
    vc.view.frame = window.bounds
    let landscapeBase = window.safeAreaInsets
    vc.additionalSafeAreaInsets = UIEdgeInsets(
      top: -landscapeBase.top,
      left: 62 - landscapeBase.left,
      bottom: 21 - landscapeBase.bottom,
      right: 62 - landscapeBase.right
    )
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()

    let expectedLandscape = vc.view.safeAreaLayoutGuide.layoutFrame
    XCTAssertEqual(vc.videoContainerView.frame, expectedLandscape)
    XCTAssertEqual(vc.videoContainerView.frame, CGRect(x: 62, y: 0, width: 750, height: 381))
    XCTAssertEqual(vc.videoView.bounds.size, CGSize(width: 750, height: 381))

    // Verify SwiftUI UIHostingController + .ignoresSafeArea() hosting never double-subtracts bottom safe area.
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM4SafeAreaHost-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m4safe.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    var hostedVC: SessionCanvasViewController?
    let hostedRoot = SessionCanvasRepresentable(
      session: session,
      isKeyboardVisible: .constant(false),
      videoDimensions: .constant(.zero),
      onControllerReady: { readyVC in hostedVC = readyVC }
    )
    .ignoresSafeArea()

    let hosting = UIHostingController(rootView: hostedRoot)
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.rootViewController = hosting
    window.setNeedsLayout()
    window.layoutIfNeeded()

    let resolvedHostedVC = try XCTUnwrap(hostedVC)
    resolvedHostedVC.view.setNeedsLayout()
    resolvedHostedVC.view.layoutIfNeeded()
    let containerInWindow = resolvedHostedVC.videoContainerView.convert(
      resolvedHostedVC.videoContainerView.bounds,
      to: window
    )
    let windowSafe = window.safeAreaLayoutGuide.layoutFrame
    XCTAssertEqual(resolvedHostedVC.videoContainerView.frame, resolvedHostedVC.view.safeAreaLayoutGuide.layoutFrame)
    XCTAssertEqual(containerInWindow.minX, windowSafe.minX, accuracy: 0.5)
    XCTAssertEqual(containerInWindow.minY, windowSafe.minY, accuracy: 0.5)
    XCTAssertEqual(containerInWindow.width, windowSafe.width, accuracy: 0.5)
    XCTAssertEqual(containerInWindow.height, windowSafe.height, accuracy: 0.5)
    window.isHidden = true
  }

  @MainActor
  func testMacShortcutParserAndNativeAppMenuUIMenuConstruction() {
    XCTAssertEqual(
      MacShortcutParser.parse("⌘N"),
      .init(input: "N", modifiers: [.command])
    )
    XCTAssertEqual(
      MacShortcutParser.parse("⇧⌘N"),
      .init(input: "N", modifiers: [.shift, .command])
    )
    XCTAssertEqual(
      MacShortcutParser.parse("⌥⌘S"),
      .init(input: "S", modifiers: [.alternate, .command])
    )
    XCTAssertEqual(
      MacShortcutParser.parse("⌃⌘F"),
      .init(input: "F", modifiers: [.control, .command])
    )
    XCTAssertEqual(
      MacShortcutParser.parse("⌘⌫"),
      .init(input: "\u{8}", modifiers: [.command])
    )
    XCTAssertNil(MacShortcutParser.parse(nil))
    XCTAssertNil(MacShortcutParser.parse(""))

    let items: [MenuItem] = [
      MenuItem(title: "新建访达窗口", isEnabled: true, shortcut: "⌘N"),
      MenuItem(title: "关闭窗口", isEnabled: false, shortcut: "⌘W"),
      MenuItem(title: "", isEnabled: false), // separator at index 2
      MenuItem(title: "显示边栏", isEnabled: true, mark: "✓"),
      MenuItem(
        title: "分享",
        isEnabled: true,
        submenu: [
          MenuItem(title: "隔空投送", isEnabled: true),
          MenuItem(title: "备忘录", isEnabled: true, shortcut: "⌥⌘S"),
        ]
      ),
    ]

    var pressedPaths: [[Int]] = []
    let elements = NativeAppMenuBuilder.buildMenuElements(
      from: items,
      prefixPath: [2]
    ) { path in
      pressedPaths.append(path)
    }

    // Two .displayInline groups split by the separator at index 2
    XCTAssertEqual(elements.count, 2)
    guard let group1 = elements[0] as? UIMenu,
          let group2 = elements[1] as? UIMenu
    else {
      return XCTFail("Expected inline UIMenu separator groups")
    }
    XCTAssertTrue(group1.options.contains(.displayInline))
    XCTAssertTrue(group2.options.contains(.displayInline))
    XCTAssertEqual(group1.children.count, 2)
    XCTAssertEqual(group2.children.count, 2)

    guard let newWinCmd = group1.children[0] as? UIKeyCommand else {
      return XCTFail("Expected UIKeyCommand for shortcut item")
    }
    XCTAssertEqual(newWinCmd.title, "新建访达窗口")
    XCTAssertEqual(newWinCmd.input, "N")
    XCTAssertEqual(newWinCmd.modifierFlags, [.command])
    XCTAssertFalse(newWinCmd.attributes.contains(.disabled))

    guard let disabledCmd = group1.children[1] as? UIKeyCommand else {
      return XCTFail("Expected UIKeyCommand for disabled shortcut item")
    }
    XCTAssertTrue(disabledCmd.attributes.contains(.disabled))

    let hostButton = NativeMenuHostButton(type: .system)
    XCTAssertTrue(hostButton.showsMenuAsPrimaryAction)
    hostButton.onPressMenuItem = { path in
      pressedPaths.append(path)
    }
    XCTAssertTrue(hostButton.canPerformAction(#selector(NativeMenuHostButton.performRemoteMenuKeyCommand(_:)), withSender: newWinCmd))
    XCTAssertFalse(hostButton.canPerformAction(#selector(NativeMenuHostButton.performRemoteMenuKeyCommand(_:)), withSender: disabledCmd))

    hostButton.performRemoteMenuKeyCommand(newWinCmd)
    XCTAssertEqual(pressedPaths, [[2, 0]])

    guard let toggleSidebarAction = group2.children[0] as? UIAction else {
      return XCTFail("Expected UIAction for non-shortcut leaf item")
    }
    XCTAssertEqual(toggleSidebarAction.state, .on)

    // Submenu at original index 4 (preserving separator at index 2)
    guard let shareSubmenu = group2.children[1] as? UIMenu,
          let shareInlineGroup = shareSubmenu.children.first as? UIMenu,
          let notesSubCmd = shareInlineGroup.children.last as? UIKeyCommand
    else {
      return XCTFail("Expected nested UIMenu for 分享 -> 备忘录")
    }
    hostButton.performRemoteMenuKeyCommand(notesSubCmd)
    XCTAssertEqual(pressedPaths.last, [2, 4, 1])

    let menuA = UIMenu(title: "MenuA", children: [])
    let menuB = UIMenu(title: "MenuB", children: [])
    hostButton.applyMenuSafely(menuA)
    XCTAssertEqual(hostButton.menu?.title, "MenuA")
    hostButton.applyMenuSafely(menuB)
    XCTAssertEqual(hostButton.menu?.title, "MenuB")
  }

  @MainActor
  func testNativeMoreMenuBuilderIncludesSwitchWindowAndDestructiveDisconnect() {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM4MoreMenu-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try! TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m4more.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      iconCache: LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    )
    let finderPath = "/System/Library/CoreServices/Finder.app"
    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))
    session.handleControlResponseForTesting(.launcher(contents: LauncherContents(
      windows: [
        LauncherWindow(id: 88, pid: 300, title: "下载", appName: "访达", appPath: finderPath, width: 1200, height: 800),
      ],
      dock: [],
      apps: [],
      notice: nil
    )))

    let suiteName = "com.veil.client.test.m4settings.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let settings = AppSettings(defaults: defaults)

    let sections = NativeMoreMenuBuilder.buildImmediateElements(
      session: session,
      settings: settings,
      isKeyboardVisible: false,
      actions: .init(
        onSelectWindow: { _ in },
        onOpenLibrary: {},
        onToggleKeyboard: {},
        onOpenClipboard: {},
        onToggleScaleMode: {},
        onRequestScreenSize: { _ in },
        onTakeControl: {},
        onOpenDiagnostics: {},
        onOpenSettings: {},
        onDisconnect: {}
      )
    )

    XCTAssertEqual(sections.count, 4)
    guard let firstSection = sections.first as? UIMenu,
          let switchMenu = firstSection.children.first as? UIMenu,
          let winAction = switchMenu.children.first as? UIAction,
          let lastSection = sections.last as? UIMenu,
          let disconnectAction = lastSection.children.first as? UIAction
    else {
      return XCTFail("Expected switchWindow UIMenu and destructive disconnect UIAction")
    }

    XCTAssertEqual(switchMenu.title, "切换窗口")
    XCTAssertEqual(winAction.title, "下载")
    XCTAssertEqual(winAction.state, .on)
    XCTAssertEqual(disconnectAction.title, "断开连接")
    XCTAssertTrue(disconnectAction.attributes.contains(.destructive))
  }

  func testDockSheetDetentControllerFollowFingerTransitions() {
    XCTAssertFalse(DockSheetDetentController.isVerticalDrag(translation: CGSize(width: 60, height: -15)))
    XCTAssertTrue(DockSheetDetentController.isVerticalDrag(translation: CGSize(width: 6, height: -40)))

    // Single upward drag from collapsed advances strictly ONE detent (.peek = 0.45), never jumping straight to .large
    XCTAssertEqual(
      DockSheetDetentController.stageDuringDrag(initialStage: .collapsed, translationY: -10),
      .collapsed
    )
    XCTAssertEqual(
      DockSheetDetentController.stageDuringDrag(initialStage: .collapsed, translationY: -55),
      .peek
    )
    XCTAssertEqual(
      DockSheetDetentController.stageDuringDrag(initialStage: .collapsed, translationY: -240),
      .peek
    )

    // Upward from .peek (0.45) advances directly to .large; downward closes to .collapsed
    XCTAssertEqual(
      DockSheetDetentController.stageDuringDrag(initialStage: .peek, translationY: -130),
      .large
    )
    XCTAssertEqual(
      DockSheetDetentController.stageDuringDrag(initialStage: .peek, translationY: 80),
      .collapsed
    )

    // Downward drag from .large steps back to .peek (0.45), never dropping straight to .collapsed
    XCTAssertEqual(
      DockSheetDetentController.stageDuringDrag(initialStage: .large, translationY: 90),
      .peek
    )
    XCTAssertEqual(
      DockSheetDetentController.stageDuringDrag(initialStage: .large, translationY: 240),
      .peek
    )
  }

  func testMenuBarPopoverCompactAnchorAndOverlayDrawerGeometry() {
    let titles = ["Apple", "访达", "文件", "编辑", "显示", "前往", "窗口", "帮助"]
    let screenWidth: CGFloat = 402
    let screenHeight: CGFloat = 874
    let innerWidth = screenWidth - 28 // 374
    let chevronTrailingInInner: CGFloat = 214 // screenX = 14 + 214 = 228

    // Max height strictly 55% of screen height
    XCTAssertEqual(MenuBarPopoverLayout.maxHeight(screenHeight: screenHeight), 480, accuracy: 0.5)
    XCTAssertEqual(MenuBarPopoverLayout.rowHeight, 44)
    XCTAssertEqual(MenuBarPopoverLayout.cornerRadius, 20)
    XCTAssertEqual(MenuBarPopoverLayout.bottomSpacingToCapsule, 8)

    // Root column stays compact (198..214pt) and pins right edge to `^`
    var nav = MenuBarNavigationState()
    let rootW = MenuBarPopoverLayout.totalPopoverWidth(
      isRegularWidth: false,
      screenWidth: screenWidth,
      navState: nav,
      titles: titles,
      fetchedMenus: [:]
    )
    XCTAssertGreaterThanOrEqual(rootW, 198)
    XCTAssertLessThanOrEqual(rootW, 214)

    let rootLeading = MenuBarPopoverLayout.clampedLeadingOffset(
      popoverWidth: rootW,
      anchorTrailingX: chevronTrailingInInner,
      containerInnerWidth: innerWidth
    )
    // Right edge aligns exactly to `^` (chevronTrailingInInner) while left screen X >= 14
    XCTAssertEqual(rootLeading + rootW, chevronTrailingInInner, accuracy: 0.5)
    XCTAssertGreaterThanOrEqual(14 + rootLeading, 14)

    // Submenu with long title + shortcut expands to fit content, capped at screenWidth - 28, left-clamped >= 14
    let fetched: [Int: [MenuItem]] = [
      2: [
        MenuItem(title: "在新标签页中打开访达窗口", isEnabled: true, shortcut: "⇧⌘N"),
        MenuItem(title: "", isEnabled: false),
        MenuItem(title: "移到废纸篓", isEnabled: false, shortcut: "⌘⌫"),
      ],
    ]
    nav.pushTopMenu(index: 2)
    let subW = MenuBarPopoverLayout.totalPopoverWidth(
      isRegularWidth: false,
      screenWidth: screenWidth,
      navState: nav,
      titles: titles,
      fetchedMenus: fetched
    )
    XCTAssertGreaterThan(subW, rootW)
    XCTAssertLessThanOrEqual(subW, screenWidth - 28)

    let subLeading = MenuBarPopoverLayout.clampedLeadingOffset(
      popoverWidth: subW,
      anchorTrailingX: chevronTrailingInInner,
      containerInnerWidth: innerWidth
    )
    XCTAssertEqual(subLeading, 0, accuracy: 0.5) // Clamped cleanly at screenX = 14

    // iPad wide screen uses two-column layout when drilled into a submenu
    XCTAssertTrue(MenuBarPopoverLayout.usesTwoColumns(isRegularWidth: true, screenWidth: 820, isAtRoot: false))
    XCTAssertFalse(MenuBarPopoverLayout.usesTwoColumns(isRegularWidth: false, screenWidth: 402, isAtRoot: false))
    let ipadTwoColW = MenuBarPopoverLayout.totalPopoverWidth(
      isRegularWidth: true,
      screenWidth: 820,
      navState: nav,
      titles: titles,
      fetchedMenus: fetched
    )
    XCTAssertGreaterThan(ipadTwoColW, 214 + 200)
    let ipadLeading = MenuBarPopoverLayout.clampedLeadingOffset(
      popoverWidth: ipadTwoColW,
      anchorTrailingX: 620,
      containerInnerWidth: 820 - 28
    )
    XCTAssertEqual(ipadLeading + ipadTwoColW, 620, accuracy: 0.5)

    // Overlay App Library drawer outer geometry & 0.88 background scale
    XCTAssertEqual(AppLibrarySheetView.horizontalOuterMargin, 12)
    XCTAssertEqual(AppLibrarySheetView.cardCornerRadius, 28)
    XCTAssertGreaterThan(
      AppLibrarySheetView.bottomOuterMargin(safeAreaBottom: 34),
      SessionSafeAreaMetrics.homeIndicatorTopFromBottom
    )
    XCTAssertEqual(DrawerGesturePhysics.videoDepthTransform(progress: 1.0).scale, 0.88, accuracy: 0.001)
  }
}
