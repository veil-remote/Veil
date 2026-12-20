import Foundation
import PinnaceProtocol
import XCTest
@testable import PinnaceClient

@MainActor
private final class MockPasteboardAccessor: PasteboardAccessing {
  var changeCount: Int = 0
  private var storage: String?
  var readCount: Int = 0
  var writeCount: Int = 0
  var returnNilOnRead: Bool = false

  var string: String? {
    get {
      readCount += 1
      if returnNilOnRead {
        return nil
      }
      return storage
    }
    set {
      writeCount += 1
      storage = newValue
      changeCount += 1
    }
  }

  func simulateUserCopy(_ text: String?) {
    storage = text
    changeCount += 1
  }

  func simulateExternalChangeReturningNil() {
    returnNilOnRead = true
    storage = nil
    changeCount += 1
  }
}

@MainActor
final class ClipboardSyncTests: XCTestCase {
  private func makeSession(
    pasteboard: MockPasteboardAccessor,
    isAppActive: @escaping @MainActor () -> Bool = { true },
    clipboardSyncEnabled: Bool = true
  ) throws -> (PinnaceSessionClient, URL) {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-clip-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.clip.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      pasteboard: pasteboard,
      isAppActive: isAppActive,
      clipboardPollIntervalSeconds: 0.05,
      clipboardSyncEnabled: clipboardSyncEnabled,
      observeClipboardLifecycleNotifications: false
    )
    return (session, tempDir)
  }

  func testControlProtocolClipboardEncodeDecode() throws {
    let requests: [ControlRequest] = [
      .subscribeClipboard,
      .fetchClipboard,
      .setClipboard(text: "hello-cbor-clipboard"),
    ]
    for req in requests {
      let encoded = try RelayFrame.controlPayload(req)
      let decoded = try ControlRequest.decode(encoded)
      XCTAssertEqual(decoded, req)
    }

    let responses: [ControlResponse] = [
      .clipboard(text: "mac-text"),
      .clipboard(text: nil),
    ]
    for resp in responses {
      let encoded = try RelayFrame.controlPayload(resp)
      let decoded = try ControlResponse.decode(encoded)
      XCTAssertEqual(decoded, resp)
    }
  }

  func testMonitorLoopPreventionAndDuplicateSuppression() {
    let pasteboard = MockPasteboardAccessor()
    var sentTexts: [String] = []
    let monitor = ClipboardSyncMonitor(
      pasteboard: pasteboard,
      isAppActive: { true },
      pollIntervalSeconds: 0.05,
      isEnabled: true,
      observeLifecycleNotifications: false
    ) { text in
      sentTexts.append(text)
    }
    monitor.setSessionReady(true)

    // 1. Remote push writes local pasteboard and must NOT echo back on next poll.
    XCTAssertTrue(monitor.applyRemoteClipboardText("from-mac-1", isPush: true))
    XCTAssertEqual(pasteboard.string, "from-mac-1")
    monitor.pollOnce()
    XCTAssertTrue(sentTexts.isEmpty)

    // 2. Duplicate remote push does not re-apply or overwrite pasteboard.
    let writesBefore = pasteboard.writeCount
    XCTAssertFalse(monitor.applyRemoteClipboardText("from-mac-1", isPush: true))
    XCTAssertEqual(pasteboard.writeCount, writesBefore)

    // 3. Local user copy triggers send once; host echo of same text is ignored.
    pasteboard.simulateUserCopy("from-phone-1")
    monitor.pollOnce()
    monitor.pollOnce()
    XCTAssertEqual(sentTexts, ["from-phone-1"])
    XCTAssertFalse(monitor.applyRemoteClipboardText("from-phone-1", isPush: true))

    // 4. Subsequent distinct remote push applies cleanly.
    XCTAssertTrue(monitor.applyRemoteClipboardText("from-mac-2", isPush: true))
    XCTAssertEqual(pasteboard.string, "from-mac-2")
    monitor.pollOnce()
    XCTAssertEqual(sentTexts, ["from-phone-1"])

    monitor.setSessionReady(false)
  }

  func testMonitorSkipsNilPasteboardWithoutRetryAndEnforcesUTF8Limit() {
    let pasteboard = MockPasteboardAccessor()
    var sentTexts: [String] = []
    let monitor = ClipboardSyncMonitor(
      pasteboard: pasteboard,
      isAppActive: { true },
      pollIntervalSeconds: 0.05,
      isEnabled: true,
      observeLifecycleNotifications: false
    ) { text in
      sentTexts.append(text)
    }
    monitor.setSessionReady(true)

    // Denied/nil pasteboard reads once and does not retry on identical changeCount.
    pasteboard.simulateExternalChangeReturningNil()
    monitor.pollOnce()
    let readsAfterFirst = pasteboard.readCount
    monitor.pollOnce()
    XCTAssertEqual(pasteboard.readCount, readsAfterFirst)
    XCTAssertTrue(sentTexts.isEmpty)

    // Oversized (> 262_144 UTF-8 bytes) text is skipped.
    pasteboard.returnNilOnRead = false
    let oversized = String(repeating: "a", count: ClipboardSyncMonitor.maxClipboardUTF8Bytes + 1)
    pasteboard.simulateUserCopy(oversized)
    monitor.pollOnce()
    XCTAssertTrue(sentTexts.isEmpty)

    // Exact max (262_144 bytes) is allowed.
    let exactMax = String(repeating: "b", count: ClipboardSyncMonitor.maxClipboardUTF8Bytes)
    pasteboard.simulateUserCopy(exactMax)
    monitor.pollOnce()
    XCTAssertEqual(sentTexts.count, 1)

    monitor.setSessionReady(false)
  }

  func testMonitorLifecycleBackgroundPausesTimerAndForegroundPollsImmediately() {
    let pasteboard = MockPasteboardAccessor()
    var isActive = true
    var sentTexts: [String] = []
    let monitor = ClipboardSyncMonitor(
      pasteboard: pasteboard,
      isAppActive: { isActive },
      pollIntervalSeconds: 0.05,
      isEnabled: true,
      observeLifecycleNotifications: false
    ) { text in
      sentTexts.append(text)
    }

    monitor.setSessionReady(true)
    XCTAssertTrue(monitor.isTimerRunning)

    isActive = false
    monitor.handleDidEnterBackground()
    XCTAssertFalse(monitor.isTimerRunning)

    pasteboard.simulateUserCopy("copied-while-backgrounded")
    monitor.pollOnce()
    XCTAssertTrue(sentTexts.isEmpty)

    isActive = true
    monitor.handleDidBecomeActive()
    XCTAssertTrue(monitor.isTimerRunning)
    XCTAssertEqual(sentTexts, ["copied-while-backgrounded"])

    // Disabling sync stops timer and suppresses auto-push & auto-send, while manual fetch still applies.
    monitor.setEnabled(false)
    XCTAssertFalse(monitor.isTimerRunning)
    XCTAssertFalse(monitor.applyRemoteClipboardText("auto-ignored", isPush: true))
    XCTAssertTrue(monitor.applyRemoteClipboardText("manual-fetch-ok", isPush: false) == false)
    XCTAssertEqual(pasteboard.string, "manual-fetch-ok")

    monitor.setSessionReady(false)
  }

  func testSessionClientSubscribeFetchPushAndDisconnectGuards() async throws {
    let pasteboard = MockPasteboardAccessor()
    let (session, tempDir) = try makeSession(pasteboard: pasteboard, clipboardSyncEnabled: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { req in
      sentRequests.append(req)
    }

    // 1. sessionReady sends subscribeClipboard when sync enabled.
    session.handleControlResponseForTesting(
      .sessionReady(
        display: DisplaySize(width: 1170, height: 2532),
        videoCodec: .hevc,
        audioCodec: .aacELD
      )
    )
    XCTAssertTrue(session.hasSubscribedClipboard)
    XCTAssertTrue(sentRequests.contains(.subscribeClipboard))

    // 2. Unsolicited remote clipboard push updates remoteClipboardText, writes pasteboard, and emits toast.
    session.handleControlResponseForTesting(.clipboard(text: "mac-clipboard-push"))
    XCTAssertEqual(session.remoteClipboardText, "mac-clipboard-push")
    XCTAssertEqual(pasteboard.string, "mac-clipboard-push")
    XCTAssertEqual(session.latestToastEvent?.message, "已同步 Mac 剪贴板")
    session.clipboardMonitor.setSessionReady(false)

    // Re-enable sessionReady state without timer firing unpredictably, keep testing fetch & disconnect.
    session.setStateForTesting(.streaming)

    // 3. Manual fetchClipboardResult resolves waiter cleanly.
    let fetchTask = Task {
      await session.fetchClipboardResult(timeout: .seconds(1))
    }
    await Task.yield()
    XCTAssertTrue(sentRequests.contains(.fetchClipboard))
    session.handleControlResponseForTesting(.clipboard(text: "mac-clipboard-fetched"))
    let fetched = await fetchTask.value
    XCTAssertEqual(fetched, .received("mac-clipboard-fetched"))
    XCTAssertEqual(pasteboard.string, "mac-clipboard-fetched")

    // 4. Manual fetchClipboardResult times out cleanly if host does not respond.
    let timeoutResult = await session.fetchClipboardResult(timeout: .milliseconds(40))
    XCTAssertEqual(timeoutResult, .timedOut)

    // 5. After disconnect, remote push is ignored.
    session.disconnect()
    let writesAfterDisconnect = pasteboard.writeCount
    session.handleControlResponseForTesting(.clipboard(text: "stale-after-disconnect"))
    XCTAssertNil(session.remoteClipboardText)
    XCTAssertEqual(pasteboard.writeCount, writesAfterDisconnect)
  }

  func testSessionClientDisabledSyncSkipsSubscribeAndManualControlsStillWork() async throws {
    let pasteboard = MockPasteboardAccessor()
    let (session, tempDir) = try makeSession(pasteboard: pasteboard, clipboardSyncEnabled: false)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { req in
      sentRequests.append(req)
    }

    session.handleControlResponseForTesting(
      .sessionReady(
        display: DisplaySize(width: 1170, height: 2532),
        videoCodec: .hevc,
        audioCodec: .aacELD
      )
    )
    XCTAssertFalse(session.hasSubscribedClipboard)
    XCTAssertFalse(sentRequests.contains(.subscribeClipboard))

    // Unsolicited push does not overwrite iPhone pasteboard or toast when sync disabled.
    session.handleControlResponseForTesting(.clipboard(text: "mac-ignored-when-off"))
    XCTAssertEqual(session.remoteClipboardText, "mac-ignored-when-off")
    XCTAssertNil(pasteboard.string)
    XCTAssertNil(session.latestToastEvent)

    // Manual setClipboard still works when auto-sync is off.
    session.setClipboard(text: "manual-send-while-off")
    XCTAssertTrue(sentRequests.contains(.setClipboard(text: "manual-send-while-off")))

    // Re-enabling sync while already streaming sends subscribeClipboard once.
    session.setClipboardSyncEnabled(true)
    session.setClipboardSyncEnabled(true)
    XCTAssertEqual(sentRequests.filter { $0 == .subscribeClipboard }.count, 1)

    session.disconnect()
  }

  func testAppSettingsClipboardSyncDefaultAndPersistence() {
    let suiteName = "com.veil.client.test.settings.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
      XCTFail("Expected isolated UserDefaults")
      return
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: defaults)
    XCTAssertTrue(settings.clipboardSyncEnabled)

    settings.clipboardSyncEnabled = false
    XCTAssertEqual(defaults.object(forKey: AppSettings.clipboardSyncEnabledDefaultsKey) as? Bool, false)

    let reloaded = AppSettings(defaults: defaults)
    XCTAssertFalse(reloaded.clipboardSyncEnabled)
  }
}
