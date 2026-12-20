import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

final class M3AlignmentTests: XCTestCase {
  func testAppLibraryWindowGroupsAndDockAndAllApps() {
    let finderPath = "/System/Library/CoreServices/Finder.app"
    let musicPath = "/System/Applications/Music.app"
    let notesPath = "/System/Applications/Notes.app"

    let contents = LauncherContents(
      windows: [
        LauncherWindow(id: 1, pid: 10, title: "下载", appName: "访达", appPath: finderPath, width: 1200, height: 800),
        LauncherWindow(id: 2, pid: 10, title: "文稿", appName: "访达", appPath: finderPath, width: 1200, height: 800),
        LauncherWindow(id: 3, pid: 20, title: "音乐", appName: "音乐", appPath: musicPath, width: 1100, height: 760),
        LauncherWindow(id: 4, pid: 20, title: "迷你播放程序", appName: "音乐", appPath: musicPath, width: 640, height: 320),
      ],
      dock: [
        DockApp(path: finderPath, name: "访达", isRunning: true),
        DockApp(path: musicPath, name: "音乐", isRunning: true, badge: "2"),
      ],
      apps: [
        LauncherApp(path: musicPath, name: "音乐", fileName: "Music"),
        LauncherApp(path: notesPath, name: "备忘录", fileName: "Notes"),
        LauncherApp(path: finderPath, name: "访达", fileName: "Finder"),
      ],
      notice: nil
    )

    let catalog = AppLibraryCatalog.build(
      from: contents,
      activeWindowID: 3,
      activeAppPath: musicPath,
      showsWindow: true
    )

    // Dock order preserved
    XCTAssertEqual(catalog.dockApps.map(\.name), ["访达", "音乐"])

    // Window grouping counts and active-window lifting
    let groups = catalog.filteredWindowGroups(query: "")
    XCTAssertEqual(groups.count, 2)
    XCTAssertEqual(groups[0].appName, "音乐")
    XCTAssertEqual(groups[0].windowCount, 2)
    XCTAssertEqual(groups[0].headerTitle, "音乐 2")
    XCTAssertTrue(groups[0].hasActiveWindow)
    XCTAssertEqual(groups[1].appName, "访达")
    XCTAssertEqual(groups[1].windowCount, 2)
    XCTAssertEqual(groups[1].headerTitle, "访达 2")

    // Search filters window groups, Dock, and All Apps consistently
    let filteredGroups = catalog.filteredWindowGroups(query: "下载")
    XCTAssertEqual(filteredGroups.count, 1)
    XCTAssertEqual(filteredGroups.first?.windows.map(\.window.title), ["下载"])

    XCTAssertEqual(catalog.filteredDockApps(query: "music").map(\.name), ["音乐"])
    XCTAssertEqual(catalog.filteredAllApps(query: "notes", runningOnly: false).map(\.name), ["备忘录"])
    XCTAssertEqual(catalog.filteredAllApps(query: "", runningOnly: true).count, 2)
  }

  func testTailscaleIPv4Validation() {
    XCTAssertTrue(TailscaleAddressDetector.isTailnetIPv4("100.64.0.1"))
    XCTAssertTrue(TailscaleAddressDetector.isTailnetIPv4("100.100.100.100"))
    XCTAssertTrue(TailscaleAddressDetector.isTailnetIPv4("100.64.0.10"))
    XCTAssertTrue(TailscaleAddressDetector.isTailnetIPv4("100.127.255.254"))

    XCTAssertFalse(TailscaleAddressDetector.isTailnetIPv4("100.63.255.255"))
    XCTAssertFalse(TailscaleAddressDetector.isTailnetIPv4("100.128.0.1"))
    XCTAssertFalse(TailscaleAddressDetector.isTailnetIPv4("192.168.1.10"))
    XCTAssertFalse(TailscaleAddressDetector.isTailnetIPv4("127.0.0.1"))
    XCTAssertFalse(TailscaleAddressDetector.isTailnetIPv4("not-an-ip"))
  }

  func testGestureGuideCatalogMatchesBothModes() {
    let touchItems = GestureAction.behaviors(for: .touchscreen)
    XCTAssertEqual(touchItems.count, 6)
    XCTAssertEqual(
      touchItems.map(\.title),
      ["点按", "连按两次", "辅助点按", "拖拽", "滚动", "放大或缩小"]
    )
    XCTAssertTrue(touchItems.allSatisfy { !$0.subtitle.isEmpty && $0.interactionMode == .touchscreen })

    let trackpadItems = GestureAction.behaviors(for: .trackpad)
    XCTAssertEqual(trackpadItems.count, 6)
    XCTAssertEqual(
      trackpadItems.map(\.title),
      ["移动指针", "轻点来点按", "辅助点按", "拖拽", "滚动", "放大或缩小"]
    )
    XCTAssertTrue(trackpadItems.allSatisfy { !$0.subtitle.isEmpty && $0.interactionMode == .trackpad })
    XCTAssertNotEqual(
      GestureAction.footerText(for: .touchscreen),
      GestureAction.footerText(for: .trackpad)
    )
  }

  func testGestureActionDemoFramesRunRealStateMachinesForAll12Behaviors() {
    for behavior in GestureAction.Behavior.allCases {
      let frames = GestureAction.simulateDemoFrames(for: behavior)
      XCTAssertFalse(frames.isEmpty, "Expected demo frames for \(behavior)")
      let allActions = frames.flatMap(\.actions)
      XCTAssertFalse(allActions.isEmpty, "Expected real GestureActions for \(behavior)")

      switch behavior {
      case .touchTap, .touchDoubleTap:
        XCTAssertTrue(allActions.contains(where: {
          if case .pointer(_, _, let b) = $0 { return b.contains(.left) }
          return false
        }))
      case .touchSecondaryClick, .trackpadSecondaryClick:
        XCTAssertTrue(allActions.contains(where: {
          if case .pointer(_, _, let b) = $0 { return b.contains(.right) }
          return false
        }))
      case .touchDrag, .trackpadDrag:
        let leftMoves = allActions.filter {
          if case .pointer(_, _, let b) = $0 { return b.contains(.left) }
          return false
        }
        XCTAssertGreaterThanOrEqual(leftMoves.count, 2)
      case .touchScroll, .trackpadScroll:
        XCTAssertTrue(allActions.contains(where: {
          if case .scroll(_, _, _, let dy, .changed) = $0 { return dy != 0 }
          return false
        }))
      case .touchZoom:
        XCTAssertTrue(allActions.contains(where: {
          if case .magnify(_, _, let amount, .changed) = $0 { return amount > 0 }
          return false
        }))
      case .trackpadMove:
        XCTAssertTrue(allActions.contains(where: {
          if case .pointer(let x, let y, let b) = $0 { return b.isEmpty && (x != 0.5 || y != 0.5) }
          return false
        }))
      case .trackpadTapClick:
        XCTAssertTrue(allActions.contains(where: {
          if case .pointer(let x, let y, let b) = $0 { return b.contains(.left) && x < 0.5 && y < 0.5 }
          return false
        }))
      case .trackpadZoom:
        XCTAssertTrue(allActions.contains(where: {
          if case .magnify(_, _, let amount, .changed) = $0 { return amount > 0 }
          return false
        }))
      }
    }
  }

  @MainActor
  func testVideoDisplayViewRectAndNormalizationAspectFillVsFit() {
    let view = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    XCTAssertEqual(view.videoRect(), CGRect(x: 0, y: 0, width: 400, height: 800))
    XCTAssertEqual(view.videoScaleMode, .aspectFill)
    XCTAssertEqual(view.displayLayer.videoGravity, .resizeAspectFill)

    view.videoScaleMode = .aspectFit
    XCTAssertEqual(view.displayLayer.videoGravity, .resizeAspect)

    let pt = view.normalizedPoint(from: CGPoint(x: 200, y: 400))
    XCTAssertEqual(pt.x, 0.5, accuracy: 0.001)
    XCTAssertEqual(pt.y, 0.5, accuracy: 0.001)
  }

  @MainActor
  func testSessionMenuBarTouchBarAndLaunchingAppPathLifecycle() {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM3Session-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try! TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m3.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      iconCache: LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    )

    let musicPath = "/System/Applications/Music.app"
    session.setLaunchPendingForTesting(appPath: musicPath, displayName: "音乐", showsWindow: true)
    XCTAssertEqual(session.launchingAppPath, musicPath)
    XCTAssertEqual(session.currentAppDisplayInfo.name, "音乐")
    XCTAssertEqual(session.currentAppDisplayInfo.path, musicPath)

    session.handleControlResponseForTesting(.launched)
    XCTAssertNil(session.launchingAppPath)
    XCTAssertEqual(session.launchState, .idle)

    session.handleControlResponseForTesting(.menuBar(MenuBar(pid: 42, appName: "音乐", titles: ["Apple", "音乐", "控制"])))
    XCTAssertEqual(session.menuBar?.titles, ["Apple", "音乐", "控制"])
    XCTAssertEqual(session.currentAppDisplayInfo.name, "音乐")

    session.handleControlResponseForTesting(.touchBar(pid: 42, items: [
      .buttons([
        TouchBarButton(path: [0], title: "上一个"),
        TouchBarButton(path: [1], title: "播放/暂停"),
        TouchBarButton(path: [2], title: "下一个"),
      ]),
    ]))
    XCTAssertEqual(session.touchBarPID, 42)
    XCTAssertEqual(session.touchBarItems.count, 1)

    // Launch failure keeps launchingAppPath until cleared, and cancelPendingLaunch resets cleanly.
    session.setLaunchPendingForTesting(appPath: "/Applications/Broken.app", displayName: "Broken")
    session.handleControlResponseForTesting(.launchFailed(message: "No standard window"))
    XCTAssertEqual(session.launchingAppPath, "/Applications/Broken.app")
    session.clearLaunchError()
    XCTAssertNil(session.launchingAppPath)

    session.setLaunchPendingForTesting(appPath: musicPath, displayName: "音乐")
    session.cancelPendingLaunch()
    XCTAssertEqual(session.launchState, .idle)
    XCTAssertNil(session.launchingAppPath)
  }

  @MainActor
  func testAppSettingsAdaptiveDataSaverAndScaleModePersistence() {
    let suiteName = "com.veil.client.test.m3.settings.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: defaults)
    XCTAssertFalse(settings.adaptiveDataSaver)
    XCTAssertEqual(settings.videoScaleMode, .aspectFit)

    settings.adaptiveDataSaver = true
    settings.videoScaleMode = .aspectFill

    let reloaded = AppSettings(defaults: defaults)
    XCTAssertTrue(reloaded.adaptiveDataSaver)
    XCTAssertEqual(reloaded.videoScaleMode, .aspectFill)
  }
}
