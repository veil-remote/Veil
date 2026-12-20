import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

/// Covers the long-press window close loop: the request that goes on the wire, the pending-close
/// bookkeeping, the authoritative window list and running-window count the drawer reads, and the
/// reconciliation that keeps a card from silently staying dimmed when the host disagrees.
@MainActor
final class M6WindowCloseTests: XCTestCase {
  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM6Close-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    super.tearDown()
  }

  private func makeStreamingSession(
    onRequest: @escaping (ControlRequest) -> Void = { _ in }
  ) throws -> PinnaceSessionClient {
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m6close.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.onControlRequestSentForTesting = onRequest
    session.setStateForTesting(.streaming, activeHostKey: "mac-close")
    return session
  }

  private func window(id: UInt32, pid: Int32 = 4242, title: String? = nil, app: String = "Preview") -> LauncherWindow {
    LauncherWindow(
      id: id,
      pid: pid,
      title: title ?? "窗口 \(id)",
      appName: app,
      appPath: "/System/Applications/\(app).app",
      width: 1440,
      height: 900
    )
  }

  private func feed(_ session: PinnaceSessionClient, windows: [LauncherWindow]) {
    session.handleControlResponseForTesting(
      .launcher(
        contents: LauncherContents(windows: windows, dock: [], apps: [], notice: nil)
      )
    )
  }

  private func item(_ window: LauncherWindow, active: Bool = false) -> RunningWindowItem {
    RunningWindowItem(window: window, isActiveOnSession: active)
  }

  // MARK: - Request

  func testCloseWindowSendsProtocolRequestAndMarksTheCardPending() throws {
    var sent: [ControlRequest] = []
    let session = try makeStreamingSession { sent.append($0) }
    let target = window(id: 7)
    feed(session, windows: [target, window(id: 8)])

    session.closeWindow(item(target))

    XCTAssertTrue(session.pendingClosingWindowIDs.contains(7))
    XCTAssertEqual(session.pendingClosingWindows[7]?.pid, 4242)
    guard let request = sent.last else { return XCTFail("no control request sent") }
    guard case .closeWindow(let id, let pid) = request else {
      return XCTFail("expected closeWindow, got \(request)")
    }
    XCTAssertEqual(id, 7)
    XCTAssertEqual(pid, 4242)
  }

  func testClosingTheWindowOnTheDisplayIsTrackedThroughWindowClosed() throws {
    let session = try makeStreamingSession()
    let target = window(id: 11)
    feed(session, windows: [target])
    session.handleControlResponseForTesting(.launched)
    feed(session, windows: [target])
    XCTAssertEqual(session.activeWindow?.id, 11)

    session.closeWindow(item(target, active: true))
    XCTAssertTrue(session.pendingClosingWindowIDs.contains(11))

    // The host reports the window on the display closing: the card, the count and the curtain all follow.
    session.handleControlResponseForTesting(.windowClosed)

    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty)
    XCTAssertNil(session.activeWindow)
    XCTAssertFalse(session.showsWindow)
    XCTAssertTrue(session.hasNoDisplayableWindowAfterClose)
  }

  // MARK: - Authoritative list + count

  func testLauncherResponseDropsTheClosedWindowAndUpdatesTheRunningCount() throws {
    let session = try makeStreamingSession()
    let first = window(id: 21)
    let second = window(id: 22)
    feed(session, windows: [first, second])
    XCTAssertEqual(session.launcher?.windows.count, 2)

    session.closeWindow(item(first))
    feed(session, windows: [second])

    XCTAssertEqual(session.launcher?.windows.count, 1, "the drawer's window count must follow the host")
    XCTAssertEqual(session.launcher?.windows.first?.id, 22)
    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty, "a confirmed close must not stay pending")
  }

  func testLauncherStillListingTheWindowKeepsItPendingWithoutAFalseConfirmation() throws {
    let session = try makeStreamingSession()
    let target = window(id: 31)
    feed(session, windows: [target])

    session.closeWindow(item(target))
    feed(session, windows: [target])

    XCTAssertTrue(session.pendingClosingWindowIDs.contains(31))
    XCTAssertNil(session.latestToastEvent, "a still-pending close is not an error yet")
  }

  func testReusedWindowIDWithADifferentPidClearsTheStalePendingRecord() throws {
    let session = try makeStreamingSession()
    let target = window(id: 41, pid: 900)
    feed(session, windows: [target])

    session.closeWindow(item(target))
    feed(session, windows: [window(id: 41, pid: 901)])

    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty)
    XCTAssertEqual(session.launcher?.windows.first?.pid, 901)
  }

  // MARK: - Failure paths

  func testCloseFailedClearsPendingToastsAndResynchronisesTheList() throws {
    var sent: [ControlRequest] = []
    let session = try makeStreamingSession { sent.append($0) }
    let target = window(id: 51)
    feed(session, windows: [target])
    session.closeWindow(item(target))
    sent.removeAll()

    session.handleControlResponseForTesting(.closeFailed(message: "App 没有关闭这个窗口"))

    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty)
    XCTAssertEqual(session.latestToastEvent?.message, "App 没有关闭这个窗口")
    XCTAssertEqual(session.latestToastEvent?.systemImage, "exclamationmark.triangle")
    XCTAssertTrue(
      sent.contains { if case .fetchLauncher = $0 { return true } else { return false } },
      "a failed close must re-read the host's window list instead of trusting stale state"
    )
  }

  func testCloseVerificationFetchesTheListWhenTheHostSaysNothing() async throws {
    var sent: [ControlRequest] = []
    let session = try makeStreamingSession { sent.append($0) }
    let target = window(id: 61)
    feed(session, windows: [target])
    sent.removeAll()

    session.closeWindow(item(target))
    XCTAssertFalse(
      sent.contains { if case .fetchLauncher = $0 { return true } else { return false } },
      "the verification must not fire before the host has had a chance to reply"
    )

    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline,
          !sent.contains(where: { if case .fetchLauncher = $0 { return true } else { return false } })
    {
      try await Task.sleep(for: .milliseconds(50))
    }

    XCTAssertTrue(
      sent.contains { if case .fetchLauncher = $0 { return true } else { return false } },
      "an unanswered close must be verified against the host's list"
    )
    XCTAssertTrue(session.pendingClosingWindowIDs.contains(61))
  }

  func testVerificationResponseThatStillListsTheWindowUnsticksTheCardAndExplains() async throws {
    let session = try makeStreamingSession()
    let target = window(id: 71, app: "TextEdit")
    feed(session, windows: [target])
    session.closeWindow(item(target))

    // Let the verification fetch fire, then answer it with a list that still holds the window.
    try await Task.sleep(for: .milliseconds(1_600))
    feed(session, windows: [target])

    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty, "the card must not stay dimmed forever")
    XCTAssertEqual(session.launcher?.windows.count, 1)
    XCTAssertNotNil(session.latestToastEvent)
    XCTAssertTrue(session.latestToastEvent?.message.contains("TextEdit") == true)
  }

  func testExpiredPendingCloseIsClearedWithANoticeInsteadOfSilence() throws {
    let session = try makeStreamingSession()
    let target = window(id: 81)
    feed(session, windows: [target])

    let longAgo = ContinuousClock.now - (PinnaceSessionClient.pendingWindowCloseTTL + .seconds(1))
    session.closeWindow(item(target), requestedAt: longAgo)

    feed(session, windows: [target])

    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty)
    XCTAssertEqual(session.latestToastEvent?.systemImage, "questionmark.circle")
  }

  func testDisconnectClearsEveryPendingClose() throws {
    let session = try makeStreamingSession()
    let target = window(id: 91)
    feed(session, windows: [target])
    session.closeWindow(item(target))
    XCTAssertFalse(session.pendingClosingWindowIDs.isEmpty)

    session.disconnect()

    XCTAssertTrue(session.pendingClosingWindowIDs.isEmpty)
    XCTAssertNil(session.launcher)
  }

  // MARK: - UI affordance

  func testLongPressCloseStyleMatchesTheAcceptedPendingLook() {
    // The drawer dims a closing card and the same constants drive the tests around the long press.
    XCTAssertEqual(WindowClosePendingStyle.pendingScale, 0.98)
    XCTAssertEqual(WindowClosePendingStyle.pendingOpacity, 0.70)
    XCTAssertGreaterThan(WindowClosePendingStyle.longPressMinimumDuration, 0)
  }

  func testWindowTileKeepsTheCloseContextMenuWithoutASecondLongPressGesture() throws {
    // Regression guard: a competing `LongPressGesture` on the same view stole the press that the
    // context menu (the close affordance) needs, so a long press never offered 关闭窗口.
    let source = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/Views/AppLibrarySheetView.swift"),
      encoding: .utf8
    )
    let tileBody = try XCTUnwrap(source.range(of: "struct WindowThumbnailTileView"))
    let tail = source[tileBody.lowerBound...]
    let end = try XCTUnwrap(tail.range(of: "private struct ReflowableStickyWindowGroupCard"))
    let tileSource = tail[..<end.lowerBound]
    XCTAssertTrue(tileSource.contains(".contextMenu"))
    XCTAssertTrue(tileSource.contains("Label(\"关闭窗口\""))
    XCTAssertFalse(
      tileSource.contains("simultaneousGesture"),
      "the tile must not register a second long press next to its context menu"
    )
  }
}

// MARK: - Item 117 Real-Time Launcher Sync Tests

private final class MockSyncConnection: PinnaceConnectionProtocol, @unchecked Sendable {
  private let lock = NSLock()
  private let _peerKey: String
  private var inboundQueue: [TransportFrame]
  private var recvWaiters: [CheckedContinuation<TransportFrame, Error>] = []
  private var _closed = false

  init(peerKey: String, initialFrames: [TransportFrame] = []) {
    self._peerKey = peerKey
    self.inboundQueue = initialFrames
  }

  func carrier() -> TransportCarrier { .quic }
  func rttMs() -> UInt32 { 10 }
  func peerKey() -> String { _peerKey }
  func peerIp() -> String { "192.168.1.99" }
  func pathKind() -> TransportPathKind { .lan }
  func admit() {}
  func enterSession() {}

  func pushInbound(_ frame: TransportFrame) {
    let waiter: CheckedContinuation<TransportFrame, Error>? = lock.withLock {
      guard !_closed else { return nil }
      if !recvWaiters.isEmpty {
        return recvWaiters.removeFirst()
      }
      inboundQueue.append(frame)
      return nil
    }
    waiter?.resume(returning: frame)
  }

  func send(frame: TransportFrame) async throws {
    if lock.withLock({ _closed }) {
      throw TransportError.closed
    }
  }

  func recv() async throws -> TransportFrame {
    try await withCheckedThrowingContinuation { continuation in
      lock.lock()
      if !inboundQueue.isEmpty {
        let next = inboundQueue.removeFirst()
        lock.unlock()
        continuation.resume(returning: next)
        return
      }
      if _closed {
        lock.unlock()
        continuation.resume(throwing: TransportError.closed)
        return
      }
      recvWaiters.append(continuation)
      lock.unlock()
    }
  }

  func close() {
    let waiters: [CheckedContinuation<TransportFrame, Error>] = lock.withLock {
      guard !_closed else { return [] }
      _closed = true
      let pending = recvWaiters
      recvWaiters.removeAll()
      return pending
    }
    for waiter in waiters {
      waiter.resume(throwing: TransportError.closed)
    }
  }
}

private final class MockSyncTransport: PinnaceTransportProtocol, @unchecked Sendable {
  let connection: MockSyncConnection

  init(connection: MockSyncConnection) {
    self.connection = connection
  }

  func connect(
    identity: TransportIdentity,
    host: String,
    port: UInt16,
    hostKey: String?
  ) async throws -> any PinnaceConnectionProtocol {
    connection
  }
}

@MainActor
final class LauncherRealtimeSyncTests: XCTestCase {
  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilItem117Sync-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    super.tearDown()
  }

  private func makeSession(
    transport: (any PinnaceTransportProtocol)? = nil,
    onRequest: @escaping (ControlRequest) -> Void = { _ in }
  ) throws -> PinnaceSessionClient {
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.item117.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let iconCache = LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("icons-\(UUID().uuidString)"))
    let session = if let transport {
      PinnaceSessionClient(
        identity: identity,
        trustedStore: store,
        transport: transport,
        iconCache: iconCache,
        observeClipboardLifecycleNotifications: false
      )
    } else {
      PinnaceSessionClient(
        identity: identity,
        trustedStore: store,
        iconCache: iconCache,
        observeClipboardLifecycleNotifications: false
      )
    }
    session.onControlRequestSentForTesting = onRequest
    return session
  }

  private func makeWindow(
    id: UInt32,
    pid: Int32,
    appName: String,
    appPath: String,
    title: String? = nil
  ) -> LauncherWindow {
    LauncherWindow(
      id: id,
      pid: pid,
      title: title ?? "\(appName) \(id)",
      appName: appName,
      appPath: appPath,
      width: 1280,
      height: 800
    )
  }

  private func makeLauncher(
    windows: [LauncherWindow],
    dock: [DockApp],
    apps: [LauncherApp] = []
  ) -> LauncherContents {
    LauncherContents(windows: windows, dock: dock, apps: apps, notice: nil)
  }

  private func waitUntil(timeout seconds: Double = 2.0, _ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    XCTFail("Timed out waiting for condition after \(seconds)s")
  }

  private func countFetchLauncher(_ requests: [ControlRequest]) -> Int {
    requests.reduce(0) { count, req in
      if case .fetchLauncher = req { return count + 1 }
      return count
    }
  }

  private func makeTinyJPEG() -> Data {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
    return renderer.jpegData(withCompressionQuality: 0.7) { ctx in
      UIColor.systemBlue.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }
  }

  // 1. Unsolicited Host push over real receive loop removes exited app window, Dock dot, and stale thumbnails.
  func testUnsolicitedHostLauncherPushImmediatelyRemovesExitedAppWindowAndDockRunningDot() async throws {
    let safariPath = "/Applications/Safari.app"
    let safariWin = makeWindow(id: 101, pid: 500, appName: "Safari", appPath: safariPath)
    let hello = ControlResponse.hello(host: HostInfo(
      computerName: "Sync Mac",
      platform: .macos,
      features: HostFeature.baselineV1 + [.fullDesktop],
      controller: nil,
      locked: nil
    ))
    let ready = ControlResponse.sessionReady(
      display: DisplaySize(width: 1280, height: 800),
      videoCodec: .hevc,
      audioCodec: .aacELD
    )
    let conn = MockSyncConnection(
      peerKey: "sync-host-key",
      initialFrames: [
        TransportFrame(channel: .control, payload: try RelayFrame.controlPayload(hello)),
        TransportFrame(channel: .control, payload: try RelayFrame.controlPayload(ready)),
        TransportFrame(channel: .control, payload: try RelayFrame.controlPayload(ControlResponse.controller(.you, showsWindow: false))),
      ]
    )
    var sentRequests: [ControlRequest] = []
    let session = try makeSession(transport: MockSyncTransport(connection: conn)) { req in
      sentRequests.append(req)
    }
    defer { session.disconnect() }

    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: 8443)],
      expectedHostKey: "sync-host-key",
      viewportSize: DisplaySize(width: 402, height: 874)
    )
    try await waitUntil { session.state == .streaming }

    let initialContents = makeLauncher(
      windows: [safariWin],
      dock: [DockApp(path: safariPath, name: "Safari", isRunning: true)],
      apps: [LauncherApp(path: safariPath, name: "Safari", fileName: "Safari")]
    )
    conn.pushInbound(TransportFrame(
      channel: .control,
      payload: try RelayFrame.controlPayload(ControlResponse.launcher(contents: initialContents))
    ))
    let thumbJPEG = makeTinyJPEG()
    conn.pushInbound(TransportFrame(
      channel: .blob,
      payload: Blob.windowThumbnail(id: 101, jpeg: thumbJPEG).encode()
    ))
    try await waitUntil {
      session.launcher?.windows.map(\.id) == [101] && session.windowThumbnails[101] != nil
    }

    let revisionBeforePush = session.launcherRevision
    sentRequests.removeAll()

    // Push an unsolicited .launcher frame with NO client fetchLauncher() call.
    let updatedContents = makeLauncher(
      windows: [],
      dock: [DockApp(path: safariPath, name: "Safari", isRunning: false)],
      apps: [LauncherApp(path: safariPath, name: "Safari", fileName: "Safari")]
    )
    conn.pushInbound(TransportFrame(
      channel: .control,
      payload: try RelayFrame.controlPayload(ControlResponse.launcher(contents: updatedContents))
    ))
    try await waitUntil { session.launcherRevision > revisionBeforePush }

    XCTAssertEqual(countFetchLauncher(sentRequests), 0, "unsolicited push must apply without requiring a client pull")
    XCTAssertEqual(session.launcher?.windows ?? [], [])
    XCTAssertNil(session.windowThumbnails[101], "closed window thumbnail must be pruned on launcher update")
    let catalog = AppLibraryCatalog.build(from: session.launcher, activeWindowID: nil, activeAppPath: nil, showsWindow: false)
    XCTAssertEqual(catalog.dockApps.first?.isRunning, false)
    XCTAssertEqual(catalog.apps.first(where: { $0.path == safariPath })?.isRunning, false)

    // A late thumbnail blob for the already-removed window must NOT repopulate windowThumbnails.
    conn.pushInbound(TransportFrame(
      channel: .blob,
      payload: Blob.windowThumbnail(id: 101, jpeg: thumbJPEG).encode()
    ))
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertNil(session.windowThumbnails[101])
  }

  // 2. A stale-epoch .launcher response must never roll back newer launcher state.
  func testStaleEpochLauncherDoesNotRollBackNewerLauncherState() throws {
    let safariPath = "/Applications/Safari.app"
    let safariWin = makeWindow(id: 201, pid: 600, appName: "Safari", appPath: safariPath)
    let session = try makeSession()
    session.setStateForTesting(.streaming, activeHostKey: "epoch-host")
    let oldEpoch = session.sessionEpochForTesting

    session.disconnect()
    session.setStateForTesting(.streaming, activeHostKey: "epoch-host")
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(
      windows: [],
      dock: [DockApp(path: safariPath, name: "Safari", isRunning: false)]
    )))
    let revisionAfterLive = session.launcherRevision

    session.handleControlResponseWithEpochForTesting(
      .launcher(contents: makeLauncher(
        windows: [safariWin],
        dock: [DockApp(path: safariPath, name: "Safari", isRunning: true)]
      )),
      epoch: oldEpoch
    )

    XCTAssertEqual(session.launcherRevision, revisionAfterLive)
    XCTAssertEqual(session.launcher?.windows, [])
    XCTAssertEqual(session.launcher?.dock.first?.isRunning, false)
  }

  // 3. Dock Quit triggers bounded reconciliation, suppresses misleading opening HUD, and stops early on disappearance.
  func testDockQuitTriggersBoundedReconciliationAndStopsEarlyWhenTargetDisappears() async throws {
    let notesPath = "/System/Applications/Notes.app"
    let notesWin = makeWindow(id: 301, pid: 700, appName: "备忘录", appPath: notesPath)
    var sentRequests: [ControlRequest] = []
    let session = try makeSession { sentRequests.append($0) }
    defer { session.disconnect() }

    session.setStateForTesting(.streaming, activeHostKey: "dock-quit-host")
    session.dockActionReconcileOffsets = [.milliseconds(30), .milliseconds(90), .milliseconds(170)]
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(
      windows: [notesWin],
      dock: [DockApp(path: notesPath, name: "备忘录", isRunning: true)]
    )))
    sentRequests.removeAll()

    session.pressDockMenuItem(path: notesPath, item: [5], itemTitle: "退出")

    XCTAssertTrue(sentRequests.contains {
      if case .pressDockMenuItem(let path, let item) = $0 { return path == notesPath && item == [5] }
      return false
    })
    XCTAssertEqual(session.menuActionLoadingPhase, .hidden, "Quit action must not show '正在打开…' HUD")
    XCTAssertTrue(session.isDockActionReconciliationActive)
    XCTAssertEqual(session.launcher?.windows.map(\.id), [301], "must not optimistically delete unconfirmed window")

    // Wait for first bounded probe (~30ms).
    try await waitUntil { countFetchLauncher(sentRequests) >= 2 }
    // Host confirms the app has exited.
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(
      windows: [],
      dock: [DockApp(path: notesPath, name: "备忘录", isRunning: false)]
    )))

    XCTAssertFalse(session.isDockActionReconciliationActive, "reconciliation must stop early once target disappears")
    let countAfterDisappear = countFetchLauncher(sentRequests)
    try await Task.sleep(for: .milliseconds(220))
    XCTAssertEqual(countFetchLauncher(sentRequests), countAfterDisappear, "no further probes after early cancellation")
  }

  // 4. Unsaved-document dialog blocking quit keeps the window and finishes bounded cycle cleanly.
  func testDockQuitRetainsWindowWhenUnsavedDialogBlocksExitAndCompletesBoundedCycle() async throws {
    let textEditPath = "/System/Applications/TextEdit.app"
    let textEditWin = makeWindow(id: 401, pid: 800, appName: "文本编辑", appPath: textEditPath)
    var sentRequests: [ControlRequest] = []
    let session = try makeSession { sentRequests.append($0) }
    defer { session.disconnect() }

    session.setStateForTesting(.streaming, activeHostKey: "dock-block-host")
    session.dockActionReconcileOffsets = [.milliseconds(25), .milliseconds(60), .milliseconds(100)]
    let stillOpen = makeLauncher(
      windows: [textEditWin],
      dock: [DockApp(path: textEditPath, name: "文本编辑", isRunning: true)]
    )
    session.handleControlResponseForTesting(.launcher(contents: stillOpen))
    sentRequests.removeAll()

    session.pressDockMenuItem(path: textEditPath, item: [4], itemTitle: "Quit")
    XCTAssertTrue(session.isDockActionReconciliationActive)

    for _ in 0..<3 {
      try await Task.sleep(for: .milliseconds(35))
      session.handleControlResponseForTesting(.launcher(contents: stillOpen))
    }
    try await waitUntil { !session.isDockActionReconciliationActive }

    XCTAssertEqual(session.launcher?.windows.map(\.id), [401], "unsaved app window must stay visible")
    XCTAssertEqual(session.launcher?.dock.first?.isRunning, true)
    // Immediate fetch (1) + 3 bounded probes (3) = 4.
    XCTAssertEqual(countFetchLauncher(sentRequests), 4)
  }

  // 5. Disconnect immediately cancels any active Dock reconciliation task.
  func testDockQuitReconciliationCancelsOnDisconnect() async throws {
    let path = "/Applications/ElectronApp.app"
    let win = makeWindow(id: 501, pid: 900, appName: "ElectronApp", appPath: path)
    var sentRequests: [ControlRequest] = []
    let session = try makeSession { sentRequests.append($0) }

    session.setStateForTesting(.streaming, activeHostKey: "dock-disc-host")
    session.dockActionReconcileOffsets = [.milliseconds(40), .milliseconds(100), .milliseconds(160)]
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(
      windows: [win],
      dock: [DockApp(path: path, name: "ElectronApp", isRunning: true)]
    )))
    sentRequests.removeAll()

    session.pressDockMenuItem(path: path, item: [3], itemTitle: "退出 ElectronApp")
    XCTAssertTrue(session.isDockActionReconciliationActive)

    session.disconnect()
    XCTAssertFalse(session.isDockActionReconciliationActive)
    let countAfterDisconnect = countFetchLauncher(sentRequests)
    try await Task.sleep(for: .milliseconds(220))
    XCTAssertEqual(countFetchLauncher(sentRequests), countAfterDisconnect)
  }

  // 6. App Library open-state calibration polls on silence, backs off on Host pushes, and cancels on close/bg/lock/disconnect.
  func testAppLibraryCalibrationLoopFetchesOnSilenceBacksOffOnHostPushAndCancelsOnCloseBackgroundDisconnect() async throws {
    var sentRequests: [ControlRequest] = []
    let session = try makeSession { sentRequests.append($0) }
    defer { session.disconnect() }

    session.appLibraryCalibrationInterval = .milliseconds(80)
    session.setStateForTesting(.streaming, activeHostKey: "calib-host")
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(windows: [], dock: [])))
    sentRequests.removeAll()

    // (a) Visible & streaming with silence -> periodic calibration fetch fires.
    session.setAppForegroundActive(true)
    session.setAppLibraryVisible(true)
    XCTAssertTrue(session.isAppLibraryCalibrationActive)
    try await waitUntil { countFetchLauncher(sentRequests) >= 1 }

    // (b) Host pushes every 40ms -> smart backoff prevents redundant polls.
    sentRequests.removeAll()
    for _ in 0..<5 {
      session.handleControlResponseForTesting(.launcher(contents: makeLauncher(windows: [], dock: [])))
      try await Task.sleep(for: .milliseconds(40))
    }
    XCTAssertEqual(countFetchLauncher(sentRequests), 0, "active Host pushes must reset calibration timer")

    // (c1) Closing App Library cancels loop immediately.
    session.setAppLibraryVisible(false)
    XCTAssertFalse(session.isAppLibraryCalibrationActive)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(countFetchLauncher(sentRequests), 0)

    // (c2) Entering background cancels loop immediately.
    session.setAppLibraryVisible(true)
    XCTAssertTrue(session.isAppLibraryCalibrationActive)
    session.setAppForegroundActive(false)
    XCTAssertFalse(session.isAppLibraryCalibrationActive)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(countFetchLauncher(sentRequests), 0)

    // (c3) Screen lock cancels loop immediately.
    session.setAppForegroundActive(true)
    XCTAssertTrue(session.isAppLibraryCalibrationActive)
    session.handleControlResponseForTesting(.screenLocked(user: MacUser(name: "Test", picture: nil, computerName: "Mac")))
    XCTAssertFalse(session.isAppLibraryCalibrationActive)
    session.handleControlResponseForTesting(.screenUnlocked)
    XCTAssertTrue(session.isAppLibraryCalibrationActive)

    // (c4) Disconnect cancels loop immediately.
    session.disconnect()
    XCTAssertFalse(session.isAppLibraryCalibrationActive)
    let countAfterDisconnect = countFetchLauncher(sentRequests)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(countFetchLauncher(sentRequests), countAfterDisconnect)
  }

  // 7. Vanished activeWindow clears stale active state in singleApp mode without hijacking another window,
  //    while fullDesktop mode stays intact.
  func testVanishedActiveWindowClearsStaleActiveStateInSingleAppModeButPreservesFullDesktop() throws {
    let safariPath = "/Applications/Safari.app"
    let notesPath = "/System/Applications/Notes.app"
    let safariWin = makeWindow(id: 101, pid: 500, appName: "Safari", appPath: safariPath)
    let notesWin = makeWindow(id: 202, pid: 600, appName: "备忘录", appPath: notesPath)
    let session = try makeSession()
    session.setStateForTesting(.streaming, activeHostKey: "vanish-host")
    session.handleControlResponseForTesting(.controller(.you, showsWindow: false))
    session.setHostInfoForTesting(HostInfo(
      computerName: "My Studio",
      platform: .macos,
      features: HostFeature.baselineV1 + [.fullDesktop],
      controller: nil,
      locked: nil
    ))
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(
      windows: [safariWin, notesWin],
      dock: [
        DockApp(path: safariPath, name: "Safari", isRunning: true),
        DockApp(path: notesPath, name: "备忘录", isRunning: true),
      ]
    )))
    session.showWindow(id: 101, pid: 500, appPath: safariPath, displayName: "Safari")
    session.handleControlResponseForTesting(.launched)
    session.handleControlResponseForTesting(.menuBar(MenuBar(pid: 500, appName: "Safari", titles: ["Apple", "Safari"])))
    session.handleControlResponseForTesting(.touchBar(pid: 500, items: [.buttons([TouchBarButton(path: [0], title: "New", isEnabled: true)])]))
    XCTAssertEqual(session.activeWindow?.id, 101)
    XCTAssertTrue(session.showsWindow)

    // Feed updated launcher where Safari (101) vanished but Notes (202) remains open.
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(
      windows: [notesWin],
      dock: [
        DockApp(path: safariPath, name: "Safari", isRunning: false),
        DockApp(path: notesPath, name: "备忘录", isRunning: true),
      ]
    )))

    XCTAssertNil(session.activeWindow)
    XCTAssertFalse(session.showsWindow)
    XCTAssertNil(session.activeAppPath)
    XCTAssertNil(session.menuBar)
    XCTAssertTrue(session.touchBarItems.isEmpty)
    XCTAssertTrue(session.hasNoDisplayableWindowAfterClose)
    XCTAssertEqual(session.currentAppDisplayInfo.name, SessionHUDFormatting.compactHostName("My Studio"))

    let catalog = AppLibraryCatalog.build(
      from: session.launcher,
      activeWindowID: session.activeWindow?.id,
      activeAppPath: session.activeAppPath,
      showsWindow: session.showsWindow
    )
    XCTAssertEqual(catalog.runningWindows.map(\.id), [202])
    XCTAssertFalse(catalog.runningWindows[0].isActiveOnSession, "unrelated remaining window must not be highlighted")

    // Full-desktop mode must NOT flip to no-displayable-window overlay when window list becomes empty.
    session.handleControlResponseForTesting(.desktopMode(mode: .fullDesktop, display: DisplaySize(width: 1920, height: 1080)))
    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(windows: [notesWin], dock: [])))
    XCTAssertEqual(session.activeWindow?.id, 202)
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(windows: [], dock: [])))
    XCTAssertEqual(session.activeDesktopMode, .fullDesktop)
    XCTAssertFalse(session.hasNoDisplayableWindowAfterClose)
  }

  // 8. .windowClosed clears stale menuBar belonging to the closed app.
  func testWindowClosedClearsStaleMenuBarForClosedApp() throws {
    let previewPath = "/System/Applications/Preview.app"
    let previewWin = makeWindow(id: 601, pid: 1234, appName: "预览", appPath: previewPath)
    let session = try makeSession()
    session.setStateForTesting(.streaming, activeHostKey: "closed-mb-host")
    session.handleControlResponseForTesting(.controller(.you, showsWindow: false))
    session.setHostInfoForTesting(HostInfo(
      computerName: "My Mini",
      platform: .macos,
      features: HostFeature.baselineV1,
      controller: nil,
      locked: nil
    ))
    session.handleControlResponseForTesting(.launcher(contents: makeLauncher(windows: [previewWin], dock: [])))
    session.showWindow(id: 601, pid: 1234, appPath: previewPath, displayName: "预览")
    session.handleControlResponseForTesting(.launched)
    session.handleControlResponseForTesting(.menuBar(MenuBar(pid: 1234, appName: "预览", titles: ["Apple", "预览"])))
    XCTAssertEqual(session.menuBar?.pid, 1234)
    XCTAssertEqual(session.currentAppDisplayInfo.name, "预览")

    session.handleControlResponseForTesting(.windowClosed)

    XCTAssertNil(session.activeWindow)
    XCTAssertFalse(session.showsWindow)
    XCTAssertNil(session.activeAppPath)
    XCTAssertNil(session.menuBar)
    XCTAssertEqual(session.currentAppDisplayInfo.name, SessionHUDFormatting.compactHostName("My Mini"))
  }
}
