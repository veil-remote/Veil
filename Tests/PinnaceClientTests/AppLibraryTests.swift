import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

final class AppLibraryTests: XCTestCase {
  func testAppLibraryCatalogParsingDeduplicatesPrioritizesDockAndFiltersRunningAndSearch() {
    let contents = LauncherContents(
      windows: [
        LauncherWindow(
          id: 101,
          pid: 500,
          title: "收件箱 - Safari",
          appName: "Safari 浏览器",
          appPath: "/Applications/Safari.app",
          width: 1200,
          height: 800
        ),
        LauncherWindow(
          id: 202,
          pid: 501,
          title: "project — zsh",
          appName: "终端",
          appPath: "/System/Applications/Utilities/Terminal.app",
          width: 900,
          height: 600
        ),
      ],
      dock: [
        DockApp(path: "/System/Library/CoreServices/Finder.app", name: "访达", isRunning: true, badge: nil),
        DockApp(path: "/Applications/Safari.app", name: "Safari 浏览器", isRunning: false, badge: "3"),
      ],
      apps: [
        LauncherApp(path: "/Applications/Safari.app", name: "Safari 浏览器", fileName: "Safari"),
        LauncherApp(path: "/System/Applications/Notes.app", name: "备忘录", fileName: "Notes"),
        LauncherApp(path: "/System/Applications/Utilities/Terminal.app", name: "终端", fileName: "Terminal"),
      ],
      notice: nil
    )

    let catalog = AppLibraryCatalog.build(
      from: contents,
      activeWindowID: 202,
      activeAppPath: "/System/Applications/Utilities/Terminal.app",
      showsWindow: true
    )

    XCTAssertEqual(catalog.totalAppCount, 4)
    XCTAssertEqual(catalog.runningAppCount, 3)

    // Dock entries appear first in Dock order and are deduplicated against `apps`.
    XCTAssertEqual(catalog.apps.prefix(2).map(\.name), ["访达", "Safari 浏览器"])
    XCTAssertTrue(catalog.apps[0].isDockPinned)
    XCTAssertEqual(catalog.apps[1].badge, "3")
    // Safari had `isRunning: false` on Dock tile, but owns an open window so `isRunning` must be true.
    XCTAssertTrue(catalog.apps[1].isRunning)
    XCTAssertEqual(catalog.apps.filter { $0.path == "/Applications/Safari.app" }.count, 1)

    // Active session window is lifted to the front of `runningWindows`.
    XCTAssertEqual(catalog.runningWindows.map(\.id), [202, 101])
    XCTAssertTrue(catalog.runningWindows[0].isActiveOnSession)
    XCTAssertFalse(catalog.runningWindows[1].isActiveOnSession)

    // Bilingual search matches English bundle `fileName` ("notes") for localized Chinese app ("备忘录").
    let notesMatches = catalog.filteredApps(query: "notes", runningOnly: false)
    XCTAssertEqual(notesMatches.map(\.path), ["/System/Applications/Notes.app"])

    // Window-title search matches owning app in the wall as well as the top window strip.
    let zshAppMatches = catalog.filteredApps(query: "zsh", runningOnly: true)
    XCTAssertEqual(zshAppMatches.map(\.path), ["/System/Applications/Utilities/Terminal.app"])
    XCTAssertEqual(catalog.filteredWindows(query: "zsh").map(\.id), [202])

    // Running-only filter excludes non-running Notes.
    let runningOnly = catalog.filteredApps(query: "", runningOnly: true)
    XCTAssertEqual(runningOnly.count, 3)
    XCTAssertFalse(runningOnly.contains { $0.path == "/System/Applications/Notes.app" })

    // Responsive columns: 4 on iPhone, 5-6 on iPad.
    XCTAssertEqual(AppLibraryCatalog.columnCount(isRegularWidth: false, containerWidth: 402), 4)
    XCTAssertEqual(AppLibraryCatalog.columnCount(isRegularWidth: true, containerWidth: 680), 5)
    XCTAssertEqual(AppLibraryCatalog.columnCount(isRegularWidth: true, containerWidth: 960), 6)

    // Unified running count summary & filter capsule labels.
    XCTAssertEqual(
      AppLibraryCatalog.runningSummaryText(appCount: 19, windowCount: 53),
      "运行中 · 19 个 App / 53 个窗口"
    )
    XCTAssertEqual(AppLibraryCatalog.runningFilterCapsuleText(runningAppCount: 19), "仅看运行中 19")
    XCTAssertEqual(AppLibraryCatalog.runningFilterCapsuleText(runningAppCount: 0), "仅看运行中")
  }

  func testLauncherIconCacheAsyncDecodeWaiterWakeupAndDiskPersistence() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilIconCache-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let hostKey = "hostkey_abc123"
    let appPath = "/System/Applications/Notes.app"
    let cache = LauncherIconCache(cacheDirectory: tempDir)

    XCTAssertNil(cache.cachedImage(forPath: appPath, hostKey: hostKey))

    // Start awaiting icon arrival BEFORE `storePNG` fires (simulates scrolling grid cell waiting on blob stream).
    let awaitTask = Task {
      await cache.loadOrAwaitImage(forPath: appPath, hostKey: hostKey)
    }
    try await Task.sleep(for: .milliseconds(40))

    let png = makeSolidPNG(color: .systemOrange, side: 96)
    cache.storePNG(png, forPath: appPath, hostKey: hostKey)

    let decoded = await awaitTask.value
    XCTAssertNotNil(decoded)
    XCTAssertNotNil(cache.cachedImage(forPath: appPath, hostKey: hostKey))

    // Flush disk index and verify a fresh cache instance sees `cachedPaths` and decodes from disk without network.
    cache.flushDiskWrites()
    let freshCache = LauncherIconCache(cacheDirectory: tempDir)
    let paths = freshCache.cachedPaths(for: hostKey)
    XCTAssertEqual(paths, [appPath])

    let diskDecoded = await freshCache.loadOrAwaitImage(forPath: appPath, hostKey: hostKey)
    XCTAssertNotNil(diskDecoded)
    XCTAssertNotNil(freshCache.cachedImage(forPath: appPath, hostKey: hostKey))
  }

  @MainActor
  func testLaunchFailureFromHostProducesChineseBannerAndDoesNotIncrementSuccess() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilLaunchFail-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let brokenPath = "/Applications/BrokenHelper.app"
    let launcher = LauncherContents(
      windows: [],
      dock: [DockApp(path: brokenPath, name: "Broken Helper", isRunning: false)],
      apps: [LauncherApp(path: brokenPath, name: "Broken Helper", fileName: "BrokenHelper")],
      notice: nil
    )

    let host = try await MockPinnaceHost(
      pairingCode: "482910",
      password: "secret123",
      videoCodec: .hevc,
      failAppPaths: [brokenPath: "No standard window"],
      customLauncherContents: launcher
    )
    await host.start()

    let clientIdentity = try TransportIdentity.generate()
    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.launchfail.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let iconCache = LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    let session = PinnaceSessionClient(
      identity: clientIdentity,
      trustedStore: trustStore,
      iconCache: iconCache
    )

    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: host.port)],
      expectedHostKey: nil,
      viewportSize: DisplaySize(width: 402, height: 874)
    )
    try await waitUntil(timeout: 5) {
      if case .awaitingCodeEntry = session.state { return true }
      return false
    }
    session.submitPairingCode("482910")
    try await waitUntil(timeout: 5) {
      if case .awaitingPassword = session.state { return true }
      return false
    }
    session.submitPassword("secret123")
    try await waitUntil(timeout: 5) {
      session.state == .streaming && session.controller == .you && session.launcher != nil
    }

    let initialSuccessCount = session.launchSuccessCount
    session.openApp(path: brokenPath, displayName: "坏掉的助手")

    try await waitUntil(timeout: 5) {
      if case .failed = session.launchState { return true }
      return false
    }

    guard case .failed(let targetKey, let displayName, let message) = session.launchState else {
      return XCTFail("Expected .failed launchState")
    }
    XCTAssertEqual(targetKey, brokenPath)
    XCTAssertEqual(displayName, "坏掉的助手")
    XCTAssertTrue(message.contains("坏掉的助手"))
    XCTAssertTrue(message.contains("窗口"))
    XCTAssertEqual(session.lastBannerMessage, message)
    XCTAssertEqual(session.launchSuccessCount, initialSuccessCount)

    session.clearLaunchError()
    XCTAssertEqual(session.launchState, .idle)
    XCTAssertNil(session.lastBannerMessage)

    session.disconnect()
    await host.stop()
  }

  @MainActor
  func testOpenAppWhileDisconnectedFailsWithChineseError() {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilOfflineLaunch-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try! TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.offline.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      iconCache: LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    )

    session.openApp(path: "/System/Applications/Notes.app", displayName: "备忘录")
    guard case .failed(_, _, let message) = session.launchState else {
      return XCTFail("Expected offline launch to set .failed state")
    }
    XCTAssertTrue(message.contains("未连接到 Mac"))
    XCTAssertTrue(message.contains("备忘录"))
    XCTAssertEqual(session.lastBannerMessage, message)
  }

  func testLaunchFailureFormatterProducesChineseMessages() {
    let perm = LaunchFailureFormatter.chineseMessage(rawMessage: "Accessibility permission denied", appName: "终端")
    XCTAssertTrue(perm.contains("终端"))
    XCTAssertTrue(perm.contains("辅助功能"))

    let cjk = LaunchFailureFormatter.chineseMessage(rawMessage: "App 没有可用窗口", appName: "计算器")
    XCTAssertTrue(cjk.contains("计算器"))
    XCTAssertTrue(cjk.contains("App 没有可用窗口"))
  }

  @MainActor
  func testOpenAppClearsStaleActiveWindowAndHighlightsLaunchedAppAfterRefresh() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilOpenActive-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let finderPath = "/System/Library/CoreServices/Finder.app"
    let terminalPath = "/System/Applications/Utilities/Terminal.app"
    let initialLauncher = LauncherContents(
      windows: [
        LauncherWindow(id: 10, pid: 100, title: "videos", appName: "访达", appPath: finderPath, width: 1200, height: 800),
        LauncherWindow(id: 20, pid: 200, title: "zsh", appName: "终端", appPath: terminalPath, width: 900, height: 600),
      ],
      dock: [
        DockApp(path: finderPath, name: "访达", isRunning: true),
        DockApp(path: terminalPath, name: "终端", isRunning: true),
      ],
      apps: [
        LauncherApp(path: finderPath, name: "访达", fileName: "Finder"),
        LauncherApp(path: terminalPath, name: "终端", fileName: "Terminal"),
      ],
      notice: nil
    )

    let host = try await MockPinnaceHost(
      pairingCode: "482910",
      password: "secret123",
      videoCodec: .hevc,
      customLauncherContents: initialLauncher
    )
    await host.start()

    let clientIdentity = try TransportIdentity.generate()
    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.openactive.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: clientIdentity,
      trustedStore: trustStore,
      iconCache: LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    )

    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: host.port)],
      expectedHostKey: nil,
      viewportSize: DisplaySize(width: 402, height: 874)
    )
    try await waitUntil(timeout: 5) {
      if case .awaitingCodeEntry = session.state { return true }
      return false
    }
    session.submitPairingCode("482910")
    try await waitUntil(timeout: 5) {
      if case .awaitingPassword = session.state { return true }
      return false
    }
    session.submitPassword("secret123")
    try await waitUntil(timeout: 5) {
      session.state == .streaming && session.controller == .you && session.launcher != nil
    }

    // First select Finder window (id 10).
    session.showWindow(id: 10, pid: 100, appPath: finderPath, displayName: "访达")
    try await waitUntil(timeout: 5) { session.launchSuccessCount == 1 }
    XCTAssertEqual(session.activeWindow?.id, 10)

    // Now launch Terminal via openApp: stale activeWindow (id 10) must be cleared and launcher marked stale.
    session.openApp(path: terminalPath, displayName: "终端")
    try await waitUntil(timeout: 5) { session.launchSuccessCount == 2 }
    XCTAssertNil(session.activeWindow)
    XCTAssertEqual(session.activeAppPath, terminalPath)
    XCTAssertNil(session.launcherUpdatedAt)

    // Refresh launcher: Terminal's window (id 20) must become active and lead runningWindows.
    session.refreshLauncherIfNeeded(maxAge: 1.0)
    try await waitUntil(timeout: 5) { session.launcherUpdatedAt != nil && session.activeWindow?.id == 20 }

    let catalog = AppLibraryCatalog.build(
      from: session.launcher,
      activeWindowID: session.activeWindow?.id,
      activeAppPath: session.activeAppPath,
      showsWindow: session.showsWindow
    )
    XCTAssertEqual(catalog.runningWindows.first?.id, 20)
    XCTAssertEqual(catalog.runningWindows.first?.isActiveOnSession, true)
    XCTAssertEqual(catalog.runningWindows.last?.isActiveOnSession, false)

    session.disconnect()
    await host.stop()
  }

  @MainActor
  func testLaunchCompletionTriggersOnControllerShowsWindowOrNewWindowEvent() {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilLaunchEvents-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try! TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.launchevents.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      iconCache: LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    )

    // 1. Receiving controller(showsWindow: true) while launching completes launch and increments count
    session.setLaunchPendingForTesting(appPath: "/System/Applications/Notes.app", displayName: "备忘录")
    XCTAssertEqual(session.launchSuccessCount, 0)
    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))
    XCTAssertEqual(session.launchSuccessCount, 1)
    XCTAssertEqual(session.launchState, .idle)

    // 2. Receiving launcher payload containing a newly opened window for pendingLaunchAppPath completes launch
    let terminalPath = "/System/Applications/Utilities/Terminal.app"
    session.setLaunchPendingForTesting(
      appPath: terminalPath,
      displayName: "终端",
      existingWindowIDs: [10],
      showsWindow: true
    )
    let beforeLauncherCount = session.launchSuccessCount
    let updatedLauncher = LauncherContents(
      windows: [
        LauncherWindow(id: 20, pid: 200, title: "zsh", appName: "终端", appPath: terminalPath, width: 900, height: 600),
      ],
      dock: [],
      apps: [],
      notice: nil
    )
    session.handleControlResponseForTesting(.launcher(contents: updatedLauncher))
    XCTAssertEqual(session.launchSuccessCount, beforeLauncherCount + 1)
    XCTAssertEqual(session.activeWindow?.id, 20)
    XCTAssertEqual(session.launchState, .idle)

    // 3. launchFailed must NOT increment launchSuccessCount
    session.setLaunchPendingForTesting(appPath: "/Applications/Fail.app", displayName: "Fail", showsWindow: true)
    let beforeFailCount = session.launchSuccessCount
    session.handleControlResponseForTesting(.launchFailed(message: "No standard window"))
    XCTAssertEqual(session.launchSuccessCount, beforeFailCount)
    if case .failed = session.launchState {
      // expected
    } else {
      XCTFail("Expected .failed state on launchFailed")
    }
  }

  @MainActor
  func testM59CloseWindowRequestPendingStateCloseFailedToastAndLauncherRefresh() throws {
    XCTAssertEqual(WindowClosePendingStyle.pendingScale, 0.98, accuracy: 0.001)
    XCTAssertEqual(WindowClosePendingStyle.pendingOpacity, 0.70, accuracy: 0.001)
    XCTAssertEqual(WindowClosePendingStyle.longPressMinimumDuration, 0.4, accuracy: 0.001)

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM59CloseWin-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m59.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      iconCache: LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    )
    session.setStateForTesting(.streaming, activeHostKey: "host-m59")
    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))

    let calcWin = LauncherWindow(
      id: 777,
      pid: 4321,
      title: "计算器",
      appName: "计算器",
      appPath: "/System/Applications/Calculator.app",
      width: 320,
      height: 480
    )
    let notesWin = LauncherWindow(
      id: 888,
      pid: 5432,
      title: "备忘录",
      appName: "备忘录",
      appPath: "/System/Applications/Notes.app",
      width: 900,
      height: 640
    )
    session.handleControlResponseForTesting(.launcher(contents: LauncherContents(
      windows: [calcWin, notesWin],
      dock: [],
      apps: [],
      notice: nil
    )))

    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { req in
      sentRequests.append(req)
    }

    let calcItem = RunningWindowItem(window: calcWin, isActiveOnSession: true)
    session.closeWindow(calcItem)

    // 1. Sends exact ControlRequest.closeWindow(id: 777, pid: 4321), enters pending state, does NOT locally delete window
    XCTAssertEqual(sentRequests.count, 1)
    if case .closeWindow(let sentID, let sentPID) = sentRequests.first {
      XCTAssertEqual(sentID, 777)
      XCTAssertEqual(sentPID, 4321)
    } else {
      XCTFail("Expected ControlRequest.closeWindow(id: 777, pid: 4321)")
    }
    XCTAssertTrue(session.pendingClosingWindowIDs.contains(777))
    XCTAssertEqual(session.launcher?.windows.map(\.id), [777, 888])

    // 2. Major 5: Correlated close pending — unrelated intermediate .launcher where windows are still open keeps BOTH pending;
    //    closeFailed removes ONLY the corresponding FIFO window ID, keeping the second pending window dimmed.
    let notesItem = RunningWindowItem(window: notesWin, isActiveOnSession: false)
    session.closeWindow(notesItem)
    XCTAssertEqual(session.pendingClosingWindowIDs, [777, 888])

    // Intermediate launcher refresh (e.g. from Dock menu refresh) while both windows are still open must NOT clear pending
    session.handleControlResponseForTesting(.launcher(contents: LauncherContents(
      windows: [calcWin, notesWin],
      dock: [],
      apps: [],
      notice: nil
    )))
    XCTAssertEqual(session.pendingClosingWindowIDs, [777, 888])

    // closeFailed only removes the first in-flight window (777), leaving 888 pending
    session.handleControlResponseForTesting(.closeFailed(message: "应用正在询问是否保存更改"))
    XCTAssertEqual(session.pendingClosingWindowIDs, [888])
    XCTAssertEqual(session.launcher?.windows.map(\.id), [777, 888])
    XCTAssertEqual(session.latestToastEvent?.message, "应用正在询问是否保存更改")

    // Re-closing active window 777: .windowClosed removes 777 specifically while 888 stays pending until launcher confirms
    sentRequests.removeAll()
    session.showWindow(id: 777, pid: 4321, appPath: calcWin.appPath, displayName: "计算器")
    sentRequests.removeAll()
    session.closeActiveWindow()
    if case .closeWindow(let activeID, let activePID) = sentRequests.first {
      XCTAssertEqual(activeID, 777)
      XCTAssertEqual(activePID, 4321)
    } else {
      XCTFail("Expected closeActiveWindow() to emit ControlRequest.closeWindow")
    }
    XCTAssertEqual(session.pendingClosingWindowIDs, [777, 888])

    session.handleControlResponseForTesting(.windowClosed)
    XCTAssertFalse(session.showsWindow)
    XCTAssertTrue(session.hasNoDisplayableWindowAfterClose)
    XCTAssertEqual(session.pendingClosingWindowIDs, [888])

    // Host reuses window ID 888 for a brand-new process PID (9999 != 5432) -> stale pending cleared immediately
    let reusedIDWin = LauncherWindow(
      id: 888,
      pid: 9999,
      title: "新进程窗口",
      appName: "终端",
      appPath: "/System/Applications/Utilities/Terminal.app",
      width: 800,
      height: 600
    )
    session.handleControlResponseForTesting(.launcher(contents: LauncherContents(
      windows: [reusedIDWin],
      dock: [],
      apps: [],
      notice: nil
    )))
    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty)

    // And normal secondary confirmation on disappearance in .launcher clears pending cleanly
    session.closeWindow(RunningWindowItem(window: reusedIDWin, isActiveOnSession: false))
    XCTAssertEqual(session.pendingClosingWindowIDs, [888])
    session.handleControlResponseForTesting(.launcher(contents: LauncherContents(
      windows: [],
      dock: [],
      apps: [],
      notice: nil
    )))
    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty)

    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))
    XCTAssertFalse(session.hasNoDisplayableWindowAfterClose)
  }

  @MainActor
  func testM510DockMenuFetchMultiLevelTreePressPathFailureAndTimeoutToast() async throws {
    XCTAssertEqual(DockIconMenuInteractionStyle.longPressMinimumDuration, 0.4, accuracy: 0.001)
    XCTAssertEqual(DockIconMenuInteractionStyle.waitingIconScale, 1.04, accuracy: 0.001)

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM510DockMenu-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m510.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      iconCache: LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons"))
    )
    session.setStateForTesting(.streaming, activeHostKey: "host-m510")

    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { req in
      sentRequests.append(req)
    }

    let finderPath = "/System/Library/CoreServices/Finder.app"

    // 1. fetchDockMenu(path:) sends exact ControlRequest.fetchDockMenu(path:) and enters waiting state
    session.fetchDockMenu(path: finderPath)
    XCTAssertEqual(session.loadingDockMenuPath, finderPath)
    XCTAssertNil(session.activeDockMenuItems)
    if case .fetchDockMenu(let requestedPath) = sentRequests.first {
      XCTAssertEqual(requestedPath, finderPath)
    } else {
      XCTFail("Expected ControlRequest.fetchDockMenu(path: \(finderPath))")
    }

    // 2. Multi-level MenuItem tree (>= 2 submenu levels, separator inline groups, disabled item)
    let dockTree: [MenuItem] = [
      MenuItem(title: "新建访达窗口", isEnabled: true),
      MenuItem(title: "新建智能文件夹", isEnabled: false),
      MenuItem(title: "", isEnabled: false), // separator at index 2
      MenuItem(
        title: "选项",
        isEnabled: true,
        submenu: [
          MenuItem(title: "在程序坞中保留", isEnabled: true, mark: "✓"),
          MenuItem(
            title: "分配给",
            isEnabled: true,
            submenu: [
              MenuItem(title: "所有桌面", isEnabled: true),
              MenuItem(title: "", isEnabled: false), // separator at nested index 1
              MenuItem(title: "这个桌面", isEnabled: true, mark: "✓"),
            ]
          ),
        ]
      ),
      MenuItem(title: "显示所有窗口", isEnabled: true),
    ]

    // Submenu nesting depth is 3 (root -> 选项 [level 1] -> 分配给 [level 2]) -> >= 2 submenu layers
    XCTAssertEqual(DockMenuNavigationState.maxTreeDepth(of: dockTree), 3)
    let rootGroups = DockMenuNavigationState.inlineGroups(from: dockTree)
    XCTAssertEqual(rootGroups.count, 2)
    XCTAssertEqual(rootGroups[0].map(\.index), [0, 1])
    XCTAssertEqual(rootGroups[1].map(\.index), [3, 4])

    session.handleControlResponseForTesting(.dockMenu(path: finderPath, items: dockTree))
    XCTAssertNil(session.loadingDockMenuPath)
    XCTAssertEqual(session.activeDockMenuPath, finderPath)
    XCTAssertEqual(session.activeDockMenuItems?.count, 5)

    // Drill 2 submenu layers: 选项 (index 3) -> 分配给 (index 1) -> 这个桌面 (index 2) => path [3, 1, 2]
    var nav = DockMenuNavigationState()
    XCTAssertTrue(nav.isAtRoot)
    nav.pushSubmenu(index: 3)
    XCTAssertEqual(nav.depth, 1)
    XCTAssertEqual(nav.currentHeaderTitle(appName: "访达", in: dockTree), "选项")
    nav.pushSubmenu(index: 1)
    XCTAssertEqual(nav.depth, 2)
    XCTAssertEqual(nav.currentHeaderTitle(appName: "访达", in: dockTree), "分配给")
    XCTAssertEqual(nav.currentItems(in: dockTree).count, 3)

    let targetPath = nav.fullPressPath(itemIndex: 2)
    XCTAssertEqual(targetPath, [3, 1, 2])

    // 3. pressDockMenuItem sends exact path array [3, 1, 2], closes Dock menu, and triggers fetchLauncher refresh
    sentRequests.removeAll()
    session.pressDockMenuItem(path: finderPath, item: targetPath)
    XCTAssertNil(session.activeDockMenuPath)
    XCTAssertNil(session.activeDockMenuItems)
    let pressed = sentRequests.first {
      if case .pressDockMenuItem = $0 { return true }
      return false
    }
    if case .pressDockMenuItem(let sentAppPath, let sentItemPath) = pressed {
      XCTAssertEqual(sentAppPath, finderPath)
      XCTAssertEqual(sentItemPath, [3, 1, 2])
    } else {
      XCTFail("Expected ControlRequest.pressDockMenuItem(path:item:)")
    }
    XCTAssertTrue(sentRequests.contains {
      if case .fetchLauncher = $0 { return true }
      return false
    })

    // 4. menuFailed / empty dockMenu / 2s timeout must NEVER open an empty menu and must emit toast "这个 App 没有 Dock 菜单"
    let noMenuApp = "/Applications/DummyNoDockMenu.app"
    session.fetchDockMenu(path: noMenuApp)
    session.handleControlResponseForTesting(.menuFailed(message: "no dock menu"))
    XCTAssertNil(session.loadingDockMenuPath)
    XCTAssertNil(session.activeDockMenuPath)
    XCTAssertNil(session.activeDockMenuItems)
    XCTAssertNil(session.menuError)
    XCTAssertEqual(session.latestToastEvent?.message, "这个 App 没有 Dock 菜单")

    // Empty items array also degrades to toast instead of showing empty menu
    session.fetchDockMenu(path: noMenuApp)
    session.handleControlResponseForTesting(.dockMenu(path: noMenuApp, items: []))
    XCTAssertNil(session.activeDockMenuPath)
    XCTAssertNil(session.activeDockMenuItems)
    XCTAssertEqual(session.latestToastEvent?.message, "这个 App 没有 Dock 菜单")

    // Timeout fallback (using fast 80ms timeout in test) also clears waiting state and shows toast
    session.fetchDockMenu(path: noMenuApp, timeout: .milliseconds(80))
    XCTAssertEqual(session.loadingDockMenuPath, noMenuApp)
    try await Task.sleep(for: .milliseconds(140))
    XCTAssertNil(session.loadingDockMenuPath)
    XCTAssertNil(session.activeDockMenuPath)
    XCTAssertEqual(session.latestToastEvent?.message, "这个 App 没有 Dock 菜单")

    // Blocker 2: A late .dockMenu reply arriving AFTER timeout OR AFTER dismissDockMenu() must be strictly dropped
    session.handleControlResponseForTesting(.dockMenu(path: noMenuApp, items: dockTree))
    XCTAssertNil(session.activeDockMenuPath)
    XCTAssertNil(session.activeDockMenuItems)

    session.fetchDockMenu(path: finderPath, timeout: .seconds(5))
    XCTAssertEqual(session.loadingDockMenuPath, finderPath)
    session.dismissDockMenu()
    session.handleControlResponseForTesting(.dockMenu(path: finderPath, items: dockTree))
    XCTAssertNil(session.activeDockMenuPath)
    XCTAssertNil(session.activeDockMenuItems)
  }

  private func makeSolidPNG(color: UIColor, side: CGFloat) -> Data {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
    return renderer.pngData { ctx in
      color.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
    }
  }

  @MainActor
  private func waitUntil(timeout seconds: Double, condition: @escaping () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTFail("Timed out waiting for condition after \(seconds)s")
  }
}
