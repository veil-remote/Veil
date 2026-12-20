import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OSLog
import PinnaceHostKit
import PinnaceProtocol

private let log = Logger.host("LauncherSync")

/// Normalized snapshot key used for change-only `.launcher(contents:)` broadcasts.
nonisolated struct LauncherDigest: Equatable, Hashable, Sendable {
  struct WindowKey: Equatable, Hashable, Sendable {
    var id: UInt32
    var pid: Int32
    var title: String
    var appName: String
    var appPath: String?
    var width: Int
    var height: Int
  }

  struct DockKey: Equatable, Hashable, Sendable {
    var path: String
    var name: String
    var isRunning: Bool
    var badge: String?
  }

  var windows: [WindowKey]
  var dock: [DockKey]
  var apps: [LauncherApp]
  var notice: String?

  init(contents: LauncherContents) {
    self.windows = contents.windows.map {
      WindowKey(
        id: $0.id,
        pid: $0.pid,
        title: $0.title,
        appName: $0.appName,
        appPath: $0.appPath,
        width: Int($0.width.rounded()),
        height: Int($0.height.rounded())
      )
    }
    self.dock = contents.dock.map {
      DockKey(
        path: $0.path,
        name: $0.name,
        isRunning: $0.isRunning,
        badge: $0.badge
      )
    }
    self.apps = contents.apps
    self.notice = contents.notice
  }
}

/// Reason an event-driven launcher refresh was requested.
nonisolated enum LauncherRefreshReason: Sendable, Equatable {
  case appTerminated(pid_t)
  case appLaunched(pid_t)
  case appVisibilityChanged(pid_t)
  case windowClosed(CGWindowID)
  case windowCreated(CGWindowID)
  case axWindowChanged(pid_t)
  case stageWindowLost
  case stageWindowChanged
}

/// Condition evaluated after each snapshot refresh to cancel bounded post-action rechecks early.
nonisolated enum LauncherRecheckExpectation: Sendable, Equatable {
  case dockAction(appPath: String, pidsBefore: Set<pid_t>)
  case windowClosed(windowID: CGWindowID, pid: pid_t)
  case menuAction(pid: pid_t)

  func isSatisfied(
    by contents: LauncherContents,
    isProcessRunning: (pid_t) -> Bool
  ) -> Bool {
    switch self {
    case .dockAction(let appPath, let pidsBefore):
      if !pidsBefore.isEmpty {
        let hasWindow = contents.windows.contains { pidsBefore.contains($0.pid) }
        let dockEntry = contents.dock.first { $0.path == appPath }
        let dockStopped = dockEntry == nil || dockEntry?.isRunning == false
        return !hasWindow && dockStopped
      }
      let hasAppWindow = contents.windows.contains { $0.appPath == appPath }
      let dockStarted = contents.dock.first { $0.path == appPath }?.isRunning == true
      return hasAppWindow || dockStarted

    case .windowClosed(let windowID, _):
      return !contents.windows.contains { $0.id == windowID }

    case .menuAction(let pid):
      let hasWindow = contents.windows.contains { $0.pid == pid }
      return !hasWindow && !isProcessRunning(pid)
    }
  }
}

/// Events emitted by per-PID Accessibility window observers.
nonisolated enum AXWindowEvent: Sendable, Equatable {
  case windowCreated(pid: pid_t)
  case elementDestroyed(pid: pid_t)
}

/// Events emitted by `NSWorkspace.shared.notificationCenter`.
nonisolated enum WorkspaceAppEvent: Sendable, Equatable {
  case terminated(pid: pid_t, bundlePath: String?)
  case launched(pid: pid_t)
  case hidden(pid: pid_t)
  case unhidden(pid: pid_t)
}

/// Abstraction over per-PID `AXObserver` management so unit tests can verify registration/cleanup without IPC.
@MainActor
protocol AXWindowObserverManaging: AnyObject {
  func start(onEvent: @escaping @MainActor (AXWindowEvent) -> Void)
  func sync(pids: Set<pid_t>)
  func remove(pid: pid_t)
  func removeAll()
}

/// Manages one `AXObserver` per tracked app PID strictly on the main run loop while sessions are active.
@MainActor
final class LiveAXWindowObserverPool: AXWindowObserverManaging {
  private var onEvent: (@MainActor (AXWindowEvent) -> Void)?
  private var desiredPIDs: Set<pid_t> = []
  private var observers: [pid_t: AXObserver] = [:]
  private var pending: [pid_t: Task<Void, Never>] = [:]
  private let isTrusted: () -> Bool

  init(isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() }) {
    self.isTrusted = isTrusted
  }

  isolated deinit {
    removeAll()
  }

  func start(onEvent: @escaping @MainActor (AXWindowEvent) -> Void) {
    self.onEvent = onEvent
  }

  func sync(pids: Set<pid_t>) {
    desiredPIDs = pids
    let stalePending = pending.keys.filter { !pids.contains($0) }
    for pid in stalePending {
      pending.removeValue(forKey: pid)?.cancel()
    }
    let staleObservers = observers.keys.filter { !pids.contains($0) }
    for pid in staleObservers {
      detachObserver(for: pid)
    }

    guard onEvent != nil, isTrusted() else { return }

    // C function pointer capturing nothing; invoked on the main run loop after `CFRunLoopAddSource`.
    nonisolated(unsafe) let callback: AXObserverCallback = { _, element, notification, context in
      guard let context else { return }
      var pid: pid_t = 0
      guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return }
      let notifName = notification as String
      var destroyedRole: String?
      if notifName == kAXUIElementDestroyedNotification {
        var rawRole: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &rawRole) == .success {
          destroyedRole = rawRole as? String
        }
      }
      MainActor.assumeIsolated {
        let pool = Unmanaged<LiveAXWindowObserverPool>.fromOpaque(context).takeUnretainedValue()
        guard let handler = pool.onEvent, pool.desiredPIDs.contains(pid) else { return }
        switch notifName {
        case kAXWindowCreatedNotification:
          handler(.windowCreated(pid: pid))
        case kAXUIElementDestroyedNotification:
          // Ignore non-window destroyed elements (buttons, menus, tooltips) when their role is readable.
          if let role = destroyedRole,
             role != kAXWindowRole,
             role != kAXSheetRole,
             role != kAXUnknownRole {
            return
          }
          handler(.elementDestroyed(pid: pid))
        default:
          break
        }
      }
    }

    let context = PoolContext(pool: self)
    for pid in pids where pid > 0 && observers[pid] == nil && pending[pid] == nil {
      pending[pid] = Task { [weak self] in
        let created = await makeWindowObserver(of: pid, callback: callback, context: context)
        guard let self else { return }
        self.pending.removeValue(forKey: pid)
        guard !Task.isCancelled,
              self.onEvent != nil,
              self.desiredPIDs.contains(pid),
              self.observers[pid] == nil,
              let created
        else { return }
        self.observers[pid] = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
      }
    }
  }

  func remove(pid: pid_t) {
    desiredPIDs.remove(pid)
    pending.removeValue(forKey: pid)?.cancel()
    detachObserver(for: pid)
  }

  func removeAll() {
    onEvent = nil
    desiredPIDs.removeAll()
    for (_, task) in pending {
      task.cancel()
    }
    pending.removeAll()
    let allPIDs = Array(observers.keys)
    for pid in allPIDs {
      detachObserver(for: pid)
    }
  }

  private func detachObserver(for pid: pid_t) {
    guard let observer = observers.removeValue(forKey: pid) else { return }
    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
  }
}

private nonisolated struct PoolContext: @unchecked Sendable {
  let pointer: UnsafeMutableRawPointer

  @MainActor
  init(pool: LiveAXWindowObserverPool) {
    pointer = Unmanaged.passUnretained(pool).toOpaque()
  }
}

@concurrent
private func makeWindowObserver(
  of processIdentifier: pid_t,
  callback: AXObserverCallback,
  context: PoolContext
) async -> AXObserver? {
  var created: AXObserver?
  guard AXObserverCreate(processIdentifier, callback, &created) == .success, let created else {
    return nil
  }
  let app = AXUIElementCreateApplication(processIdentifier)
  AXUIElementSetMessagingTimeout(app, 1)
  AXObserverAddNotification(created, app, kAXWindowCreatedNotification as CFString, context.pointer)
  AXObserverAddNotification(created, app, kAXUIElementDestroyedNotification as CFString, context.pointer)
  return created
}

/// Event-driven coordinator that keeps connected clients' launcher window lists and running Dock statuses fresh
/// without constant polling. Uses existing v0.1.4 `ControlResponse.launcher(contents:)` frames only.
@MainActor
final class LauncherSyncMonitor {
  struct Hooks {
    var fetchContents: (_ cachedApps: [LauncherApp]?) async -> LauncherContents
    var sendControl: @Sendable (ControlResponse, UUID) -> Void
    var onApplicationTerminated: @MainActor (_ pid: pid_t, _ bundlePath: String?) async -> Void
    var onWindowClosed: @MainActor (_ windowID: CGWindowID) async -> Void
    var onSnapshotRefreshed: @MainActor (_ contents: LauncherContents) async -> Void
    var activeStageWindowPID: @MainActor () -> pid_t?
    var isProcessRunning: @MainActor (pid_t) -> Bool
    var workspaceEvents: () -> AsyncStream<WorkspaceAppEvent>
    var windowServerEvents: (Set<CGWindowID>) -> AsyncStream<WindowServerEvent>
    var axObserverPool: any AXWindowObserverManaging

    static func live(
      launcher: AppLauncher,
      sendControl: @escaping @Sendable (ControlResponse, UUID) -> Void,
      onApplicationTerminated: @escaping @MainActor (_ pid: pid_t, _ bundlePath: String?) async -> Void,
      onWindowClosed: @escaping @MainActor (_ windowID: CGWindowID) async -> Void,
      onSnapshotRefreshed: @escaping @MainActor (_ contents: LauncherContents) async -> Void,
      activeStageWindowPID: @escaping @MainActor () -> pid_t?
    ) -> Hooks {
      Hooks(
        fetchContents: { cachedApps in
          await launcher.contents(cachedApps: cachedApps)
        },
        sendControl: sendControl,
        onApplicationTerminated: onApplicationTerminated,
        onWindowClosed: onWindowClosed,
        onSnapshotRefreshed: onSnapshotRefreshed,
        activeStageWindowPID: activeStageWindowPID,
        isProcessRunning: { pid in
          guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
          return !app.isTerminated
        },
        workspaceEvents: {
          LauncherSyncMonitor.liveWorkspaceEvents()
        },
        windowServerEvents: { watchedIDs in
          WindowServer.events(watching: watchedIDs)
        },
        axObserverPool: LiveAXWindowObserverPool()
      )
    }
  }

  private nonisolated enum RefreshAction: Sendable {
    case seedBaseline(epoch: UInt64)
    case refresh(epoch: UInt64)
    case explicitFetch(
      epoch: UInt64,
      fetchID: UUID,
      sessionID: UUID,
      replyControl: @Sendable (ControlResponse) -> Void
    )
    case windowClosedReply(
      epoch: UInt64,
      fetchID: UUID,
      sessionID: UUID,
      windowID: CGWindowID,
      pid: pid_t,
      replyControl: @Sendable (ControlResponse) -> Void
    )

    var epoch: UInt64 {
      switch self {
      case .seedBaseline(let epoch),
           .refresh(let epoch),
           .explicitFetch(let epoch, _, _, _),
           .windowClosedReply(let epoch, _, _, _, _, _):
        epoch
      }
    }
  }

  private struct PendingExplicitFetch {
    var sessionID: UUID
    var continuation: CheckedContinuation<LauncherContents?, Never>
  }

  private struct RecheckEntry {
    var expectation: LauncherRecheckExpectation
    var task: Task<Void, Never>
  }

  static let defaultDebounceDelay: Duration = .milliseconds(80)
  static let defaultRecheckDelays: [Duration] = [.milliseconds(150), .milliseconds(500)]
  static let defaultAppsCacheTTL: Duration = .seconds(60)
  static let maxTrackedAXPIDs = 64

  private let hooks: Hooks
  private let debounceDelay: Duration
  private let recheckDelays: [Duration]
  private let appsCacheTTL: Duration
  private let now: () -> ContinuousClock.Instant

  private var epoch: UInt64 = 0
  private var activeSessions: Set<UUID> = []
  private var lastObservedDigest: LauncherDigest?
  private var lastSentDigestBySession: [UUID: LauncherDigest] = [:]
  private var cachedApps: [LauncherApp]?
  private var cachedAppsUpdatedAt: ContinuousClock.Instant?

  private var dispatcher: OrderedControlDispatcher<RefreshAction>?
  private var pendingExplicitFetches: [UUID: PendingExplicitFetch] = [:]
  private var debounceTask: Task<Void, Never>?
  private var recheckEntries: [UUID: RecheckEntry] = [:]

  private var workspaceTask: Task<Void, Never>?
  private var windowServerTask: Task<Void, Never>?
  private var trackedWindowIDs: Set<CGWindowID> = []
  private var trackedPIDs: Set<pid_t> = []
  private var observersActive = false

  init(
    hooks: Hooks,
    debounceDelay: Duration = LauncherSyncMonitor.defaultDebounceDelay,
    recheckDelays: [Duration] = LauncherSyncMonitor.defaultRecheckDelays,
    appsCacheTTL: Duration = LauncherSyncMonitor.defaultAppsCacheTTL,
    now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.hooks = hooks
    self.debounceDelay = debounceDelay
    self.recheckDelays = recheckDelays
    self.appsCacheTTL = appsCacheTTL
    self.now = now
  }

  isolated deinit {
    stopAll()
  }

  var isObserving: Bool { observersActive }
  var currentTrackedWindowIDs: Set<CGWindowID> { trackedWindowIDs }
  var currentTrackedPIDs: Set<pid_t> { trackedPIDs }
  var activeRecheckCount: Int { recheckEntries.count }

  func sessionConnected(id: UUID) {
    let wasEmpty = activeSessions.isEmpty
    activeSessions.insert(id)
    if wasEmpty {
      epoch &+= 1
      let currentEpoch = epoch
      lastObservedDigest = nil
      lastSentDigestBySession.removeAll()
      cachedApps = nil
      cachedAppsUpdatedAt = nil
      trackedWindowIDs.removeAll()
      trackedPIDs.removeAll()

      dispatcher = OrderedControlDispatcher<RefreshAction>(
        coalesceTrailing: { last, incoming in
          if case .refresh(let lastEpoch) = last,
             case .refresh(let incomingEpoch) = incoming,
             lastEpoch == incomingEpoch {
            return true
          }
          return false
        },
        handle: { [weak self] action in
          await self?.process(action)
        }
      )
      startObservers(for: currentEpoch)
      dispatcher?.enqueue(.seedBaseline(epoch: currentEpoch))
    }
  }

  func sessionDisconnected(id: UUID) {
    activeSessions.remove(id)
    lastSentDigestBySession.removeValue(forKey: id)
    let cancelledFetchIDs = pendingExplicitFetches.compactMap { entry in
      entry.value.sessionID == id ? entry.key : nil
    }
    for fetchID in cancelledFetchIDs {
      pendingExplicitFetches.removeValue(forKey: fetchID)?.continuation.resume(returning: nil)
    }
    if activeSessions.isEmpty {
      stopAll()
    }
  }

  func stopAll() {
    epoch &+= 1
    activeSessions.removeAll()
    lastObservedDigest = nil
    lastSentDigestBySession.removeAll()
    cachedApps = nil
    cachedAppsUpdatedAt = nil

    debounceTask?.cancel()
    debounceTask = nil

    for (_, entry) in recheckEntries {
      entry.task.cancel()
    }
    recheckEntries.removeAll()

    stopObservers()

    let pending = pendingExplicitFetches
    pendingExplicitFetches.removeAll()
    for (_, entry) in pending {
      entry.continuation.resume(returning: nil)
    }

    dispatcher?.stop()
    dispatcher = nil
  }

  func fetchExplicit(
    for sessionID: UUID,
    replyControl: @escaping @Sendable (ControlResponse) -> Void
  ) async -> LauncherContents? {
    guard activeSessions.contains(sessionID), let dispatcher else { return nil }
    let fetchID = UUID()
    let currentEpoch = epoch
    return await withCheckedContinuation { continuation in
      pendingExplicitFetches[fetchID] = PendingExplicitFetch(
        sessionID: sessionID,
        continuation: continuation
      )
      dispatcher.enqueue(.explicitFetch(
        epoch: currentEpoch,
        fetchID: fetchID,
        sessionID: sessionID,
        replyControl: replyControl
      ))
    }
  }

  func handleWindowClosedAction(
    windowID: CGWindowID,
    pid: pid_t,
    requesterSessionID: UUID,
    replyControl: @escaping @Sendable (ControlResponse) -> Void
  ) async {
    guard activeSessions.contains(requesterSessionID), let dispatcher else { return }
    let fetchID = UUID()
    let currentEpoch = epoch
    let contents = await withCheckedContinuation { (continuation: CheckedContinuation<LauncherContents?, Never>) in
      pendingExplicitFetches[fetchID] = PendingExplicitFetch(
        sessionID: requesterSessionID,
        continuation: continuation
      )
      dispatcher.enqueue(.windowClosedReply(
        epoch: currentEpoch,
        fetchID: fetchID,
        sessionID: requesterSessionID,
        windowID: windowID,
        pid: pid,
        replyControl: replyControl
      ))
    }
    guard let contents, activeSessions.contains(requesterSessionID), epoch == currentEpoch else { return }
    if contents.windows.contains(where: { $0.id == windowID }) {
      schedulePostActionRecheck(.windowClosed(windowID: windowID, pid: pid))
    }
  }

  func scheduleDebouncedRefresh(reason: LauncherRefreshReason) {
    guard !activeSessions.isEmpty, observersActive else { return }
    if debounceTask != nil {
      return
    }
    let currentEpoch = epoch
    let delay = debounceDelay
    log.debug("Scheduling launcher refresh for \(String(describing: reason), privacy: .public)")
    debounceTask = Task { @MainActor [weak self] in
      if delay > .zero {
        try? await Task.sleep(for: delay)
      }
      guard let self else { return }
      self.debounceTask = nil
      guard !Task.isCancelled, self.epoch == currentEpoch, !self.activeSessions.isEmpty else { return }
      self.dispatcher?.enqueue(.refresh(epoch: currentEpoch))
    }
  }

  func schedulePostActionRecheck(_ expectation: LauncherRecheckExpectation) {
    guard !activeSessions.isEmpty, observersActive, !recheckDelays.isEmpty else { return }
    let recheckID = UUID()
    let currentEpoch = epoch
    let delays = recheckDelays
    let task = Task { @MainActor [weak self] in
      var elapsed = Duration.zero
      for targetDelay in delays {
        let wait = targetDelay > elapsed ? (targetDelay - elapsed) : .zero
        elapsed = targetDelay
        if wait > .zero {
          try? await Task.sleep(for: wait)
        }
        guard let self,
              !Task.isCancelled,
              self.epoch == currentEpoch,
              !self.activeSessions.isEmpty,
              self.recheckEntries[recheckID] != nil
        else { return }
        self.dispatcher?.enqueue(.refresh(epoch: currentEpoch))
        await self.dispatcher?.waitUntilIdle()
        guard !Task.isCancelled,
              self.epoch == currentEpoch,
              self.recheckEntries[recheckID] != nil
        else { return }
      }
      self?.recheckEntries.removeValue(forKey: recheckID)
    }
    recheckEntries[recheckID] = RecheckEntry(expectation: expectation, task: task)
  }

  func waitUntilIdle() async {
    await dispatcher?.waitUntilIdle()
  }

  // MARK: - Ordered Execution

  private func process(_ action: RefreshAction) async {
    guard action.epoch == epoch, !activeSessions.isEmpty else {
      resumeExplicitIfPresent(for: action, contents: nil)
      return
    }

    let isExplicitFetch: Bool
    switch action {
    case .explicitFetch(_, _, let sessionID, _):
      guard activeSessions.contains(sessionID) else {
        resumeExplicitIfPresent(for: action, contents: nil)
        return
      }
      isExplicitFetch = true
    case .windowClosedReply(_, _, let sessionID, _, _, _):
      guard activeSessions.contains(sessionID) else {
        resumeExplicitIfPresent(for: action, contents: nil)
        return
      }
      isExplicitFetch = false
    case .seedBaseline, .refresh:
      isExplicitFetch = false
    }

    let appsToReuse: [LauncherApp]? = if isExplicitFetch {
      nil
    } else if let cachedApps,
              let updatedAt = cachedAppsUpdatedAt,
              now() - updatedAt < appsCacheTTL {
      cachedApps
    } else {
      nil
    }

    let contents = await hooks.fetchContents(appsToReuse)

    guard action.epoch == epoch, !activeSessions.isEmpty else {
      resumeExplicitIfPresent(for: action, contents: nil)
      return
    }

    if appsToReuse == nil {
      cachedApps = contents.apps
      cachedAppsUpdatedAt = now()
    }

    syncTrackedTargets(with: contents)
    cancelSatisfiedRechecks(with: contents)

    await hooks.onSnapshotRefreshed(contents)

    guard action.epoch == epoch, !activeSessions.isEmpty else {
      resumeExplicitIfPresent(for: action, contents: nil)
      return
    }

    let digest = LauncherDigest(contents: contents)
    let response = ControlResponse.launcher(contents: contents)

    switch action {
    case .seedBaseline:
      lastObservedDigest = digest
      for sid in activeSessions where lastSentDigestBySession[sid] == nil {
        lastSentDigestBySession[sid] = digest
      }

    case .explicitFetch(_, _, let sessionID, let replyControl):
      lastObservedDigest = digest
      if activeSessions.contains(sessionID) {
        replyControl(response)
        lastSentDigestBySession[sessionID] = digest
      }
      resumeExplicitIfPresent(for: action, contents: activeSessions.contains(sessionID) ? contents : nil)

    case .windowClosedReply(_, _, let sessionID, _, _, let replyControl):
      lastObservedDigest = digest
      let requesterActive = activeSessions.contains(sessionID)
      if requesterActive {
        replyControl(response)
        lastSentDigestBySession[sessionID] = digest
      }
      for otherID in activeSessions where otherID != sessionID {
        if lastSentDigestBySession[otherID] != digest {
          hooks.sendControl(response, otherID)
          lastSentDigestBySession[otherID] = digest
        }
      }
      resumeExplicitIfPresent(for: action, contents: requesterActive ? contents : nil)

    case .refresh:
      let previousObserved = lastObservedDigest
      lastObservedDigest = digest
      for sid in activeSessions {
        let lastSent = lastSentDigestBySession[sid]
        if lastSent == digest {
          continue
        }
        // A newly joined session observing an unchanged baseline initializes silently until something changes or it fetches.
        if lastSent == nil, previousObserved == digest {
          lastSentDigestBySession[sid] = digest
          continue
        }
        hooks.sendControl(response, sid)
        lastSentDigestBySession[sid] = digest
      }
    }
  }

  private func resumeExplicitIfPresent(for action: RefreshAction, contents: LauncherContents?) {
    let fetchID: UUID? = switch action {
    case .explicitFetch(_, let id, _, _),
         .windowClosedReply(_, let id, _, _, _, _):
      id
    case .seedBaseline, .refresh:
      nil
    }
    guard let fetchID else { return }
    pendingExplicitFetches.removeValue(forKey: fetchID)?.continuation.resume(returning: contents)
  }

  private func cancelSatisfiedRechecks(with contents: LauncherContents) {
    let satisfied = recheckEntries.compactMap { entry in
      entry.value.expectation.isSatisfied(by: contents, isProcessRunning: hooks.isProcessRunning) ? entry.key : nil
    }
    for id in satisfied {
      recheckEntries.removeValue(forKey: id)?.task.cancel()
    }
  }

  // MARK: - Observers

  private func startObservers(for currentEpoch: UInt64) {
    stopObservers()
    observersActive = true

    hooks.axObserverPool.start { [weak self] event in
      guard let self, self.epoch == currentEpoch, !self.activeSessions.isEmpty else { return }
      switch event {
      case .windowCreated(let pid), .elementDestroyed(let pid):
        self.scheduleDebouncedRefresh(reason: .axWindowChanged(pid))
      }
    }

    let workspaceStream = hooks.workspaceEvents()
    workspaceTask = Task { @MainActor [weak self] in
      for await event in workspaceStream {
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, !self.activeSessions.isEmpty else { return }
        switch event {
        case .terminated(let pid, let bundlePath):
          self.hooks.axObserverPool.remove(pid: pid)
          self.trackedPIDs.remove(pid)
          await self.hooks.onApplicationTerminated(pid, bundlePath)
          guard !Task.isCancelled, self.epoch == currentEpoch, !self.activeSessions.isEmpty else { return }
          self.scheduleDebouncedRefresh(reason: .appTerminated(pid))
        case .launched(let pid):
          self.scheduleDebouncedRefresh(reason: .appLaunched(pid))
        case .hidden(let pid), .unhidden(let pid):
          self.scheduleDebouncedRefresh(reason: .appVisibilityChanged(pid))
        }
      }
    }

    restartWindowServerStream(watching: trackedWindowIDs, epoch: currentEpoch)
  }

  private func stopObservers() {
    observersActive = false
    workspaceTask?.cancel()
    workspaceTask = nil
    windowServerTask?.cancel()
    windowServerTask = nil
    hooks.axObserverPool.removeAll()
    trackedWindowIDs.removeAll()
    trackedPIDs.removeAll()
  }

  private func syncTrackedTargets(with contents: LauncherContents) {
    let nextWindowIDs = Set(contents.windows.map(\.id))
    if nextWindowIDs != trackedWindowIDs {
      trackedWindowIDs = nextWindowIDs
      restartWindowServerStream(watching: nextWindowIDs, epoch: epoch)
    }

    let selfPID = getpid()
    var nextPIDs: Set<pid_t> = []
    if let stagePID = hooks.activeStageWindowPID(), stagePID > 0, stagePID != selfPID {
      nextPIDs.insert(stagePID)
    }
    for window in contents.windows where window.pid > 0 && window.pid != selfPID {
      if nextPIDs.count >= Self.maxTrackedAXPIDs { break }
      nextPIDs.insert(window.pid)
    }
    if nextPIDs != trackedPIDs {
      trackedPIDs = nextPIDs
      hooks.axObserverPool.sync(pids: nextPIDs)
    }
  }

  private func restartWindowServerStream(watching windowIDs: Set<CGWindowID>, epoch currentEpoch: UInt64) {
    windowServerTask?.cancel()
    let stream = hooks.windowServerEvents(windowIDs)
    windowServerTask = Task { @MainActor [weak self] in
      for await event in stream {
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, !self.activeSessions.isEmpty else { return }
        switch event {
        case .closed(let windowID):
          await self.hooks.onWindowClosed(windowID)
          guard !Task.isCancelled, self.epoch == currentEpoch, !self.activeSessions.isEmpty else { return }
          self.scheduleDebouncedRefresh(reason: .windowClosed(windowID))
        case .addedToSpace(let windowID):
          self.scheduleDebouncedRefresh(reason: .windowCreated(windowID))
        case .orderedIn, .orderedOut, .moved, .resized, .spaceChanged:
          break
        }
      }
    }
  }

  private static func liveWorkspaceEvents() -> AsyncStream<WorkspaceAppEvent> {
    let (stream, continuation) = AsyncStream<WorkspaceAppEvent>.makeStream()
    let center = NSWorkspace.shared.notificationCenter
    let names: [Notification.Name] = [
      NSWorkspace.didTerminateApplicationNotification,
      NSWorkspace.didLaunchApplicationNotification,
      NSWorkspace.didHideApplicationNotification,
      NSWorkspace.didUnhideApplicationNotification,
    ]
    let tasks = names.map { name in
      Task { @MainActor in
        for await notification in center.notifications(named: name) {
          guard !Task.isCancelled else { return }
          guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            continue
          }
          let pid = app.processIdentifier
          guard pid > 0, pid != getpid() else { continue }
          switch name {
          case NSWorkspace.didTerminateApplicationNotification:
            continuation.yield(.terminated(pid: pid, bundlePath: app.bundleURL?.path))
          case NSWorkspace.didLaunchApplicationNotification:
            continuation.yield(.launched(pid: pid))
          case NSWorkspace.didHideApplicationNotification:
            continuation.yield(.hidden(pid: pid))
          case NSWorkspace.didUnhideApplicationNotification:
            continuation.yield(.unhidden(pid: pid))
          default:
            break
          }
        }
      }
    }
    continuation.onTermination = { _ in
      for task in tasks {
        task.cancel()
      }
    }
    return stream
  }
}
