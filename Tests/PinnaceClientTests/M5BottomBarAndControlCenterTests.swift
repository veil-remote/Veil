import PinnaceProtocol
import SwiftUI
import XCTest
@testable import PinnaceClient

final class M5BottomBarAndControlCenterTests: XCTestCase {
  func testBottomBar402ptExactGeometryForTwoPieceAndThreePieceModes() {
    let screenWidth: CGFloat = 402

    XCTAssertEqual(SessionBottomBarLayout.horizontalMargin, 16)
    XCTAssertEqual(SessionBottomBarLayout.elementSpacing, 12)
    XCTAssertEqual(SessionBottomBarLayout.barHeight, 52)
    XCTAssertEqual(SessionBottomBarLayout.cornerRadius, 26)
    XCTAssertEqual(SessionBottomBarLayout.moreButtonDiameter, 52)
    XCTAssertEqual(SessionBottomBarLayout.touchBarButtonWidth, 84)
    XCTAssertEqual(SessionBottomBarLayout.bottomClearanceAboveHomeIndicator, 12)
    XCTAssertEqual(SessionBottomBarLayout.glassContainerSpacing, 8)
    XCTAssertLessThan(SessionBottomBarLayout.glassContainerSpacing, SessionBottomBarLayout.elementSpacing)

    // 2-piece mode (WeChat / no Touch Bar): 402 - 16*2 - 52 - 12 = 306pt
    let wechatCapsuleWidth = SessionBottomBarLayout.leftCapsuleWidth(
      containerWidth: screenWidth,
      showsTouchBar: false
    )
    XCTAssertEqual(wechatCapsuleWidth, 306, accuracy: 0.001)
    let twoPieceTotal = SessionBottomBarLayout.horizontalMargin * 2
      + wechatCapsuleWidth
      + SessionBottomBarLayout.elementSpacing
      + SessionBottomBarLayout.moreButtonDiameter
    XCTAssertEqual(twoPieceTotal, screenWidth, accuracy: 0.001)

    // 3-piece mode (App with Touch Bar): 306 - 84 - 12 = 210pt
    let touchBarAppCapsuleWidth = SessionBottomBarLayout.leftCapsuleWidth(
      containerWidth: screenWidth,
      showsTouchBar: true
    )
    XCTAssertEqual(touchBarAppCapsuleWidth, 210, accuracy: 0.001)
    let threePieceTotal = SessionBottomBarLayout.horizontalMargin * 2
      + touchBarAppCapsuleWidth
      + SessionBottomBarLayout.elementSpacing
      + SessionBottomBarLayout.touchBarButtonWidth
      + SessionBottomBarLayout.elementSpacing
      + SessionBottomBarLayout.moreButtonDiameter
    XCTAssertEqual(threePieceTotal, screenWidth, accuracy: 0.001)

    // Bottom clearance: exact 12pt above Home Indicator top (13pt from screen bottom)
    let bottomPad = SessionBottomBarLayout.bottomPaddingFromScreenEdge(safeAreaBottom: 34)
    XCTAssertEqual(bottomPad - SessionSafeAreaMetrics.homeIndicatorTopFromBottom, 12, accuracy: 0.001)
    XCTAssertEqual(SessionBottomBarLayout.bottomPaddingFromScreenEdge(safeAreaBottom: 0), 12, accuracy: 0.001)
  }

  @MainActor
  func testTouchBarVisibilityRequiresHostCapabilityAndClearsOnAppSwitchOrFailure() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM5TouchBar-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m5tb.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.setStateForTesting(.streaming, activeHostKey: "host-tb")

    let sampleItem = TouchBarItem.buttons([
      TouchBarButton(path: [0], title: "编写", symbol: "square.and.pencil"),
    ])

    // Without .touchBar in HostInfo.features, hasActiveTouchBar stays false.
    session.setHostInfoForTesting(HostInfo(
      computerName: "Test Mac",
      platform: .macos,
      features: [.launcher, .menuBar],
      controller: nil,
      locked: nil
    ))
    session.handleControlResponseForTesting(.touchBar(pid: 501, items: [sampleItem]))
    XCTAssertFalse(session.supportsTouchBar)
    XCTAssertFalse(session.hasActiveTouchBar)

    // With .touchBar feature + active Mail PID 501 reporting Touch Bar items, hasActiveTouchBar becomes true.
    session.setHostInfoForTesting(HostInfo(
      computerName: "Test Mac",
      platform: .macos,
      features: [.launcher, .menuBar, .touchBar],
      controller: nil,
      locked: nil
    ))
    session.handleControlResponseForTesting(.menuBar(MenuBar(pid: 501, appName: "邮件", titles: ["Apple", "邮件"])))
    session.handleControlResponseForTesting(.touchBar(pid: 501, items: [sampleItem]))
    XCTAssertTrue(session.supportsTouchBar)
    XCTAssertTrue(session.hasActiveTouchBar)
    XCTAssertEqual(session.touchBarPID, 501)

    // Stale Touch Bar response from another PID is ignored while PID 501 is frontmost.
    session.handleControlResponseForTesting(.touchBar(pid: 999, items: []))
    XCTAssertTrue(session.hasActiveTouchBar)

    // Switching frontmost app to WeChat (PID 602) immediately clears stale Touch Bar items.
    session.handleControlResponseForTesting(.menuBar(MenuBar(pid: 602, appName: "微信", titles: ["Apple", "微信"])))
    XCTAssertFalse(session.hasActiveTouchBar)
    XCTAssertTrue(session.touchBarItems.isEmpty)
    XCTAssertNil(session.touchBarPID)

    // Restoring Touch Bar items and receiving .touchBarFailed clears items cleanly.
    session.handleControlResponseForTesting(.touchBar(pid: 602, items: [sampleItem]))
    XCTAssertTrue(session.hasActiveTouchBar)
    session.handleControlResponseForTesting(.touchBarFailed(message: "no touch bar"))
    XCTAssertFalse(session.hasActiveTouchBar)
    XCTAssertTrue(session.touchBarItems.isEmpty)
  }

  @MainActor
  func testPopoverMutualExclusionAndAutoKeyboardSettingPersistence() {
    // Tapping a different popover trigger switches directly; tapping the active one closes it.
    var active: SessionBottomPopover = .none
    active = SessionBottomBarLayout.nextPopover(current: active, tapped: .menuBar)
    XCTAssertEqual(active, .menuBar)

    active = SessionBottomBarLayout.nextPopover(current: active, tapped: .touchBar)
    XCTAssertEqual(active, .touchBar)

    active = SessionBottomBarLayout.nextPopover(current: active, tapped: .controlCenter)
    XCTAssertEqual(active, .controlCenter)

    active = SessionBottomBarLayout.nextPopover(current: active, tapped: .controlCenter)
    XCTAssertEqual(active, .none)

    let suiteName = "com.veil.client.test.m5cc.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: defaults)
    XCTAssertTrue(settings.autoShowKeyboardOnTextInput)
    settings.autoShowKeyboardOnTextInput = false

    let reloaded = AppSettings(defaults: defaults)
    XCTAssertFalse(reloaded.autoShowKeyboardOnTextInput)
  }

  func testM57LandscapeVerticalRailGeometryAndPopoverAnchorDirections() {
    let portraitScreen = CGSize(width: 402, height: 874)
    let landscapeScreen = CGSize(width: 874, height: 402)

    // Popover anchor direction: .bottom in portrait, .trailing (leftward from right rail) in landscape
    XCTAssertEqual(SessionBottomBarLayout.popoverAnchorDirection(screenSize: portraitScreen), .bottom)
    XCTAssertEqual(SessionBottomBarLayout.popoverAnchorDirection(screenSize: landscapeScreen), .trailing)
    XCTAssertEqual(SessionBottomBarLayout.popoverAnchorDirection(isLandscape: false), .bottom)
    XCTAssertEqual(SessionBottomBarLayout.popoverAnchorDirection(isLandscape: true), .trailing)

    // Unified landscape rail constants
    XCTAssertEqual(SessionBottomBarLayout.landscapeRailButtonDiameter, 48, accuracy: 0.001)
    XCTAssertEqual(SessionBottomBarLayout.landscapeCompactRailButtonDiameter, 44, accuracy: 0.001)
    XCTAssertEqual(SessionBottomBarLayout.landscapeRailSpacing, 12, accuracy: 0.001)
    XCTAssertEqual(SessionBottomBarLayout.landscapeCompactRailSpacing, 10, accuracy: 0.001)
    XCTAssertEqual(SessionBottomBarLayout.landscapeRailEdgeMargin, 8, accuracy: 0.001)
    XCTAssertEqual(SessionBottomBarLayout.landscapeRailReservedWidth, 64, accuracy: 0.001)
    XCTAssertEqual(ViewportInputCoordinateMapper.landscapeRailReservedSideWidth, 64, accuracy: 0.001)

    // 402pt tall iPhone landscape with Touch Bar (zero persistent ⌘C / ⌘V):
    // 4 × 44pt circles + 3 × 10pt gaps = 206pt; top/bottom = 98pt
    let rightWithTouchBar = SessionBottomBarLayout.rightRailGeometry(
      screenHeight: 402,
      showsTouchBar: true
    )
    XCTAssertEqual(rightWithTouchBar.slots, [.library, .touchBar, .keyboard, .more])
    XCTAssertEqual(rightWithTouchBar.buttonCount, 4)
    XCTAssertEqual(rightWithTouchBar.buttonDiameter, 44, accuracy: 0.001)
    XCTAssertEqual(rightWithTouchBar.spacing, 10, accuracy: 0.001)
    XCTAssertEqual(rightWithTouchBar.edgeMargin, 10, accuracy: 0.001)
    XCTAssertEqual(rightWithTouchBar.totalHeight, 206, accuracy: 0.001)
    XCTAssertEqual(rightWithTouchBar.topMargin, 98, accuracy: 0.001)
    XCTAssertEqual(rightWithTouchBar.bottomMargin, 98, accuracy: 0.001)
    XCTAssertEqual(
      (rightWithTouchBar.buttonFrame(at: 0, inScreenWidth: 874, isLeading: false).minY
        + rightWithTouchBar.buttonFrame(at: 3, inScreenWidth: 874, isLeading: false).maxY) * 0.5,
      201,
      accuracy: 0.001
    )

    // 402pt tall iPhone landscape without Touch Bar (zero persistent ⌘C / ⌘V):
    // 3 × 44pt circles + 2 × 10pt gaps = 152pt; top/bottom = 125pt
    let rightNoTouchBar = SessionBottomBarLayout.rightRailGeometry(
      screenHeight: 402,
      showsTouchBar: false
    )
    XCTAssertEqual(rightNoTouchBar.slots, [.library, .keyboard, .more])
    XCTAssertEqual(rightNoTouchBar.buttonCount, 3)
    XCTAssertEqual(rightNoTouchBar.totalHeight, 152, accuracy: 0.001)
    XCTAssertEqual(rightNoTouchBar.topMargin, 125, accuracy: 0.001)
    XCTAssertEqual(rightNoTouchBar.bottomMargin, 125, accuracy: 0.001)

    // Popover anchor indices & <= 60% height cap
    XCTAssertEqual(SessionBottomBarLayout.landscapePopoverAnchorIndex(for: .menuBar, showsTouchBar: true), 0)
    XCTAssertEqual(SessionBottomBarLayout.landscapePopoverAnchorIndex(for: .touchBar, showsTouchBar: true), 1)
    XCTAssertEqual(SessionBottomBarLayout.landscapePopoverAnchorIndex(for: .controlCenter, showsTouchBar: true), 3)
    XCTAssertEqual(SessionBottomBarLayout.landscapePopoverAnchorIndex(for: .controlCenter, showsTouchBar: false), 2)
    XCTAssertLessThanOrEqual(SessionBottomBarLayout.landscapeMaxPopoverHeight(screenHeight: 402), 402 * 0.60)
  }

  func testM58CompactControlCenterLayoutConstants() {
    XCTAssertLessThanOrEqual(ControlCenterLayout.maxPanelWidth, 300)
    XCTAssertLessThanOrEqual(ControlCenterLayout.intrinsicGridPanelWidth, 300)
    XCTAssertEqual(ControlCenterLayout.intrinsicGridPanelWidth, 292, accuracy: 0.001)
    XCTAssertLessThanOrEqual(SessionBottomBarLayout.controlCenterWidth(containerWidth: 402), 300)
    XCTAssertLessThanOrEqual(SessionBottomBarLayout.controlCenterWidth(containerWidth: 874), 300)

    XCTAssertEqual(ControlCenterLayout.cornerRadius, 24, accuracy: 0.001)
    XCTAssertEqual(ControlCenterLayout.contentPadding, 16, accuracy: 0.001)
    XCTAssertEqual(ControlCenterLayout.groupSpacing, 12, accuracy: 0.001)

    // 4-column quick toggle grid: 56x56, cornerRadius 16, icon 20pt, spacing 12pt
    XCTAssertEqual(ControlCenterLayout.quickGridColumns, 4)
    XCTAssertEqual(ControlCenterLayout.quickTileSize, 56, accuracy: 0.001)
    XCTAssertEqual(ControlCenterLayout.quickTileCornerRadius, 16, accuracy: 0.001)
    XCTAssertEqual(ControlCenterLayout.quickTileIconSize, 20, accuracy: 0.001)
    XCTAssertEqual(ControlCenterLayout.quickTileSpacing, 12, accuracy: 0.001)

    // Input mode icon-morphing quick tile (`cursorarrow` / `rectangle.and.hand.point.up.left.fill`)
    XCTAssertEqual(InteractionMode.touchscreen.symbolName, "cursorarrow")
    XCTAssertEqual(InteractionMode.trackpad.symbolName, "rectangle.and.hand.point.up.left.fill")
    XCTAssertEqual(InteractionMode.touchscreen.toggled, .trackpad)
    XCTAssertEqual(InteractionMode.trackpad.toggled, .touchscreen)

    // Performance mini chart height 44pt & action rows (`连接信息` / `键盘` / `断开`) height 44pt
    XCTAssertEqual(ControlCenterLayout.performanceChartHeight, 44, accuracy: 0.001)
    XCTAssertEqual(ControlCenterLayout.actionRowHeight, 44, accuracy: 0.001)
    XCTAssertEqual(ControlCenterLayout.actionRowIconSize, 20, accuracy: 0.001)
    XCTAssertEqual(ControlCenterLayout.anchorSpacingToButton, 10, accuracy: 0.001)

    // Max height <= 55% of screen height
    XCTAssertLessThanOrEqual(ControlCenterLayout.maxPanelHeight(screenHeight: 874), 874 * 0.55)
    XCTAssertLessThanOrEqual(ControlCenterLayout.maxPanelHeight(screenHeight: 402), 402 * 0.55)
  }

  @MainActor
  func testM58BottomBarRemainsTopMostAndHitTestableAcrossAllDrawerDetents() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let mainWindow = UIWindow(windowScene: scene)
    mainWindow.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    let rootVC = UIViewController()
    mainWindow.rootViewController = rootVC
    mainWindow.isHidden = false
    mainWindow.layoutIfNeeded()

    // Present a 2-detent drawer sheet (0.45 peek + .large) on mainWindow
    let sheetVC = UIViewController()
    sheetVC.modalPresentationStyle = .pageSheet
    let peekId = UISheetPresentationController.Detent.Identifier("peek045")
    if let sheet = sheetVC.sheetPresentationController {
      sheet.detents = [
        .custom(identifier: peekId) { ctx in ctx.maximumDetentValue * DockSheetDetentStage.peekFraction },
        .large(),
      ]
      sheet.selectedDetentIdentifier = peekId
    }
    rootVC.present(sheetVC, animated: false)
    mainWindow.layoutIfNeeded()

    // Mount top-most PassthroughHUDWindow hosting SessionBottomBarView in the same UIWindowScene
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM58HUD-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m58.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    let settings = AppSettings()
    let hudController = SessionHUDOverlayWindowController()
    defer {
      hudController.teardown()
      rootVC.dismiss(animated: false)
      mainWindow.isHidden = true
    }

    let interactiveRects = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: CGSize(width: 402, height: 874),
      safeAreaBottom: 34,
      showsTouchBar: false
    )
    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: interactiveRects
    ) {
      SessionBottomBarView(
        session: session,
        settings: settings,
        activePopover: .constant(.none),
        isKeyboardVisible: .constant(false),
        screenSize: CGSize(width: 402, height: 874),
        safeAreaBottom: 34,
        onSwitchInteractionMode: { _ in },
        onOpenLibrary: {},
        onOpenClipboard: {},
        onOpenSettings: {},
        onOpenDiagnostics: {},
        onRequestScreenSize: { _ in },
        onPopoverRectChanged: { _ in },
        onBarRectChanged: { _ in }
      )
    }

    let hudWindow = try XCTUnwrap(hudController.window)
    hudWindow.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    hudWindow.layoutIfNeeded()

    let bottomPad = SessionBottomBarLayout.bottomPaddingFromScreenEdge(safeAreaBottom: 34, isLandscape: false)
    let dockCenterY = 874 - bottomPad - SessionBottomBarLayout.barHeight * 0.5
    let moreButtonPoint = CGPoint(x: 402 - 16 - 26, y: dockCenterY)
    let capsulePoint = CGPoint(x: 120, y: dockCenterY)
    let drawerInteriorPoint = CGPoint(x: 200, y: 560)
    let outsideAboveDrawerPoint = CGPoint(x: 200, y: 140)

    // 1. At 0.45 peek detent: HUD window sits strictly above mainWindow & sheet, hits dock, passes through drawer & outside area
    XCTAssertGreaterThan(hudWindow.windowLevel.rawValue, mainWindow.windowLevel.rawValue)
    XCTAssertFalse(hudWindow.canBecomeKey)
    XCTAssertNotNil(hudWindow.hitTest(moreButtonPoint, with: nil))
    XCTAssertNotNil(hudWindow.hitTest(capsulePoint, with: nil))
    XCTAssertNil(hudWindow.hitTest(drawerInteriorPoint, with: nil))
    XCTAssertNil(hudWindow.hitTest(outsideAboveDrawerPoint, with: nil))

    // 2. At .large detent: drawer expands to top, yet HUD dock stays top-most & hit-testable, and opening ••• hits Control Center
    sheetVC.sheetPresentationController?.selectedDetentIdentifier = .large
    mainWindow.layoutIfNeeded()
    hudWindow.layoutIfNeeded()

    XCTAssertGreaterThan(hudWindow.windowLevel.rawValue, mainWindow.windowLevel.rawValue)
    XCTAssertNotNil(hudWindow.hitTest(moreButtonPoint, with: nil))
    XCTAssertNotNil(hudWindow.hitTest(capsulePoint, with: nil))
    XCTAssertNil(hudWindow.hitTest(drawerInteriorPoint, with: nil))

    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: true,
      interactiveRects: interactiveRects
    ) {
      SessionBottomBarView(
        session: session,
        settings: settings,
        activePopover: .constant(.controlCenter),
        isKeyboardVisible: .constant(false),
        screenSize: CGSize(width: 402, height: 874),
        safeAreaBottom: 34,
        onSwitchInteractionMode: { _ in },
        onOpenLibrary: {},
        onOpenClipboard: {},
        onOpenSettings: {},
        onOpenDiagnostics: {},
        onRequestScreenSize: { _ in },
        onPopoverRectChanged: { _ in },
        onBarRectChanged: { _ in }
      )
    }
    hudWindow.layoutIfNeeded()
    // Control Center card above ••• over the .large drawer is hit-testable
    let controlCenterInteriorPoint = CGPoint(x: 260, y: 620)
    XCTAssertNotNil(hudWindow.hitTest(controlCenterInteriorPoint, with: nil))

    // Minor 12: When isVisible becomes false, SessionHUDOverlayWindowController immediately tears down window (nil)
    hudController.update(
      in: scene,
      isVisible: false,
      hasActivePopover: false,
      interactiveRects: interactiveRects
    ) {
      EmptyView()
    }
    XCTAssertNil(hudController.window)

    // Minor 11: Depth-scoped Dock menu accessibility identifiers prevent duplicate IDs across nested submenu levels
    var dockNav = DockMenuNavigationState()
    XCTAssertEqual(dockNav.itemAccessibilityIdentifier(itemIndex: 0), "dockMenuItem_0")
    dockNav.pushSubmenu(index: 3)
    XCTAssertEqual(dockNav.itemAccessibilityIdentifier(itemIndex: 1), "dockMenuItem_3_1")
    dockNav.pushSubmenu(index: 1)
    XCTAssertEqual(dockNav.itemAccessibilityIdentifier(itemIndex: 2), "dockMenuItem_3_1_2")
  }

  @MainActor
  func testDeferredMenuCompletionCancelledWhenMenuClosesMidFlight() async {
    let scope = DeferredMenuPresentationScope()
    let gen1 = scope.beginPresentation()
    XCTAssertTrue(scope.isPresenting)
    XCTAssertTrue(scope.isGenerationActive(gen1))

    var rawCompletionInvocations = 0
    let gate1 = scope.makeGate(generation: gen1) { _ in
      rawCompletionInvocations += 1
    }

    var wasTaskCancelled = false
    let pendingTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(5))
      if Task.isCancelled {
        wasTaskCancelled = true
      }
    }
    scope.registerTask(pendingTask)

    // User dismisses UIContextMenuInteraction mid-flight before fetchDockMenu / fetchMenuBar completes
    scope.endPresentation()
    await pendingTask.value
    XCTAssertFalse(scope.isPresenting)
    XCTAssertTrue(wasTaskCancelled)

    // Late completion arriving after menu dismissal must NOT invoke UIKit's completion / setNeedsUpdate
    let deliveredLate = gate1.complete([UIAction(title: "新建窗口") { _ in }])
    XCTAssertFalse(deliveredLate)
    XCTAssertEqual(rawCompletionInvocations, 0)
    XCTAssertEqual(scope.suppressedLateCompletionCount, 1)

    // Next fresh menu presentation completes cleanly once and suppresses duplicate completion
    let gen2 = scope.beginPresentation()
    var gen2Count = 0
    let gate2 = scope.makeGate(generation: gen2) { _ in
      gen2Count += 1
    }
    XCTAssertTrue(gate2.complete([UIAction(title: "关于访达") { _ in }]))
    XCTAssertFalse(gate2.complete([UIAction(title: "重复回调") { _ in }]))
    XCTAssertEqual(gen2Count, 1)
  }

  @MainActor
  func testNativeDockMenuBuilderAndPostMenuSystemLoadingHUDLifecycle() async throws {
    let dockItems: [MenuItem] = [
      MenuItem(title: "新建访达窗口", isEnabled: true),
      MenuItem(title: "", isEnabled: false),
      MenuItem(title: "倒空废纸篓", isEnabled: false),
      MenuItem(
        title: "选项",
        isEnabled: true,
        submenu: [
          MenuItem(title: "在程序坞中保留", isEnabled: true, mark: "✓"),
          MenuItem(title: "在访达中显示", isEnabled: true),
        ]
      ),
    ]

    var selectedPath: [Int]?
    let groups = NativeDockMenuBuilder.buildMenuElements(
      from: dockItems,
      prefixPath: []
    ) { path in
      selectedPath = path
    }
    XCTAssertEqual(groups.count, 2)
    let firstInline = try XCTUnwrap(groups[0] as? UIMenu)
    let secondInline = try XCTUnwrap(groups[1] as? UIMenu)
    XCTAssertTrue(firstInline.options.contains(.displayInline))
    XCTAssertTrue(secondInline.options.contains(.displayInline))

    let disabledAction = try XCTUnwrap(secondInline.children[0] as? UIAction)
    XCTAssertTrue(disabledAction.attributes.contains(.disabled))

    let optionsSubmenu = try XCTUnwrap(secondInline.children[1] as? UIMenu)
    XCTAssertEqual(optionsSubmenu.title, "选项")
    let subInline = try XCTUnwrap(optionsSubmenu.children[0] as? UIMenu)
    let keepInDock = try XCTUnwrap(subInline.children[0] as? UIAction)
    XCTAssertEqual(keepInDock.state, .on)
    _ = selectedPath

    // System loading HUD UIKit geometry: 44x44 UIVisualEffectView(cornerRadius: 12) + UIActivityIndicatorView(.medium)
    let hudView = SystemMenuActionLoadingHUDView(frame: CGRect(x: 0, y: 0, width: 180, height: 76))
    hudView.applyPhase(.spinnerOnly)
    hudView.layoutIfNeeded()
    XCTAssertFalse(hudView.isHidden)
    XCTAssertTrue(hudView.spinner.isAnimating)
    XCTAssertEqual(hudView.blurContainer.frame.size, CGSize(width: 44, height: 44))
    XCTAssertEqual(hudView.blurContainer.layer.cornerRadius, 12)

    hudView.applyPhase(.slowCaption(PinnaceSessionClient.menuActionSlowCaptionText))
    hudView.layoutIfNeeded()
    XCTAssertEqual(hudView.captionLabel.text, "正在打开…")
    XCTAssertEqual(hudView.captionLabel.font.pointSize, 12)
    XCTAssertGreaterThan(hudView.blurContainer.frame.width, 44)

    // Session state machine: 300ms minimum duration, slow caption threshold, and timeout toast
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("m512-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.test.m512.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)

    session.beginMenuActionLoadingHUD(
      minDuration: .milliseconds(160),
      slowCaptionThreshold: .milliseconds(80),
      timeout: .milliseconds(420)
    )
    XCTAssertEqual(session.menuActionLoadingPhase, PinnaceSessionClient.MenuActionLoadingPhase.spinnerOnly)

    for _ in 0..<25 where session.menuActionLoadingPhase == .spinnerOnly {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(
      session.menuActionLoadingPhase,
      PinnaceSessionClient.MenuActionLoadingPhase.slowCaption(PinnaceSessionClient.menuActionSlowCaptionText)
    )

    for _ in 0..<35 where session.menuActionLoadingPhase != .hidden {
      try? await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertEqual(session.menuActionLoadingPhase, PinnaceSessionClient.MenuActionLoadingPhase.hidden)
    XCTAssertEqual(session.latestToastEvent?.message, PinnaceSessionClient.menuActionTimeoutToastText)
  }

  @MainActor
  func testM511SessionBottomBarHiddenWheneverLibraryDrawerIsOpenAndRestoredOnClose() throws {
    // Collapsed drawer in active settled streaming session -> session bottom bar is visible
    XCTAssertTrue(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false
      )
    )

    // Drawer presented (both 0.45 peek and .large full-screen set showLibrarySheet == true) -> session bottom bar MUST hide
    XCTAssertFalse(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: true
      )
    )

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let hudController = SessionHUDOverlayWindowController()
    defer { hudController.teardown() }

    let rects = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: CGSize(width: 402, height: 874),
      safeAreaBottom: 34,
      showsTouchBar: false
    )

    // 1. Collapsed: HUD window is mounted and visible
    let visibleCollapsed = SessionBottomBarLayout.isSessionBottomBarVisible(
      isStreaming: true,
      isPresentationSettled: true,
      isScreenLocked: false,
      hasModalSheet: false,
      isLibraryDrawerPresented: false
    )
    hudController.update(in: scene, isVisible: visibleCollapsed, hasActivePopover: false, interactiveRects: rects) {
      Color.clear
    }
    XCTAssertNotNil(hudController.window)
    XCTAssertEqual(hudController.window?.isHidden, false)

    // 2. Drawer opens (0.45 peek / .large): HUD window tears down immediately (invisible, zero touch interception)
    for stage in [DockSheetDetentStage.peek, DockSheetDetentStage.large] {
      let isDrawerOpen = stage != .collapsed
      let visibleWhileOpen = SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: isDrawerOpen
      )
      XCTAssertFalse(visibleWhileOpen)
      hudController.update(in: scene, isVisible: visibleWhileOpen, hasActivePopover: false, interactiveRects: rects) {
        Color.clear
      }
      XCTAssertNil(hudController.window, "Session bottom bar HUD window must be nil/hidden at stage \(stage)")
    }

    // 3. Drawer collapses: HUD window restores cleanly
    hudController.update(in: scene, isVisible: visibleCollapsed, hasActivePopover: false, interactiveRects: rects) {
      Color.clear
    }
    XCTAssertNotNil(hudController.window)
    XCTAssertEqual(hudController.window?.isHidden, false)
  }

  @MainActor
  func testLandscapeDynamicIslandAvoidanceBothOrientationsAndIPadZeroRegression() throws {
    let iPhoneBounds = CGRect(x: 0, y: 0, width: 874, height: 402)
    let iPhoneSafe = CGRect(x: 62, y: 0, width: 750, height: 382)

    // 1. Dynamic Island on LEFT (UIInterfaceOrientation.landscapeRight == UIDeviceOrientation.landscapeLeft)
    let islandLeftSide = SessionSafeAreaMetrics.landscapeCutoutSide(
      interfaceOrientation: .landscapeRight,
      safeAreaLeading: 62,
      safeAreaTrailing: 62
    )
    XCTAssertEqual(islandLeftSide, .leading)
    let islandLeftCutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: .landscapeRight,
      safeAreaLeading: 62,
      safeAreaTrailing: 62
    )
    XCTAssertEqual(islandLeftCutout.leading, 62, accuracy: 0.001)
    XCTAssertEqual(islandLeftCutout.trailing, 0, accuracy: 0.001)

    let leftSideReserved = SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: islandLeftCutout.leading)
    let rightSideReservedIslandLeft = SessionBottomBarLayout.landscapeTrailingReservedWidth(
      forTrailingCutoutInset: islandLeftCutout.trailing,
      screenHeight: iPhoneBounds.height
    )
    XCTAssertEqual(leftSideReserved, 64, accuracy: 0.001)
    XCTAssertEqual(rightSideReservedIslandLeft, 64, accuracy: 0.001)

    let videoFrameIslandLeft = ViewportInputCoordinateMapper.videoContainerFrame(
      in: iPhoneBounds,
      safeAreaLayoutFrame: iPhoneSafe,
      reservedBottomHeight: 0,
      enforceLandscapeSideMargin: true,
      leadingReservedSideWidth: leftSideReserved,
      trailingReservedSideWidth: rightSideReservedIslandLeft
    )
    XCTAssertEqual(videoFrameIslandLeft.minX, 64, accuracy: 0.001)
    XCTAssertEqual(iPhoneBounds.maxX - videoFrameIslandLeft.maxX, 64, accuracy: 0.001)
    XCTAssertEqual(videoFrameIslandLeft.width, 746, accuracy: 0.001)

    // Unified right rail (`⊞`, `操作`, `⌨️`, `•••`) sits in `[820..864]` — zero persistent `⌘C / ⌘V` and zero bottom-left occlusion!
    let rightRailIslandLeft = SessionBottomBarLayout.rightRailGeometry(
      screenHeight: iPhoneBounds.height,
      showsTouchBar: true,
      trailingCutoutInset: islandLeftCutout.trailing
    )
    XCTAssertFalse(rightRailIslandLeft.isVerticallySplit)
    XCTAssertEqual(rightRailIslandLeft.slots, [.library, .touchBar, .keyboard, .more])
    XCTAssertEqual(rightRailIslandLeft.buttonOriginX(inScreenWidth: iPhoneBounds.width, isLeading: false), 820, accuracy: 0.001)
    XCTAssertEqual(rightRailIslandLeft.totalHeight, 206, accuracy: 0.001)
    for idx in 0..<rightRailIslandLeft.buttonCount {
      let frame = rightRailIslandLeft.slotFrame(at: idx, inScreenWidth: iPhoneBounds.width)
      XCTAssertGreaterThanOrEqual(frame.minX, videoFrameIslandLeft.maxX + 8)
    }

    // Fallback interactive rects report strictly 1 tight right-rail rect (left/center/bottom canvas 100% passthrough)
    let rectsIslandLeft = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: iPhoneBounds.size,
      safeAreaBottom: 20,
      showsTouchBar: true,
      leadingCutoutInset: islandLeftCutout.leading,
      trailingCutoutInset: islandLeftCutout.trailing
    )
    XCTAssertEqual(rectsIslandLeft.count, 1)
    XCTAssertGreaterThanOrEqual(rectsIslandLeft[0].minX, videoFrameIslandLeft.maxX + 8)

    // Drawer with Dynamic Island on LEFT: left peek 115pt > 62pt, full-bleed maxX == 874
    XCTAssertEqual(DrawerAxis.trailingLeftPeekWidth(screenWidth: 874, trailingCutoutInset: islandLeftCutout.trailing), 115, accuracy: 0.001)
    XCTAssertEqual(DrawerAxis.trailingRailScreenMargin(forTrailingCutoutInset: islandLeftCutout.trailing), 16, accuracy: 0.001)
    let drawerIslandLeft = DrawerAxis.trailing.restingAssemblyFrame(in: iPhoneBounds, trailingCutoutInset: islandLeftCutout.trailing)
    XCTAssertGreaterThan(drawerIslandLeft.minX, 62)
    XCTAssertEqual(drawerIslandLeft.maxX, 874, accuracy: 0.001)
    XCTAssertEqual(drawerIslandLeft.height, 402, accuracy: 0.001)

    // 2. Dynamic Island on RIGHT (UIInterfaceOrientation.landscapeLeft == UIDeviceOrientation.landscapeRight)
    let islandRightSide = SessionSafeAreaMetrics.landscapeCutoutSide(
      interfaceOrientation: .landscapeLeft,
      safeAreaLeading: 62,
      safeAreaTrailing: 62
    )
    XCTAssertEqual(islandRightSide, .trailing)
    let islandRightCutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: .landscapeLeft,
      safeAreaLeading: 62,
      safeAreaTrailing: 62
    )
    XCTAssertEqual(islandRightCutout.leading, 0, accuracy: 0.001)
    XCTAssertEqual(islandRightCutout.trailing, 62, accuracy: 0.001)

    let rightSideReservedIslandRight = SessionBottomBarLayout.landscapeTrailingReservedWidth(
      forTrailingCutoutInset: islandRightCutout.trailing,
      screenHeight: iPhoneBounds.height
    )
    XCTAssertEqual(rightSideReservedIslandRight, 118, accuracy: 0.001)

    let videoFrameIslandRight = ViewportInputCoordinateMapper.videoContainerFrame(
      in: iPhoneBounds,
      safeAreaLayoutFrame: iPhoneSafe,
      reservedBottomHeight: 0,
      enforceLandscapeSideMargin: true,
      leadingReservedSideWidth: SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: islandRightCutout.leading),
      trailingReservedSideWidth: rightSideReservedIslandRight
    )
    XCTAssertEqual(videoFrameIslandRight, CGRect(x: 64, y: 0, width: 692, height: 382))

    // Unified right rail shifts cleanly inside the trailing Dynamic Island (`edgeMargin = 66` -> `[764..808]` < `812`),
    // completely clearing both static 126pt island AND 280pt dual-Live-Activity Dynamic Island, with zero vertical jump!
    let rightRailIslandRight = SessionBottomBarLayout.rightRailGeometry(
      screenHeight: iPhoneBounds.height,
      showsTouchBar: true,
      trailingCutoutInset: islandRightCutout.trailing
    )
    XCTAssertFalse(rightRailIslandRight.isVerticallySplit)
    XCTAssertEqual(rightRailIslandRight.edgeMargin, 66, accuracy: 0.001)
    let railRectIslandRight = try XCTUnwrap(rightRailIslandRight.interactiveGroupRects(inScreenWidth: iPhoneBounds.width).first)
    XCTAssertEqual(railRectIslandRight.minX, 764, accuracy: 0.001)
    XCTAssertEqual(railRectIslandRight.maxX, 808, accuracy: 0.001)
    XCTAssertGreaterThanOrEqual(railRectIslandRight.minX, videoFrameIslandRight.maxX + 8)
    XCTAssertLessThanOrEqual(railRectIslandRight.maxX, iPhoneBounds.width - islandRightCutout.trailing - 4)

    let staticRightIslandRect = CGRect(x: 874 - 62, y: 138, width: 62, height: 126)
    let expandedDualLiveActivityRightRect = CGRect(
      x: 874 - 62,
      y: iPhoneBounds.midY - LandscapeRailGeometry.maxExpandedDynamicIslandSpan * 0.5,
      width: 62,
      height: LandscapeRailGeometry.maxExpandedDynamicIslandSpan
    )
    let fullRightCutoutStrip = CGRect(x: 874 - 62, y: 0, width: 62, height: iPhoneBounds.height)
    XCTAssertFalse(railRectIslandRight.intersects(staticRightIslandRect))
    XCTAssertFalse(railRectIslandRight.intersects(expandedDualLiveActivityRightRect))
    XCTAssertFalse(railRectIslandRight.intersects(fullRightCutoutStrip))

    for idx in 0..<rightRailIslandRight.buttonCount {
      let frameRight = rightRailIslandRight.slotFrame(at: idx, inScreenWidth: iPhoneBounds.width)
      let frameLeft = rightRailIslandLeft.slotFrame(at: idx, inScreenWidth: iPhoneBounds.width)
      XCTAssertEqual(frameRight.minY, frameLeft.minY, accuracy: 0.001, "180° rotation must keep zero vertical jump")
      XCTAssertEqual(frameRight.height, frameLeft.height, accuracy: 0.001)
    }

    // 3. PassthroughHUDWindow hit-test verification
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let hudWindow = PassthroughHUDWindow(windowScene: scene)
    hudWindow.bounds = iPhoneBounds
    let rootVC = UIViewController()
    rootVC.view.frame = iPhoneBounds
    hudWindow.rootViewController = rootVC
    hudWindow.isHUDInteractive = true
    hudWindow.isHidden = false

    hudWindow.interactiveRectsInWindow = rectsIslandLeft
    let libLeft = rightRailIslandLeft.buttonFrame(at: 0, inScreenWidth: iPhoneBounds.width, isLeading: false)
    let touchBarLeft = rightRailIslandLeft.buttonFrame(at: 1, inScreenWidth: iPhoneBounds.width, isLeading: false)
    let keyboardLeft = rightRailIslandLeft.buttonFrame(at: 2, inScreenWidth: iPhoneBounds.width, isLeading: false)
    let moreLeft = rightRailIslandLeft.buttonFrame(at: 3, inScreenWidth: iPhoneBounds.width, isLeading: false)
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: libLeft.midX, y: libLeft.midY), with: nil))
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: touchBarLeft.midX, y: touchBarLeft.midY), with: nil))
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: keyboardLeft.midX, y: keyboardLeft.midY), with: nil))
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: moreLeft.midX, y: moreLeft.midY), with: nil))
    XCTAssertNil(hudWindow.hitTest(CGPoint(x: 124, y: 352), with: nil), "Old bottom-left canvas corner MUST pass through")
    XCTAssertNil(hudWindow.hitTest(CGPoint(x: 32, y: 100), with: nil), "Left cutout strip top must pass through")
    XCTAssertNil(hudWindow.hitTest(CGPoint(x: 32, y: 201), with: nil), "Dynamic Island center gap must pass through")
    XCTAssertNil(hudWindow.hitTest(CGPoint(x: 32, y: 301), with: nil), "Left cutout strip bottom must pass through")
    XCTAssertNil(hudWindow.hitTest(CGPoint(x: 437, y: 201), with: nil), "Video canvas center must pass through")

    let rectsIslandRight = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: iPhoneBounds.size,
      safeAreaBottom: 20,
      showsTouchBar: true,
      leadingCutoutInset: islandRightCutout.leading,
      trailingCutoutInset: islandRightCutout.trailing
    )
    XCTAssertEqual(rectsIslandRight.count, 1)
    hudWindow.interactiveRectsInWindow = rectsIslandRight
    let topRightBtn = rightRailIslandRight.buttonFrame(at: 0, inScreenWidth: iPhoneBounds.width, isLeading: false)
    let touchBarBtn = rightRailIslandRight.buttonFrame(at: 1, inScreenWidth: iPhoneBounds.width, isLeading: false)
    let keyboardBtn = rightRailIslandRight.buttonFrame(at: 2, inScreenWidth: iPhoneBounds.width, isLeading: false)
    let bottomMoreBtn = rightRailIslandRight.buttonFrame(at: 3, inScreenWidth: iPhoneBounds.width, isLeading: false)
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: topRightBtn.midX, y: topRightBtn.midY), with: nil))
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: touchBarBtn.midX, y: touchBarBtn.midY), with: nil))
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: keyboardBtn.midX, y: keyboardBtn.midY), with: nil))
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: bottomMoreBtn.midX, y: bottomMoreBtn.midY), with: nil))
    XCTAssertNil(hudWindow.hitTest(CGPoint(x: 842, y: 201), with: nil), "Right Dynamic Island cutout strip must pass through")
    XCTAssertNil(hudWindow.hitTest(CGPoint(x: 124, y: 352), with: nil), "Bottom-left video corner must pass through")

    // Drawer open fades out `操作` in place while keeping `× / 🔍 / •••` anchored at fixed coordinates
    // inside [764..808] and excluding the hidden `操作` slot from PassthroughHUDWindow hit-testing.
    let rectsDrawerOpen = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: iPhoneBounds.size,
      safeAreaBottom: 20,
      showsTouchBar: true,
      leadingCutoutInset: islandRightCutout.leading,
      trailingCutoutInset: islandRightCutout.trailing,
      isDrawerPresented: true
    )
    XCTAssertEqual(rectsDrawerOpen.count, 2)
    XCTAssertEqual(rectsDrawerOpen[0], topRightBtn)
    XCTAssertEqual(rectsDrawerOpen[1].minX, 764, accuracy: 0.001)
    XCTAssertEqual(rectsDrawerOpen[1].width, 44, accuracy: 0.001)
    XCTAssertEqual(rectsDrawerOpen[1].minY, keyboardBtn.minY, accuracy: 0.001)
    XCTAssertEqual(rectsDrawerOpen[1].maxY, bottomMoreBtn.maxY, accuracy: 0.001)
    XCTAssertEqual(rectsDrawerOpen[1].height, 98, accuracy: 0.001)

    hudWindow.interactiveRectsInWindow = rectsDrawerOpen
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: topRightBtn.midX, y: topRightBtn.midY), with: nil), "Fixed `×` anchor must hit-test")
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: keyboardBtn.midX, y: keyboardBtn.midY), with: nil), "Fixed `🔍` anchor must hit-test")
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: bottomMoreBtn.midX, y: bottomMoreBtn.midY), with: nil), "Fixed `•••` anchor must hit-test")
    XCTAssertNil(hudWindow.hitTest(CGPoint(x: touchBarBtn.midX, y: touchBarBtn.midY), with: nil), "Hidden `操作` slot must pass through to drawer")

    // Without Touch Bar, the minimal 3-button right rail (`⊞`, `⌨️`, `•••`) is strictly 152pt tall.
    let rectsNoTouchBar = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: iPhoneBounds.size,
      safeAreaBottom: 20,
      showsTouchBar: false,
      leadingCutoutInset: islandRightCutout.leading,
      trailingCutoutInset: islandRightCutout.trailing
    )
    XCTAssertEqual(rectsNoTouchBar.count, 1)
    XCTAssertEqual(rectsNoTouchBar[0].height, 152, accuracy: 0.001)
    hudWindow.isHidden = true

    // Drawer with Dynamic Island on RIGHT: pure-black drawer STILL flush to right edge (maxX == 874),
    // while `× / 🔍 / •••` rail shifts left of safeAreaInsets.right (trailingMargin = 66pt -> buttons [762..808] < 812)
    let drawerTrailingMarginIslandRight = DrawerAxis.trailingRailScreenMargin(forTrailingCutoutInset: islandRightCutout.trailing)
    XCTAssertEqual(drawerTrailingMarginIslandRight, 66, accuracy: 0.001)
    XCTAssertLessThan(iPhoneBounds.width - drawerTrailingMarginIslandRight, iPhoneBounds.width - 62)
    XCTAssertEqual(DrawerAxis.trailingRailStripWidth(forTrailingCutoutInset: islandRightCutout.trailing), 128, accuracy: 0.001)
    let drawerIslandRight = DrawerAxis.trailing.restingAssemblyFrame(in: iPhoneBounds, trailingCutoutInset: islandRightCutout.trailing)
    XCTAssertEqual(drawerIslandRight.minX, 96, accuracy: 0.001)
    XCTAssertEqual(drawerIslandRight.maxX, 874, accuracy: 0.001, "Pure-black drawer must stay flush to right screen edge with zero white leak")
    XCTAssertEqual(drawerIslandRight.height, 402, accuracy: 0.001)

    // 4. iPad Landscape (zero horizontal safe area): 48pt buttons, 12pt spacing, zero regression
    let iPadCutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: .landscapeRight,
      safeAreaLeading: 0,
      safeAreaTrailing: 0
    )
    XCTAssertEqual(iPadCutout.leading, 0, accuracy: 0.001)
    XCTAssertEqual(iPadCutout.trailing, 0, accuracy: 0.001)
    let iPadRail = SessionBottomBarLayout.rightRailGeometry(screenHeight: 834, showsTouchBar: true, trailingCutoutInset: iPadCutout.trailing)
    XCTAssertFalse(iPadRail.isVerticallySplit)
    XCTAssertEqual(iPadRail.buttonDiameter, 48, accuracy: 0.001)
    XCTAssertEqual(iPadRail.spacing, 12, accuracy: 0.001)
    XCTAssertEqual(iPadRail.edgeMargin, 8, accuracy: 0.001)
    XCTAssertEqual(
      PadFloatingRailLayout.fallbackInteractiveRects(
        screenSize: CGSize(width: 1210, height: 834),
        safeAreaTrailing: 0,
        showsTouchBar: true,
        isCollapsed: false,
        isDrawerPresented: false,
        isTrailingDrawerAxis: true
      ).count,
      1
    )
    XCTAssertEqual(DrawerAxis.trailingRailScreenMargin(forTrailingCutoutInset: iPadCutout.trailing), 16, accuracy: 0.001)
    XCTAssertEqual(DrawerAxis.trailingLeftPeekWidth(screenWidth: 1210, trailingCutoutInset: iPadCutout.trailing), 38, accuracy: 0.001)

    // 5. Unknown orientation conservative fallback with symmetric (62, 62) safe areas protects BOTH sides
    let unknownCutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: .unknown,
      safeAreaLeading: 62,
      safeAreaTrailing: 62
    )
    XCTAssertEqual(unknownCutout.leading, 62, accuracy: 0.001)
    XCTAssertEqual(unknownCutout.trailing, 62, accuracy: 0.001)
  }

  func testUnifiedLandscapeRightRailClearsVideoCanvasAndExpandedDynamicIslandAcrossAllIPhoneModels() throws {
    struct DeviceLandscapeSpec {
      let name: String
      let size: CGSize
      let cutoutInset: CGFloat
      let safeBottom: CGFloat
    }

    let devices: [DeviceLandscapeSpec] = [
      DeviceLandscapeSpec(name: "iPhone mini / X (375pt)", size: CGSize(width: 812, height: 375), cutoutInset: 44, safeBottom: 21),
      DeviceLandscapeSpec(name: "iPhone 15 / 16 Pro (393pt)", size: CGSize(width: 852, height: 393), cutoutInset: 59, safeBottom: 21),
      DeviceLandscapeSpec(name: "iPhone 16 Pro / 17 / 17 Pro (402pt)", size: CGSize(width: 874, height: 402), cutoutInset: 62, safeBottom: 20),
      DeviceLandscapeSpec(name: "iPhone 15 Pro Max / 16 Plus (430pt)", size: CGSize(width: 932, height: 430), cutoutInset: 59, safeBottom: 21),
      DeviceLandscapeSpec(name: "iPhone 16 Pro Max / 17 Pro Max (440pt)", size: CGSize(width: 956, height: 440), cutoutInset: 62, safeBottom: 20),
      DeviceLandscapeSpec(name: "Future Deep-Island iPhone (70pt)", size: CGSize(width: 900, height: 410), cutoutInset: 70, safeBottom: 21),
      DeviceLandscapeSpec(name: "iPhone SE (No Cutout)", size: CGSize(width: 667, height: 375), cutoutInset: 0, safeBottom: 0),
    ]

    for device in devices {
      for showsTouchBar in [false, true] {
        for isIslandOnRight in [false, true] {
          let leadingCutout = isIslandOnRight ? 0 : device.cutoutInset
          let trailingCutout = isIslandOnRight ? device.cutoutInset : 0

          let leadingReserved = SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: leadingCutout)
          let trailingReserved = SessionBottomBarLayout.landscapeTrailingReservedWidth(
            forTrailingCutoutInset: trailingCutout,
            screenHeight: device.size.height
          )
          let safeAreaFrame = CGRect(
            x: leadingCutout,
            y: 0,
            width: device.size.width - leadingCutout - trailingCutout,
            height: device.size.height - device.safeBottom
          )
          let videoFrame = ViewportInputCoordinateMapper.videoContainerFrame(
            in: CGRect(origin: .zero, size: device.size),
            safeAreaLayoutFrame: safeAreaFrame,
            reservedBottomHeight: 0,
            enforceLandscapeSideMargin: true,
            leadingReservedSideWidth: leadingReserved,
            trailingReservedSideWidth: trailingReserved
          )

          let rail = SessionBottomBarLayout.rightRailGeometry(
            screenHeight: device.size.height,
            showsTouchBar: showsTouchBar,
            trailingCutoutInset: trailingCutout
          )
          let expectedSlots: [LandscapeRightRailSlot] = showsTouchBar
            ? [.library, .touchBar, .keyboard, .more]
            : [.library, .keyboard, .more]
          XCTAssertEqual(rail.slots, expectedSlots, "\(device.name) must contain zero persistent copy/paste slots")
          XCTAssertEqual(rail.totalHeight, showsTouchBar ? 206 : 152, accuracy: 0.001)

          let interactiveRects = SessionBottomBarLayout.fallbackInteractiveRects(
            screenSize: device.size,
            safeAreaBottom: device.safeBottom,
            showsTouchBar: showsTouchBar,
            leadingCutoutInset: leadingCutout,
            trailingCutoutInset: trailingCutout
          )
          XCTAssertEqual(interactiveRects.count, 1, "\(device.name) must have strictly 1 right-rail interactive rect")
          let railRect = interactiveRects[0]

          // 1. 100% outside Mac video canvas (no bottom-left or center occlusion)
          XCTAssertGreaterThanOrEqual(railRect.minX, videoFrame.maxX + 8, "\(device.name) must stay >= 8pt clear of video canvas")
          XCTAssertLessThanOrEqual(railRect.maxX, device.size.width - 8, "\(device.name) must stay inside right screen margin")

          // 2. Vertical headroom & Home Indicator clearance across 375pt-440pt heights
          XCTAssertGreaterThanOrEqual(rail.topMargin, 12, "\(device.name) top margin must clear top edge")
          XCTAssertGreaterThanOrEqual(
            rail.bottomMargin,
            max(12, device.safeBottom + 8),
            "\(device.name) bottom margin must clear Home Indicator"
          )

          // 3. Minimum 44x44pt touch targets on every circular rail button
          for idx in 0..<rail.buttonCount {
            let slotFrame = rail.slotFrame(at: idx, inScreenWidth: device.size.width)
            XCTAssertGreaterThanOrEqual(slotFrame.width, 44)
            XCTAssertGreaterThanOrEqual(slotFrame.height, 44)
          }

          // 4. Zero overlap with 280pt dual-Live-Activity Dynamic Island AND full-height cutout strip on either side
          if device.cutoutInset > 0 {
            let cutoutX: CGFloat = isIslandOnRight ? (device.size.width - device.cutoutInset) : 0
            let expandedIsland = CGRect(
              x: cutoutX,
              y: device.size.height * 0.5 - LandscapeRailGeometry.maxExpandedDynamicIslandSpan * 0.5,
              width: device.cutoutInset,
              height: LandscapeRailGeometry.maxExpandedDynamicIslandSpan
            )
            let fullEdgeCutout = CGRect(x: cutoutX, y: 0, width: device.cutoutInset, height: device.size.height)
            XCTAssertFalse(railRect.intersects(expandedIsland), "\(device.name) overlapped 280pt dual-Live-Activity Dynamic Island")
            XCTAssertFalse(railRect.intersects(fullEdgeCutout), "\(device.name) overlapped full-height cutout edge")
          }

          // 5. Popovers (Control Center & Touch Bar) sit cleanly to the left of the rail without clipping leading safe strip
          let popoverTrailingInset = SessionBottomBarLayout.landscapePopoverTrailingInset(
            forTrailingCutoutInset: trailingCutout,
            screenHeight: device.size.height
          )
          let popoverMaxX = device.size.width - popoverTrailingInset
          XCTAssertLessThanOrEqual(popoverMaxX, railRect.minX - 10, "\(device.name) popover must not collide with right rail")
          let ccWidth = SessionBottomBarLayout.controlCenterWidth(
            containerWidth: min(402, device.size.width - leadingReserved - trailingReserved)
          )
          XCTAssertGreaterThanOrEqual(popoverMaxX - ccWidth, leadingReserved + 8, "\(device.name) Control Center must clear leading strip")
          XCTAssertGreaterThanOrEqual(popoverMaxX - 240, leadingReserved + 8, "\(device.name) Touch Bar must clear leading strip")
        }
      }
    }
  }

  @MainActor
  func testSimplifiedSettingsOptimalDefaultsOnFreshInstall() throws {
    let suiteName = "com.veil.client.test.simplify.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: defaults)
    XCTAssertEqual(settings.audioDeliveryMode, .qualityPriority)
    XCTAssertEqual(settings.preferredAudioProfile, .auto)
    XCTAssertTrue(settings.muteHostAudio)
    XCTAssertFalse(settings.allowAudioMixWithOthers)
    XCTAssertEqual(settings.defaultDisplayPreset, .matchScreen)
    XCTAssertEqual(settings.videoScaleMode, .aspectFit)
    XCTAssertEqual(settings.interactionMode, .touchscreen)
    XCTAssertTrue(settings.isNaturalScrollingEnabled)
    XCTAssertEqual(settings.trackpadSensitivity, 1.0, accuracy: 0.0001)
    XCTAssertTrue(settings.autoShowKeyboardOnTextInput)
    XCTAssertTrue(settings.clipboardSyncEnabled)
    XCTAssertFalse(settings.adaptiveDataSaver)

    XCTAssertTrue(StreamQualityPreferences.isAdaptiveQualityEnabled(defaults: defaults))
    XCTAssertFalse(StreamQualityPreferences.isHUDEnabled(defaults: defaults))
    XCTAssertFalse(StreamQualityPreferences.isRemoteCameraEnabled(defaults: defaults))
  }

  @MainActor
  func testLandscapeRightRailFixedSlotAnchorsAndHitTestingAcrossDrawerToggle() throws {
    let landscapeSizes: [CGSize] = [
      CGSize(width: 812, height: 375),
      CGSize(width: 852, height: 393),
      CGSize(width: 874, height: 402),
      CGSize(width: 932, height: 430),
      CGSize(width: 956, height: 440),
    ]

    for size in landscapeSizes {
      for showsTouchBar in [false, true] {
        for trailingCutout in [CGFloat(0), CGFloat(62)] {
          let closedRail = SessionBottomBarLayout.rightRailGeometry(
            screenHeight: size.height,
            showsTouchBar: showsTouchBar,
            trailingCutoutInset: trailingCutout,
            isDrawerPresented: false
          )
          let openRail = SessionBottomBarLayout.rightRailGeometry(
            screenHeight: size.height,
            showsTouchBar: showsTouchBar,
            trailingCutoutInset: trailingCutout,
            isDrawerPresented: true
          )

          let expectedSlots: [LandscapeRightRailSlot] = showsTouchBar
            ? [.library, .touchBar, .keyboard, .more]
            : [.library, .keyboard, .more]
          XCTAssertEqual(closedRail.slots, expectedSlots)
          XCTAssertEqual(closedRail.slots, openRail.slots)
          XCTAssertEqual(closedRail.totalHeight, openRail.totalHeight, accuracy: 0.001)

          // Every slot keeps exact 0.000pt displacement between closed and open drawer states.
          let libraryIdx = try XCTUnwrap(closedRail.slotIndex(for: .library))
          let keyboardIdx = try XCTUnwrap(closedRail.slotIndex(for: .keyboard))
          let moreIdx = try XCTUnwrap(closedRail.slotIndex(for: .more))

          XCTAssertEqual(closedRail.slotFrame(at: libraryIdx, inScreenWidth: size.width), openRail.slotFrame(at: libraryIdx, inScreenWidth: size.width))
          XCTAssertEqual(closedRail.slotFrame(at: keyboardIdx, inScreenWidth: size.width), openRail.slotFrame(at: keyboardIdx, inScreenWidth: size.width))
          XCTAssertEqual(closedRail.slotFrame(at: moreIdx, inScreenWidth: size.width), openRail.slotFrame(at: moreIdx, inScreenWidth: size.width))

          if showsTouchBar {
            let touchBarIdx = try XCTUnwrap(closedRail.slotIndex(for: .touchBar))
            XCTAssertEqual(closedRail.slotFrame(at: touchBarIdx, inScreenWidth: size.width), openRail.slotFrame(at: touchBarIdx, inScreenWidth: size.width))
          }

          // Visibility flags
          for idx in closedRail.slots.indices {
            XCTAssertTrue(closedRail.isSlotVisible(at: idx))
          }
          XCTAssertTrue(openRail.isSlotVisible(at: libraryIdx))
          XCTAssertTrue(openRail.isSlotVisible(at: keyboardIdx))
          XCTAssertTrue(openRail.isSlotVisible(at: moreIdx))
          if let touchBarIdx = openRail.slotIndex(for: .touchBar) {
            XCTAssertFalse(openRail.isSlotVisible(at: touchBarIdx))
          } else {
            XCTAssertTrue(openRail.hiddenSlotIndices.isEmpty)
          }

          // Drawer-open HUD interactive rects keep minimal 152pt rect when Touch Bar is absent
          // and exclude hidden `操作` even with PassthroughHUDWindow's ±2pt hit expansion.
          let openRects = SessionBottomBarLayout.fallbackInteractiveRects(
            screenSize: size,
            safeAreaBottom: 20,
            showsTouchBar: showsTouchBar,
            leadingCutoutInset: 0,
            trailingCutoutInset: trailingCutout,
            isDrawerPresented: true
          )
          if let touchBarIdx = openRail.slotIndex(for: .touchBar) {
            let touchBarFrame = openRail.slotFrame(at: touchBarIdx, inScreenWidth: size.width)
            for rect in openRects {
              let expanded = rect.insetBy(dx: -2, dy: -2)
              XCTAssertFalse(expanded.intersects(touchBarFrame), "Hidden Touch Bar slot must not intersect drawer-open HUD hit rects")
            }
          } else {
            XCTAssertEqual(openRects.count, 1)
            XCTAssertEqual(openRects[0].height, 152, accuracy: 0.001)
          }
        }
      }
    }

    // Real PassthroughHUDWindow toggle sequence (closed -> open -> closed) on 874×402
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let hudSize = CGSize(width: 874, height: 402)
    let hudWindow = PassthroughHUDWindow(windowScene: scene)
    hudWindow.bounds = CGRect(origin: .zero, size: hudSize)
    let rootVC = UIViewController()
    rootVC.view.frame = CGRect(origin: .zero, size: hudSize)
    hudWindow.rootViewController = rootVC
    hudWindow.isHUDInteractive = true
    hudWindow.isHidden = false
    defer { hudWindow.isHidden = true }

    for showsTouchBar in [false, true] {
      let rail = SessionBottomBarLayout.rightRailGeometry(
        screenHeight: hudSize.height,
        showsTouchBar: showsTouchBar,
        trailingCutoutInset: 62,
        isDrawerPresented: false
      )
      let libFrame = rail.slotFrame(at: try XCTUnwrap(rail.slotIndex(for: .library)), inScreenWidth: hudSize.width)
      let kbdFrame = rail.slotFrame(at: try XCTUnwrap(rail.slotIndex(for: .keyboard)), inScreenWidth: hudSize.width)
      let moreFrame = rail.slotFrame(at: try XCTUnwrap(rail.slotIndex(for: .more)), inScreenWidth: hudSize.width)
      let touchBarFrame = rail.slotIndex(for: .touchBar).map { rail.slotFrame(at: $0, inScreenWidth: hudSize.width) }

      let closedRects = SessionBottomBarLayout.fallbackInteractiveRects(
        screenSize: hudSize,
        safeAreaBottom: 20,
        showsTouchBar: showsTouchBar,
        trailingCutoutInset: 62,
        isDrawerPresented: false
      )
      let openRects = SessionBottomBarLayout.fallbackInteractiveRects(
        screenSize: hudSize,
        safeAreaBottom: 20,
        showsTouchBar: showsTouchBar,
        trailingCutoutInset: 62,
        isDrawerPresented: true
      )

      // 1. Closed state: all visible rail buttons hit-test
      hudWindow.interactiveRectsInWindow = closedRects
      XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: libFrame.midX, y: libFrame.midY), with: nil))
      if let touchBarFrame {
        XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: touchBarFrame.midX, y: touchBarFrame.midY), with: nil))
      }
      XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: kbdFrame.midX, y: kbdFrame.midY), with: nil))
      XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: moreFrame.midX, y: moreFrame.midY), with: nil))

      // 2. Open state: `×`, `🔍`, `•••` hit-test at exact same centers; hidden `操作` passes through
      hudWindow.interactiveRectsInWindow = openRects
      XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: libFrame.midX, y: libFrame.midY), with: nil))
      if let touchBarFrame {
        XCTAssertNil(hudWindow.hitTest(CGPoint(x: touchBarFrame.midX, y: touchBarFrame.midY), with: nil))
      }
      XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: kbdFrame.midX, y: kbdFrame.midY), with: nil))
      XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: moreFrame.midX, y: moreFrame.midY), with: nil))

      // 3. Re-closed state: full hit-testing restores identically
      hudWindow.interactiveRectsInWindow = closedRects
      if let touchBarFrame {
        XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: touchBarFrame.midX, y: touchBarFrame.midY), with: nil))
      }
    }
  }

  @MainActor
  func testOnDemandCopyPasteEntriesInKeyboardAccessoryBarAndControlCenter() throws {
    // 1. Keyboard InputAccessoryBar exposes `⌘C`, `⌘V`, and `粘贴` with exact shortcut combos.
    var combos: [([UInt32], UInt32)] = []
    var pasteClipboardCount = 0
    let bar = InputAccessoryBar(handlers: .init(
      onKeyTap: { _ in },
      onModifierChanged: { _, _ in },
      onShortcutCombo: { mods, sym in combos.append((mods, sym)) },
      onPasteClipboard: { pasteClipboardCount += 1 },
      onDismiss: {}
    ))
    bar.haptics = HapticFeedback(isEnabled: false)
    let wrapper = UIView(frame: CGRect(x: 0, y: 0, width: 852, height: InputAccessoryBarLayout.height))
    bar.frame = wrapper.bounds
    wrapper.addSubview(bar)
    bar.layoutIfNeeded()

    let copyChip = try XCTUnwrap(bar.shortcutButtons.first { $0.accessibilityIdentifier == "input-accessory.chip.copy" })
    let pasteShortcutChip = try XCTUnwrap(bar.shortcutButtons.first { $0.accessibilityIdentifier == "input-accessory.chip.pasteShortcut" })
    let pasteClipboardChip = try XCTUnwrap(bar.shortcutButtons.first { $0.accessibilityIdentifier == "input-accessory.chip.pasteClipboard" })

    copyChip.sendActions(for: .touchUpInside)
    pasteShortcutChip.sendActions(for: .touchUpInside)
    pasteClipboardChip.sendActions(for: .touchUpInside)

    XCTAssertEqual(combos.count, 2)
    XCTAssertEqual(combos[0].0, [Keysym.commandLeft])
    XCTAssertEqual(combos[0].1, UInt32(UnicodeScalar("c").value))
    XCTAssertEqual(combos[1].0, [Keysym.commandLeft])
    XCTAssertEqual(combos[1].1, UInt32(UnicodeScalar("v").value))
    XCTAssertEqual(pasteClipboardCount, 1)

    // 2. Control Center `剪贴板` tile menu actions trigger dismiss + copy/paste/openClipboard cleanly.
    XCTAssertEqual(ControlCenterClipboardAction.allCases, [.copy, .paste, .openClipboard])

    for action in ControlCenterClipboardAction.allCases {
      var dispatched: [([UInt32], UInt32)] = []
      var dismissCount = 0
      var openSheetCount = 0
      action.perform(
        sendKeyCombo: { mods, sym in dispatched.append((mods, sym)) },
        onDismiss: { dismissCount += 1 },
        onOpenClipboard: { openSheetCount += 1 }
      )
      XCTAssertEqual(dismissCount, 1)
      switch action {
      case .copy:
        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched[0].0, [Keysym.commandLeft])
        XCTAssertEqual(dispatched[0].1, UInt32(UnicodeScalar("c").value))
        XCTAssertEqual(openSheetCount, 0)
      case .paste:
        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched[0].0, [Keysym.commandLeft])
        XCTAssertEqual(dispatched[0].1, UInt32(UnicodeScalar("v").value))
        XCTAssertEqual(openSheetCount, 0)
      case .openClipboard:
        XCTAssertTrue(dispatched.isEmpty)
        XCTAssertEqual(openSheetCount, 1)
      }
    }

    // 3. Tallest Control Center root layout (including `远程时静音 Mac`) still fits one screen on 393pt landscape.
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM5CC-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let suiteName = "com.veil.client.test.m5cc.height.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m5cc.height.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.setStateForTesting(.streaming, activeHostKey: "host-cc")
    session.setHostInfoForTesting(HostInfo(
      computerName: "Test Mac",
      platform: .macos,
      features: [.launcher, .menuBar, .highFidelityAudio],
      controller: nil,
      locked: nil
    ))
    let settings = AppSettings(defaults: defaults)
    let panelView = SessionControlCenterPopoverView(
      session: session,
      settings: settings,
      subpage: .constant(.root),
      isKeyboardVisible: .constant(false),
      videoDimensions: CGSize(width: 1920, height: 1080),
      panelWidth: ControlCenterLayout.intrinsicGridPanelWidth,
      maxPanelHeight: 1000,
      onSwitchInteractionMode: { _ in },
      onOpenClipboard: {},
      onOpenLibrary: {},
      onOpenSettings: {},
      onRequestScreenSize: { _ in },
      onDismiss: {}
    )
    let host = UIHostingController(rootView: panelView)
    host.view.bounds = CGRect(x: 0, y: 0, width: ControlCenterLayout.intrinsicGridPanelWidth, height: 1000)
    host.view.layoutIfNeeded()
    let measured = host.sizeThatFits(in: CGSize(width: ControlCenterLayout.intrinsicGridPanelWidth, height: 1000))
    let max393LandscapeHeight = ControlCenterLayout.landscapeMaxPanelHeight(
      screenHeight: 393,
      topMargin: 12,
      bottomMargin: 21
    )
    XCTAssertEqual(max393LandscapeHeight, 360, accuracy: 0.001)
    XCTAssertGreaterThan(measured.height, 250)
    XCTAssertLessThanOrEqual(measured.height, max393LandscapeHeight)
  }
}
