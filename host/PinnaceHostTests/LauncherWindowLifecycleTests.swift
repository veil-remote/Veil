import CoreGraphics
import Foundation
import PinnaceHostKit
import PinnaceProtocol
import Synchronization
import Testing

@Suite("LauncherWindowLifecycle", .serialized)
@MainActor
struct LauncherWindowLifecycleTests {
  // MARK: - Test Doubles

  private final class FakeAXObserverPool: AXWindowObserverManaging {
    private(set) var onEvent: (@MainActor (AXWindowEvent) -> Void)?
    private(set) var syncedPIDs: Set<pid_t> = []
    private(set) var syncHistory: [Set<pid_t>] = []
    private(set) var removedPIDs: [pid_t] = []
    private(set) var removeAllCalls = 0

    func start(onEvent: @escaping @MainActor (AXWindowEvent) -> Void) {
      self.onEvent = onEvent
    }

    func sync(pids: Set<pid_t>) {
      syncedPIDs = pids
      syncHistory.append(pids)
    }

    func remove(pid: pid_t) {
      removedPIDs.append(pid)
      syncedPIDs.remove(pid)
    }

    func removeAll() {
      removeAllCalls += 1
      onEvent = nil
      syncedPIDs.removeAll()
    }

    func emit(_ event: AXWindowEvent) {
      onEvent?(event)
    }
  }

  private final class FakeStageDisplay: StageDisplay {
    let id: CGDirectDisplayID
    let area: CGRect
    let pointScale: Double = 1.0

    init(
      id: CGDirectDisplayID = 9001,
      area: CGRect = CGRect(x: 1920, y: 24, width: 590, height: 1222)
    ) {
      self.id = id
      self.area = area
    }

    @discardableResult
    func fit(_ size: CGSize) async -> Bool { false }
  }

  private nonisolated final class ControlRecorder: Sendable {
    private let items = Mutex<[(UUID, ControlResponse)]>([])

    func append(_ response: ControlResponse, for sessionID: UUID) {
      items.withLock { $0.append((sessionID, response)) }
    }

    func responses(for sessionID: UUID) -> [ControlResponse] {
      items.withLock { list in
        list.compactMap { $0.0 == sessionID ? $0.1 : nil }
      }
    }

    func clear() {
      items.withLock { $0.removeAll() }
    }
  }

  private final class LauncherSyncHarness {
    let axPool = FakeAXObserverPool()
    var workspaceContinuation: AsyncStream<WorkspaceAppEvent>.Continuation?
    var windowServerContinuations: [AsyncStream<WindowServerEvent>.Continuation] = []
    var watchedWindowIDHistory: [Set<CGWindowID>] = []

    var contents: LauncherContents
    var customFetch: (([LauncherApp]?) async -> LauncherContents)?
    var runningPIDs: Set<pid_t> = []
    var stagePID: pid_t?

    let fetchCount = Mutex(0)
    let receivedCachedApps = Mutex<[Bool]>([])
    let sentControls = ControlRecorder()
    var terminatedEvents: [(pid_t, String?)] = []
    var closedWindowEvents: [CGWindowID] = []
    var snapshotRefreshCount = 0

    lazy var monitor: LauncherSyncMonitor = makeMonitor()

    private let debounceDelay: Duration
    private let recheckDelays: [Duration]

    init(
      initialContents: LauncherContents,
      debounceDelay: Duration = .milliseconds(20),
      recheckDelays: [Duration] = [.milliseconds(35), .milliseconds(90)]
    ) {
      self.contents = initialContents
      self.debounceDelay = debounceDelay
      self.recheckDelays = recheckDelays
      self.runningPIDs = Set(initialContents.windows.map(\.pid))
    }

    private func makeMonitor() -> LauncherSyncMonitor {
      LauncherSyncMonitor(
        hooks: LauncherSyncMonitor.Hooks(
          fetchContents: { [self] cachedApps in
            fetchCount.withLock { $0 += 1 }
            receivedCachedApps.withLock { $0.append(cachedApps != nil) }
            if let customFetch {
              return await customFetch(cachedApps)
            }
            return contents
          },
          sendControl: { [sentControls] response, sessionID in
            sentControls.append(response, for: sessionID)
          },
          onApplicationTerminated: { [self] pid, path in
            terminatedEvents.append((pid, path))
          },
          onWindowClosed: { [self] windowID in
            closedWindowEvents.append(windowID)
          },
          onSnapshotRefreshed: { [self] _ in
            snapshotRefreshCount += 1
          },
          activeStageWindowPID: { [self] in
            stagePID
          },
          isProcessRunning: { [self] pid in
            runningPIDs.contains(pid)
          },
          workspaceEvents: { [self] in
            let (stream, continuation) = AsyncStream<WorkspaceAppEvent>.makeStream()
            workspaceContinuation = continuation
            return stream
          },
          windowServerEvents: { [self] watchedIDs in
            watchedWindowIDHistory.append(watchedIDs)
            let (stream, continuation) = AsyncStream<WindowServerEvent>.makeStream()
            windowServerContinuations.append(continuation)
            return stream
          },
          axObserverPool: axPool
        ),
        debounceDelay: debounceDelay,
        recheckDelays: recheckDelays
      )
    }

    func emitWorkspace(_ event: WorkspaceAppEvent) {
      workspaceContinuation?.yield(event)
    }

    func emitWindowServer(_ event: WindowServerEvent) {
      windowServerContinuations.last?.yield(event)
    }

    func sentResponses(for sessionID: UUID) -> [ControlResponse] {
      sentControls.responses(for: sessionID)
    }

    func clearSent() {
      sentControls.clear()
    }
  }

  private static func makeWindow(
    id: UInt32,
    pid: Int32,
    title: String = "Main",
    appName: String = "App",
    appPath: String = "/Applications/App.app"
  ) -> LauncherWindow {
    LauncherWindow(
      id: id,
      pid: pid,
      title: title,
      appName: appName,
      appPath: appPath,
      width: 1200,
      height: 800
    )
  }

  private static func waitUntil(
    timeoutMs: Int = 1_500,
    _ condition: @MainActor () -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
    while ContinuousClock.now < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }

  // MARK: - LauncherSyncMonitor Tests

  @Test("App termination immediately pushes change-only launcher update and suppresses duplicate refresh")
  func appTerminationTriggersChangeOnlyPush() async {
    let appPath = "/Applications/Notes.app"
    let w1 = Self.makeWindow(id: 101, pid: 501, title: "Note 1", appName: "Notes", appPath: appPath)
    let w2 = Self.makeWindow(id: 202, pid: 602, title: "Inbox", appName: "Mail", appPath: "/System/Applications/Mail.app")
    let initial = LauncherContents(
      windows: [w1, w2],
      dock: [
        DockApp(path: appPath, name: "Notes", isRunning: true),
        DockApp(path: "/System/Applications/Mail.app", name: "Mail", isRunning: true),
      ],
      apps: [LauncherApp(path: appPath, name: "Notes", fileName: "Notes")]
    )
    let harness = LauncherSyncHarness(initialContents: initial)
    let sessionID = UUID()

    harness.monitor.sessionConnected(id: sessionID)
    await harness.monitor.waitUntilIdle()

    // Initial seed baseline never pushes unsolicited frames.
    #expect(harness.sentResponses(for: sessionID).isEmpty)
    #expect(harness.fetchCount.withLock { $0 } == 1)
    #expect(harness.axPool.syncedPIDs == [501, 602])

    // App terminates: remove window and mark Dock icon not running.
    let afterQuit = LauncherContents(
      windows: [w2],
      dock: [
        DockApp(path: appPath, name: "Notes", isRunning: false),
        DockApp(path: "/System/Applications/Mail.app", name: "Mail", isRunning: true),
      ],
      apps: initial.apps
    )
    harness.contents = afterQuit
    harness.runningPIDs.remove(501)
    harness.emitWorkspace(.terminated(pid: 501, bundlePath: appPath))

    let pushed = await Self.waitUntil {
      harness.sentResponses(for: sessionID).count == 1
    }
    #expect(pushed)
    #expect(harness.terminatedEvents.count == 1)
    #expect(harness.terminatedEvents[0].0 == 501)
    #expect(harness.axPool.removedPIDs.contains(501))
    #expect(harness.axPool.syncedPIDs == [602])
    #expect(harness.sentResponses(for: sessionID) == [.launcher(contents: afterQuit)])
    // Subsequent refresh reused cached apps (only initial seed scanned /Applications).
    #expect(harness.receivedCachedApps.withLock { $0 } == [false, true])

    // Triggering another refresh with identical snapshot must emit 0 duplicate pushes.
    harness.monitor.scheduleDebouncedRefresh(reason: .axWindowChanged(602))
    let refetched = await Self.waitUntil {
      harness.fetchCount.withLock { $0 } == 3
    }
    #expect(refetched)
    await harness.monitor.waitUntilIdle()
    #expect(harness.sentResponses(for: sessionID).count == 1)
  }

  @Test("Burst of terminate, WindowServer close, and AX destroyed coalesces into one fetch and one push")
  func burstEventsCoalesceIntoSingleFetchAndPush() async {
    let w1 = Self.makeWindow(id: 11, pid: 701, title: "Safari", appName: "Safari", appPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
    let initial = LauncherContents(windows: [w1], dock: [], apps: [])
    let harness = LauncherSyncHarness(initialContents: initial, debounceDelay: .milliseconds(50))
    let sessionID = UUID()

    harness.monitor.sessionConnected(id: sessionID)
    await harness.monitor.waitUntilIdle()
    #expect(harness.fetchCount.withLock { $0 } == 1)

    let after = LauncherContents(windows: [], dock: [], apps: [])
    harness.contents = after
    harness.runningPIDs.remove(701)

    harness.emitWorkspace(.terminated(pid: 701, bundlePath: w1.appPath))
    harness.emitWindowServer(.closed(11))
    harness.axPool.emit(.elementDestroyed(pid: 701))
    harness.monitor.scheduleDebouncedRefresh(reason: .stageWindowLost)

    let pushed = await Self.waitUntil {
      harness.sentResponses(for: sessionID).count == 1
    }
    #expect(pushed)
    try? await Task.sleep(for: .milliseconds(80))
    #expect(harness.fetchCount.withLock { $0 } == 2)
    #expect(harness.sentResponses(for: sessionID) == [.launcher(contents: after)])
  }

  @Test("Slow-quitting app is caught on bounded second recheck; early resolution cancels remaining recheck")
  func boundedPostActionRechecksCatchSlowQuitAndCancelEarly() async {
    let appPath = "/Applications/SlowApp.app"
    let w1 = Self.makeWindow(id: 301, pid: 901, title: "Doc", appName: "SlowApp", appPath: appPath)
    let aliveContents = LauncherContents(
      windows: [w1],
      dock: [DockApp(path: appPath, name: "SlowApp", isRunning: true)],
      apps: []
    )
    let goneContents = LauncherContents(
      windows: [],
      dock: [DockApp(path: appPath, name: "SlowApp", isRunning: false)],
      apps: []
    )

    // Case A: Still alive at recheck 1, gone at recheck 2 -> pushed on recheck 2.
    let slowHarness = LauncherSyncHarness(
      initialContents: aliveContents,
      debounceDelay: .milliseconds(10),
      recheckDelays: [.milliseconds(40), .milliseconds(110)]
    )
    let sessionA = UUID()
    slowHarness.monitor.sessionConnected(id: sessionA)
    await slowHarness.monitor.waitUntilIdle()

    var slowFetchIdx = 0
    slowHarness.customFetch = { _ in
      slowFetchIdx += 1
      return slowFetchIdx >= 2 ? goneContents : aliveContents
    }

    slowHarness.monitor.schedulePostActionRecheck(.dockAction(appPath: appPath, pidsBefore: [901]))
    #expect(slowHarness.monitor.activeRecheckCount == 1)

    let caughtSlow = await Self.waitUntil {
      slowHarness.sentResponses(for: sessionA) == [.launcher(contents: goneContents)]
    }
    #expect(caughtSlow)
    #expect(slowHarness.monitor.activeRecheckCount == 0)
    try? await Task.sleep(for: .milliseconds(80))
    // 1 seed + 2 rechecks only (bounded).
    #expect(slowHarness.fetchCount.withLock { $0 } == 3)

    // Case B: Gone already on recheck 1 -> recheck 2 is cancelled early (no extra fetch).
    let fastHarness = LauncherSyncHarness(
      initialContents: aliveContents,
      debounceDelay: .milliseconds(10),
      recheckDelays: [.milliseconds(40), .milliseconds(140)]
    )
    let sessionB = UUID()
    fastHarness.monitor.sessionConnected(id: sessionB)
    await fastHarness.monitor.waitUntilIdle()

    fastHarness.contents = goneContents
    fastHarness.runningPIDs.remove(901)
    fastHarness.monitor.schedulePostActionRecheck(.dockAction(appPath: appPath, pidsBefore: [901]))

    let caughtFast = await Self.waitUntil {
      fastHarness.sentResponses(for: sessionB) == [.launcher(contents: goneContents)]
    }
    #expect(caughtFast)
    #expect(fastHarness.monitor.activeRecheckCount == 0)
    try? await Task.sleep(for: .milliseconds(180))
    // 1 seed + 1 recheck only (second recheck cancelled early).
    #expect(fastHarness.fetchCount.withLock { $0 } == 2)
  }

  @Test("Single window close removes only that window while app stays running, and broadcasts to other sessions")
  func singleWindowCloseRemovesOnlyClosedWindowAndSyncsPeers() async {
    let appPath = "/Applications/Editor.app"
    let w1 = Self.makeWindow(id: 1001, pid: 810, title: "A.swift", appName: "Editor", appPath: appPath)
    let w2 = Self.makeWindow(id: 1002, pid: 810, title: "B.swift", appName: "Editor", appPath: appPath)
    let initial = LauncherContents(
      windows: [w1, w2],
      dock: [DockApp(path: appPath, name: "Editor", isRunning: true)],
      apps: []
    )
    let harness = LauncherSyncHarness(initialContents: initial)
    let s1 = UUID()
    let s2 = UUID()

    harness.monitor.sessionConnected(id: s1)
    harness.monitor.sessionConnected(id: s2)
    await harness.monitor.waitUntilIdle()

    let after = LauncherContents(
      windows: [w2],
      dock: [DockApp(path: appPath, name: "Editor", isRunning: true)],
      apps: []
    )
    harness.contents = after

    let repliesToS1 = Mutex<[ControlResponse]>([])
    await harness.monitor.handleWindowClosedAction(
      windowID: 1001,
      pid: 810,
      requesterSessionID: s1,
      replyControl: { response in
        repliesToS1.withLock { $0.append(response) }
      }
    )

    #expect(repliesToS1.withLock { $0 } == [.launcher(contents: after)])
    #expect(harness.sentResponses(for: s2) == [.launcher(contents: after)])
    #expect(harness.axPool.syncedPIDs == [810])
    #expect(harness.watchedWindowIDHistory.last == [1002])

    // Closing the last window via WindowServer event pushes empty windows while keeping Dock isRunning = true.
    let noWindows = LauncherContents(
      windows: [],
      dock: [DockApp(path: appPath, name: "Editor", isRunning: true)],
      apps: []
    )
    harness.contents = noWindows
    harness.emitWindowServer(.closed(1002))

    let bothUpdated = await Self.waitUntil {
      harness.sentResponses(for: s1).count == 1 && harness.sentResponses(for: s2).count == 2
    }
    #expect(bothUpdated)
    #expect(harness.closedWindowEvents == [1002])
    #expect(harness.axPool.syncedPIDs.isEmpty)
  }

  @Test("AX observer pool tracks distinct window PIDs plus active stage PID and clears all on disconnect")
  func axObserverLifecycleTracksAndCleansUpAllPIDs() async {
    let w1 = Self.makeWindow(id: 1, pid: 100)
    let w2 = Self.makeWindow(id: 2, pid: 100)
    let w3 = Self.makeWindow(id: 3, pid: 200)
    let harness = LauncherSyncHarness(
      initialContents: LauncherContents(windows: [w1, w2, w3], dock: [], apps: [])
    )
    harness.stagePID = 300

    let s1 = UUID()
    harness.monitor.sessionConnected(id: s1)
    await harness.monitor.waitUntilIdle()

    #expect(harness.monitor.isObserving)
    #expect(harness.axPool.syncedPIDs == [100, 200, 300])
    #expect(harness.monitor.currentTrackedWindowIDs == [1, 2, 3])

    harness.monitor.sessionDisconnected(id: s1)
    #expect(!harness.monitor.isObserving)
    #expect(harness.axPool.syncedPIDs.isEmpty)
    #expect(harness.axPool.removeAllCalls >= 2)
  }

  @Test("Disconnect/teardown cancels pending debounce/rechecks, resumes explicit fetches nil, and drops stale epoch results")
  func disconnectAndReconnectIsolateEpochs() async {
    let w1 = Self.makeWindow(id: 50, pid: 500)
    let initial = LauncherContents(windows: [w1], dock: [], apps: [])
    let harness = LauncherSyncHarness(
      initialContents: initial,
      debounceDelay: .milliseconds(60),
      recheckDelays: [.milliseconds(60), .milliseconds(160)]
    )

    let s1 = UUID()
    harness.monitor.sessionConnected(id: s1)
    await harness.monitor.waitUntilIdle()

    // Suspend an in-flight epoch-1 explicit fetch.
    let fetchEntered = Mutex<CheckedContinuation<Void, Never>?>(nil)
    let fetchResume = Mutex<CheckedContinuation<LauncherContents, Never>?>(nil)
    harness.customFetch = { _ in
      await withCheckedContinuation { (cont: CheckedContinuation<LauncherContents, Never>) in
        fetchResume.withLock { $0 = cont }
        fetchEntered.withLock {
          let c = $0
          $0 = nil
          return c
        }?.resume()
      }
    }

    let explicitReplies = Mutex<[ControlResponse]>([])
    var explicitTask: Task<LauncherContents?, Never>?
    await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
      fetchEntered.withLock { $0 = entered }
      explicitTask = Task { @MainActor in
        await harness.monitor.fetchExplicit(for: s1) { response in
          explicitReplies.withLock { $0.append(response) }
        }
      }
    }

    // Queue pending debounce + recheck tasks while epoch-1 fetch is suspended.
    harness.monitor.scheduleDebouncedRefresh(reason: .windowClosed(50))
    harness.monitor.schedulePostActionRecheck(.windowClosed(windowID: 50, pid: 500))
    #expect(harness.monitor.activeRecheckCount == 1)

    // Disconnect s1 -> teardown bumps epoch, cancels timers/rechecks, and resumes explicit fetch with nil.
    harness.monitor.sessionDisconnected(id: s1)
    let explicitResult = await explicitTask?.value
    #expect(explicitResult == nil)
    #expect(explicitReplies.withLock { $0.isEmpty })
    #expect(harness.monitor.activeRecheckCount == 0)

    // Reconnect s2 under epoch 2 before stale epoch-1 fetch resumes.
    let epoch2Contents = LauncherContents(
      windows: [Self.makeWindow(id: 99, pid: 999, title: "Fresh")],
      dock: [],
      apps: []
    )
    harness.customFetch = { _ in epoch2Contents }
    let s2 = UUID()
    harness.monitor.sessionConnected(id: s2)
    await harness.monitor.waitUntilIdle()

    // Now resume the stale epoch-1 fetch with obsolete data -> must be discarded completely.
    let staleContents = LauncherContents(windows: [Self.makeWindow(id: 1, pid: 111, title: "Stale")], dock: [], apps: [])
    fetchResume.withLock {
      let c = $0
      $0 = nil
      return c
    }?.resume(returning: staleContents)

    try? await Task.sleep(for: .milliseconds(120))
    #expect(explicitReplies.withLock { $0.isEmpty })
    #expect(harness.sentResponses(for: s1).isEmpty)
    #expect(harness.sentResponses(for: s2).isEmpty)
  }

  @Test("Strict FIFO ordering prevents stale snapshots overtaking newer ones and keeps per-session digests independent")
  func strictFIFOAndPerSessionDigests() async {
    let w1 = Self.makeWindow(id: 1, pid: 10, title: "v1")
    let w2 = Self.makeWindow(id: 2, pid: 20, title: "v2")
    let snap1 = LauncherContents(windows: [w1], dock: [], apps: [])
    let snap2 = LauncherContents(windows: [w1, w2], dock: [], apps: [])
    let harness = LauncherSyncHarness(initialContents: snap1, debounceDelay: .zero)

    let sA = UUID()
    let sB = UUID()
    harness.monitor.sessionConnected(id: sA)
    harness.monitor.sessionConnected(id: sB)
    await harness.monitor.waitUntilIdle()

    let fetchEntered = Mutex<CheckedContinuation<Void, Never>?>(nil)
    let fetchResume = Mutex<CheckedContinuation<LauncherContents, Never>?>(nil)
    let calls = Mutex(0)
    harness.customFetch = { _ in
      let idx = calls.withLock { $0 += 1; return $0 }
      if idx == 1 {
        return await withCheckedContinuation { (cont: CheckedContinuation<LauncherContents, Never>) in
          fetchResume.withLock { $0 = cont }
          fetchEntered.withLock {
            let c = $0
            $0 = nil
            return c
          }?.resume()
        }
      }
      return snap2
    }

    let sAReplies = Mutex<[ControlResponse]>([])
    var taskA: Task<LauncherContents?, Never>?
    await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
      fetchEntered.withLock { $0 = entered }
      taskA = Task { @MainActor in
        await harness.monitor.fetchExplicit(for: sA) { response in
          sAReplies.withLock { $0.append(response) }
        }
      }
    }

    // While sA's explicit fetch (snap1) is in flight, enqueue refresh that will return snap2.
    harness.monitor.scheduleDebouncedRefresh(reason: .windowCreated(2))
    try? await Task.sleep(for: .milliseconds(20))

    fetchResume.withLock {
      let c = $0
      $0 = nil
      return c
    }?.resume(returning: snap1)

    _ = await taskA?.value
    await harness.monitor.waitUntilIdle()

    // sA gets explicit snap1 first, then refresh snap2; sB gets refresh snap2 (not suppressed by sA's explicit fetch!).
    #expect(sAReplies.withLock { $0 } == [.launcher(contents: snap1)])
    #expect(harness.sentResponses(for: sA) == [.launcher(contents: snap2)])
    #expect(harness.sentResponses(for: sB) == [.launcher(contents: snap2)])
  }

  // MARK: - StageWindows Tests

  @Test("Dock Quit during active window breaks early, clears stale placement, and emits windowClosed")
  func dockQuitDuringActiveWindowEmitsWindowClosedWithoutBlocking() async {
    let stage = FakeStageDisplay()
    var isRunning = true
    var liveWindowIDs: Set<CGWindowID> = [555]
    var controllerMessages: [ControlResponse] = []
    var targetPendingCount = 0
    var disappearedCount = 0
    var dockPressedArgs: (String, Set<pid_t>)?
    var closeStreamCont: AsyncStream<WindowServerEvent>.Continuation?

    let env = StageWindows.Environment(
      isProcessRunning: { pid in pid == 4200 && isRunning },
      runningPIDsForAppPath: { path in path == "/Applications/Target.app" && isRunning ? [4200] : [] },
      allWindowIDs: { liveWindowIDs },
      isWindowOnScreen: { id in id == 555 && isRunning },
      windowFrame: { id in id == 555 && isRunning ? stage.area : nil },
      windowMinimumSize: { _ in nil },
      pressDockMenuItem: { _, _ in
        // Simulate Dock Quit terminating the target process asynchronously.
        isRunning = false
        liveWindowIDs.remove(555)
        closeStreamCont?.yield(.closed(555))
      },
      frontmostStandardWindow: { nil },
      windowEvents: { _ in
        let (stream, cont) = AsyncStream<WindowServerEvent>.makeStream()
        closeStreamCont = cont
        return stream
      },
      windowEventsWithTimeout: { _, _ in AsyncStream { $0.finish() } },
      isOnStage: { placed, _ in placed.processIdentifier == 4200 && isRunning },
      showWindow: { id, pid, _ in
        WindowPlacement(processIdentifier: pid, windowID: id, frame: stage.area)
      },
      fillWindow: { _, _, _ in nil },
      titleBarButtons: { _ in [CGRect(x: 10, y: 10, width: 12, height: 12)] },
      dockMenuWaitTimeout: .seconds(5),
      dockMenuPollInterval: .milliseconds(20)
    )

    let stageWindows = StageWindows(
      stage: { stage },
      tellController: { controllerMessages.append($0) },
      onDisplayChanged: {},
      onPlaced: {},
      onTargetPending: { targetPendingCount += 1 },
      onDockMenuPressed: { path, pids in dockPressedArgs = (path, pids) },
      onActiveWindowDisappeared: { disappearedCount += 1 },
      environment: env
    )

    var showReplies: [ControlResponse] = []
    await stageWindows.show(window: 555, of: 4200) { showReplies.append($0) }
    #expect(showReplies == [.launched])
    #expect(stageWindows.currentWindowID == 555)
    #expect(stageWindows.currentWindowPID == 4200)
    #expect(stageWindows.showsWindow)

    let start = ContinuousClock.now
    var dockReplies: [ControlResponse] = []
    await stageWindows.pressDockMenuItem([5], ofAppAt: "/Applications/Target.app") { dockReplies.append($0) }
    let elapsed = ContinuousClock.now - start

    // Must break early rather than waiting out the 5 s Dock menu timeout.
    #expect(elapsed < .seconds(1))
    #expect(dockReplies.isEmpty)
    #expect(dockPressedArgs?.0 == "/Applications/Target.app")
    #expect(dockPressedArgs?.1 == [4200])
    #expect(stageWindows.currentWindowID == nil)
    #expect(stageWindows.currentWindowPID == nil)
    #expect(!stageWindows.showsWindow)
    #expect(stageWindows.titleBarButtons.isEmpty)
    #expect(disappearedCount == 1)
    #expect(targetPendingCount >= 2)
    #expect(controllerMessages == [.windowClosed])
  }

  @Test("Dock Quit with a live underlying window resumes it and emits launched instead of dropping recovery")
  func dockQuitResumesUnderlyingWindow() async {
    let stage = FakeStageDisplay()
    var alivePIDs: Set<pid_t> = [1001, 1002]
    var liveIDs: Set<CGWindowID> = [11, 22]
    var controllerMessages: [ControlResponse] = []

    let env = StageWindows.Environment(
      isProcessRunning: { alivePIDs.contains($0) },
      runningPIDsForAppPath: { path in path == "/Applications/Top.app" && alivePIDs.contains(1002) ? [1002] : [] },
      allWindowIDs: { liveIDs },
      isWindowOnScreen: { liveIDs.contains($0) },
      windowFrame: { id in liveIDs.contains(id) ? stage.area : nil },
      windowMinimumSize: { _ in nil },
      pressDockMenuItem: { _, _ in
        alivePIDs.remove(1002)
        liveIDs.remove(22)
      },
      frontmostStandardWindow: { nil },
      windowEvents: { _ in AsyncStream { _ in } },
      windowEventsWithTimeout: { _, _ in AsyncStream { $0.finish() } },
      isOnStage: { placed, _ in alivePIDs.contains(placed.processIdentifier) && liveIDs.contains(placed.windowID) },
      showWindow: { id, pid, _ in
        WindowPlacement(processIdentifier: pid, windowID: id, frame: stage.area)
      },
      fillWindow: { _, _, _ in nil },
      titleBarButtons: { _ in [] },
      dockMenuWaitTimeout: .seconds(5),
      dockMenuPollInterval: .milliseconds(20)
    )

    let stageWindows = StageWindows(
      stage: { stage },
      tellController: { controllerMessages.append($0) },
      onDisplayChanged: {},
      onPlaced: {},
      environment: env
    )

    await stageWindows.show(window: 11, of: 1001) { _ in }
    await stageWindows.show(window: 22, of: 1002) { _ in }
    #expect(stageWindows.currentWindowID == 22)

    await stageWindows.pressDockMenuItem([4], ofAppAt: "/Applications/Top.app") { _ in }

    #expect(stageWindows.currentWindowID == 11)
    #expect(stageWindows.currentWindowPID == 1001)
    #expect(controllerMessages == [.launched])
  }

  @Test("reconcileActiveWindow self-heals missed SkyLight 804 events; fullDesktop and stageClosed suppress windowClosed")
  func selfHealingAndFullDesktopIsolation() async {
    let stage = FakeStageDisplay()
    var alivePIDs: Set<pid_t> = [2001]
    var liveIDs: Set<CGWindowID> = [77]
    var controllerMessages: [ControlResponse] = []
    var disappeared = 0
    var activeEventStream: AsyncStream<WindowServerEvent>.Continuation?

    let env = StageWindows.Environment(
      isProcessRunning: { alivePIDs.contains($0) },
      runningPIDsForAppPath: { _ in [] },
      allWindowIDs: { liveIDs },
      isWindowOnScreen: { liveIDs.contains($0) },
      windowFrame: { _ in stage.area },
      windowMinimumSize: { _ in nil },
      pressDockMenuItem: { _, _ in },
      frontmostStandardWindow: { nil },
      windowEvents: { _ in
        let (stream, cont) = AsyncStream<WindowServerEvent>.makeStream()
        activeEventStream = cont
        return stream
      },
      windowEventsWithTimeout: { _, _ in AsyncStream { $0.finish() } },
      isOnStage: { placed, _ in alivePIDs.contains(placed.processIdentifier) && liveIDs.contains(placed.windowID) },
      showWindow: { id, pid, _ in
        WindowPlacement(processIdentifier: pid, windowID: id, frame: stage.area)
      },
      fillWindow: { _, _, _ in nil },
      titleBarButtons: { _ in [] },
      dockMenuWaitTimeout: .seconds(1),
      dockMenuPollInterval: .milliseconds(20)
    )

    let stageWindows = StageWindows(
      stage: { stage },
      tellController: { controllerMessages.append($0) },
      onDisplayChanged: {},
      onPlaced: {},
      onActiveWindowDisappeared: { disappeared += 1 },
      environment: env
    )

    // 1. Missed SkyLight 804 event is healed by reconcileActiveWindow.
    await stageWindows.show(window: 77, of: 2001) { _ in }
    liveIDs.remove(77)
    await stageWindows.reconcileActiveWindow(liveWindowIDs: liveIDs)
    #expect(stageWindows.currentWindowID == nil)
    #expect(disappeared == 1)
    #expect(controllerMessages == [.windowClosed])

    // 2. fullDesktop suppresses single-app close handling and windowClosed emission.
    alivePIDs = [3001]
    liveIDs = [88]
    await stageWindows.show(window: 88, of: 3001) { _ in }
    stageWindows.setFullDesktopMode(true)
    alivePIDs.remove(3001)
    liveIDs.remove(88)
    await stageWindows.handleApplicationTerminated(pid: 3001)
    await stageWindows.handleWindowClosed(windowID: 88, pid: 3001)
    #expect(controllerMessages.count == 1)

    // 3. stageClosed cancels placementWatch so a delayed SkyLight close event never emits windowClosed.
    stageWindows.setFullDesktopMode(false)
    alivePIDs = [4001]
    liveIDs = [99]
    await stageWindows.show(window: 99, of: 4001) { _ in }
    stageWindows.stageClosed()
    activeEventStream?.yield(.closed(99))
    try? await Task.sleep(for: .milliseconds(30))
    #expect(controllerMessages.count == 1)
  }
}
