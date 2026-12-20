// Modified by VeilHost contributors (forked from PinnaceHost v0.1.4, Apache-2.0).
import AppKit
import CoreGraphics
import Foundation
import OSLog
import PinnaceHostKit
import PinnaceProtocol

private let log = Logger.host("AppLauncher")

@MainActor
protocol StageDisplay: AnyObject {
  var id: CGDirectDisplayID { get }
  var area: CGRect { get }
  var pointScale: Double { get }
  @discardableResult
  func fit(_ size: CGSize) async -> Bool
}

extension VirtualDisplay: StageDisplay {}

/// The windows shown on the stage, the display every session sees: putting one there, keeping it filling the stage,
/// following the windows it opens, and where each goes back to when the last session ends.
final class StageWindows {
  struct Environment {
    var isProcessRunning: @MainActor (pid_t) -> Bool
    var runningPIDsForAppPath: @MainActor (String) -> Set<pid_t>
    var allWindowIDs: @MainActor () -> Set<CGWindowID>
    var isWindowOnScreen: @MainActor (CGWindowID) -> Bool
    var windowFrame: @MainActor (CGWindowID) -> CGRect?
    var windowMinimumSize: @MainActor (CGWindowID) -> CGSize?
    var pressDockMenuItem: ([Int], String) async throws(MenuBarError) -> Void
    var frontmostStandardWindow: () async -> (id: CGWindowID, pid: pid_t)?
    var windowEvents: (Set<CGWindowID>) -> AsyncStream<WindowServerEvent>
    var windowEventsWithTimeout: (Set<CGWindowID>, Double) -> AsyncStream<WindowServerEvent>
    var isOnStage: (@MainActor (WindowPlacement, any StageDisplay) -> Bool)?
    var showWindow: ((CGWindowID, pid_t, @escaping AppLauncher.WindowArea) async throws(LaunchError) -> WindowPlacement)?
    var fillWindow: ((WindowPlacement, CGRect, Bool) async -> CGSize?)?
    var titleBarButtons: ((WindowPlacement) async -> [CGRect]?)?
    var windowsShown: ((CGRect) async -> [WindowPlacement])? = nil
    var restoreWindow: ((WindowPlacement, CGRect?) async -> Void)? = nil
    var dockMenuWaitTimeout: Duration = .seconds(10)
    var dockMenuPollInterval: Duration = .milliseconds(100)

    static func live(launcher: AppLauncher) -> Environment {
      Environment(
        isProcessRunning: { pid in
          guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
          return !app.isTerminated
        },
        runningPIDsForAppPath: { path in
          Set(
            NSWorkspace.shared.runningApplications
              .filter { !$0.isTerminated && $0.bundleURL?.path == path }
              .map(\.processIdentifier)
          )
        },
        allWindowIDs: { WindowServer.windowIDs() },
        isWindowOnScreen: { WindowServer.isOnScreen($0) },
        windowFrame: { WindowServer.frame(of: $0) },
        windowMinimumSize: { WindowServer.minimumSize(of: $0) },
        pressDockMenuItem: { item, path throws(MenuBarError) in
          try await DockMenuReader().press(item, ofAppAt: path)
        },
        frontmostStandardWindow: {
          guard let app = TargetApp.frontmost, app.activationPolicy == .regular,
                let focus = await launcher.focusedWindow(of: app.processIdentifier), focus.kind == .standard
          else { return nil }
          return (focus.id, app.processIdentifier)
        },
        windowEvents: { WindowServer.events(watching: $0) },
        windowEventsWithTimeout: { WindowServer.events(watching: $0, for: $1) },
        isOnStage: nil,
        showWindow: nil,
        fillWindow: nil,
        titleBarButtons: nil
      )
    }
  }

  private let launcher = AppLauncher()
  private let environment: Environment
  /// The stage, while there is one.
  private let stage: () -> (any StageDisplay)?
  /// Sends what only the operating session acts on: its window closing, or a window coming in its place.
  private let tellController: (ControlResponse) -> Void
  /// The stage's points changed to make room for a window, so every stream crops the display anew.
  private let onDisplayChanged: () -> Void
  /// A window was put on the stage, and the input focus may be on the stage with it.
  private let onPlaced: () -> Void
  /// Clears any in-flight window-settle watch when a new launch, `awaitingWindow`, resize, or close begins.
  private let onTargetPending: () -> Void
  /// Starts window-settle sampling for the window now placed on the stage.
  private let onTargetWindow: (CGWindowID) -> Void
  /// Notifies the launcher monitor after a Dock menu item is pressed so bounded rechecks catch slow quits/launches.
  private let onDockMenuPressed: (_ path: String, _ runningPIDsBefore: Set<pid_t>) -> Void
  /// Notifies the host when the active placed window disappears so focus/launcher sync can refresh immediately.
  private let onActiveWindowDisappeared: () -> Void

  /// Where the window last put on the stage came from.
  private var placement: WindowPlacement?
  /// Where the windows shown before the current one came from. They stay on the stage, behind the current one, so
  /// showing one again only brings it forward; all go back when the last session ends.
  private var kept: [WindowPlacement] = []
  /// Every window's frame just before the stage was last made. Making it brings back the windows macOS remembers on a
  /// display with its ID, and their frames from then are where they go back to.
  private var homes: [CGWindowID: CGRect] = [:]
  /// Every window that existed when the last one was put on the stage: a window not among them is new.
  private var windowsAtPlacement: Set<CGWindowID>?
  /// Another app whose window is awaited on the stage.
  private var follow: (pid: pid_t, task: Task<Void, Never>)?
  /// Launches under way, which move windows and focus themselves.
  private var launching = 0
  /// True when the active placement disappeared while `launching > 0` (for example, Dock Quit during `pressDockMenuItem`).
  private var pendingCloseRecovery = false
  /// Looks for the shown window closing, while the stage shows one.
  private var placementWatch: Task<Void, Never>?
  /// Keeps a newly shown window filling the stage while its app settles there.
  private var settling: Task<Void, Never>?
  /// Room the shown window took on the stage beyond the minimum its app lists, as its app kept it larger than that.
  /// Kept until another window is shown or the phone turns, so the stage doesn't shrink and grow again with each of
  /// its app's layouts.
  private var extraRoom = CGSize.zero
  /// The minimize, zoom and full-screen buttons of the shown window, from its top-left corner.
  private var windowButtons: [CGRect] = []
  /// `windowButtons` from the stage's area's top-left corner, where the window was last placed: at it, or, kept smaller
  /// by its app, further in. The phone's pointer doesn't go there.
  private(set) var titleBarButtons: [CGRect] = []

  init(
    stage: @escaping () -> (any StageDisplay)?,
    tellController: @escaping (ControlResponse) -> Void,
    onDisplayChanged: @escaping () -> Void,
    onPlaced: @escaping () -> Void,
    onTargetPending: @escaping () -> Void = {},
    onTargetWindow: @escaping (CGWindowID) -> Void = { _ in },
    onDockMenuPressed: @escaping (_ path: String, _ runningPIDsBefore: Set<pid_t>) -> Void = { _, _ in },
    onActiveWindowDisappeared: @escaping () -> Void = {},
    environment: Environment? = nil
  ) {
    self.environment = environment ?? Environment.live(launcher: launcher)
    self.stage = stage
    self.tellController = tellController
    self.onDisplayChanged = onDisplayChanged
    self.onPlaced = onPlaced
    self.onTargetPending = onTargetPending
    self.onTargetWindow = onTargetWindow
    self.onDockMenuPressed = onDockMenuPressed
    self.onActiveWindowDisappeared = onActiveWindowDisappeared
  }

  /// Whether the session is currently in full desktop mode (disables single-window forcing and tracking).
  private(set) var isFullDesktopMode = false
  /// Whether the stage shows a window.
  var showsWindow: Bool { placement != nil }

  func setFullDesktopMode(_ enabled: Bool) {
    isFullDesktopMode = enabled
    if enabled {
      onTargetPending()
      cancelFollow(uncover: false)
      placementWatch?.cancel()
      placementWatch = nil
      settling?.cancel()
      settling = nil
      pendingCloseRecovery = false
      windowsAtPlacement = nil
      windowButtons = []
      titleBarButtons = []
    } else {
      homes = WindowServer.frames()
    }
  }

  /// The `CGWindowID` of the window currently placed on the stage, when one is tracked.
  var currentWindowID: CGWindowID? {
    guard let id = placement?.windowID, id != 0 else { return nil }
    return id
  }

  /// The PID owning the window currently placed on the stage, when one is tracked.
  var currentWindowPID: pid_t? {
    placement?.processIdentifier
  }

  /// Opens the app at `path` and puts its window on the stage, replying `launched` or `launchFailed`.
  func open(appAt path: String, reply: (ControlResponse) -> Void) async {
    if isFullDesktopMode {
      do throws(LaunchError) {
        try await launcher.launchWithoutPlacing(appAt: path)
        reply(.launched)
        onPlaced()
      } catch {
        reply(.launchFailed(message: error.description))
      }
      return
    }
    await launch(reply: reply) { room throws(LaunchError) in
      try await launcher.open(appAt: path, in: room)
    }
  }

  /// Puts window `id` on the stage, replying `launched` or `launchFailed`.
  func show(window id: CGWindowID, of processIdentifier: pid_t, reply: (ControlResponse) -> Void) async {
    if isFullDesktopMode {
      do throws(LaunchError) {
        try await launcher.focusWithoutPlacing(window: id, of: processIdentifier)
        reply(.launched)
        onPlaced()
      } catch {
        reply(.launchFailed(message: error.description))
      }
      return
    }
    await launch(showing: id, reply: reply) { room throws(LaunchError) in
      if let showWindow = environment.showWindow {
        return try await showWindow(id, processIdentifier, room)
      }
      return try await launcher.show(window: id, of: processIdentifier, in: room)
    }
  }

  /// Chooses item `item` of the Dock menu of the app at `path`, replying `menuFailed` when it can't, and puts on the
  /// stage the window it brings forward within 10 s, as Parallels Desktop's Control Center or a virtual machine it
  /// resumes: a new one, or one of that app's.
  func pressDockMenuItem(_ item: [Int], ofAppAt path: String, reply: (ControlResponse) -> Void) async {
    let runningPIDsBefore = environment.runningPIDsForAppPath(path)
    if isFullDesktopMode {
      do throws(MenuBarError) {
        try await environment.pressDockMenuItem(item, path)
        onDockMenuPressed(path, runningPIDsBefore)
        onPlaced()
      } catch {
        reply(.menuFailed(message: error.description))
      }
      return
    }
    cancelFollow(uncover: false)
    onTargetPending()
    let hadPlacementBefore = (placement != nil)
    launching += 1
    var launchingDecremented = false
    let decrementLaunching = { [self] in
      guard !launchingDecremented else { return }
      launchingDecremented = true
      launching -= 1
    }
    defer { decrementLaunching() }

    let windowsBefore = environment.allWindowIDs()
    let focusBefore = await environment.frontmostStandardWindow()?.id
    do throws(MenuBarError) {
      try await environment.pressDockMenuItem(item, path)
    } catch {
      decrementLaunching()
      reply(.menuFailed(message: error.description))
      await recoverIfPlacementLost(hadPlacementBefore: hadPlacementBefore)
      return
    }
    onDockMenuPressed(path, runningPIDsBefore)

    let start = ContinuousClock.now
    while ContinuousClock.now - start < environment.dockMenuWaitTimeout {
      guard !Task.isCancelled, !isFullDesktopMode, stage() != nil else { break }
      if !runningPIDsBefore.isEmpty && runningPIDsBefore.allSatisfy({ !environment.isProcessRunning($0) }) {
        for pid in runningPIDsBefore {
          await handleApplicationTerminated(pid: pid)
        }
        break
      }
      try? await Task.sleep(for: environment.dockMenuPollInterval)
      guard !Task.isCancelled, !isFullDesktopMode, stage() != nil else { break }
      if !runningPIDsBefore.isEmpty && runningPIDsBefore.allSatisfy({ !environment.isProcessRunning($0) }) {
        for pid in runningPIDsBefore {
          await handleApplicationTerminated(pid: pid)
        }
        break
      }
      guard let focus = await environment.frontmostStandardWindow(), focus.id != focusBefore, focus.id != placement?.windowID
      else { continue }
      let app = NSRunningApplication(processIdentifier: focus.pid)
      guard !windowsBefore.contains(focus.id) || app?.bundleURL?.path == path else { continue }
      decrementLaunching()
      pendingCloseRecovery = false
      reply(.awaitingWindow(appName: app?.localizedName ?? ""))
      return await show(window: focus.id, of: focus.pid, reply: reply)
    }

    decrementLaunching()
    await recoverIfPlacementLost(hadPlacementBefore: hadPlacementBefore)
  }

  /// Self-heals stage state when a process terminates (e.g. Dock Quit, Cmd+Q, Menu Bar Quit, or crash).
  func handleApplicationTerminated(pid: pid_t) async {
    kept.removeAll { $0.processIdentifier == pid }
    let activeMatchesPID = placement?.processIdentifier == pid
    if follow?.pid == pid {
      cancelFollow(uncover: !activeMatchesPID && placement != nil)
    }
    guard !isFullDesktopMode, activeMatchesPID else { return }
    await handlePlacedWindowLost()
  }

  /// Self-heals stage state when a specific window closes (e.g. Cmd+W, red close button, or `closeWindow`).
  func handleWindowClosed(windowID: CGWindowID, pid: pid_t? = nil) async {
    kept.removeAll { $0.windowID == windowID }
    guard !isFullDesktopMode, let placed = placement, placed.windowID == windowID else { return }
    if let pid, placed.processIdentifier != pid { return }
    await handlePlacedWindowLost()
  }

  /// Reconciles tracked stage windows against a fresh CoreGraphics snapshot so missed SkyLight 804 events self-heal.
  func reconcileActiveWindow(liveWindowIDs: Set<CGWindowID>, isProcessRunning: ((pid_t) -> Bool)? = nil) async {
    let checkRunning = isProcessRunning ?? environment.isProcessRunning
    kept.removeAll { placed in
      !checkRunning(placed.processIdentifier) || (placed.windowID != 0 && !liveWindowIDs.contains(placed.windowID))
    }
    if let followPID = follow?.pid, !checkRunning(followPID) {
      let activeMatchesFollow = placement?.processIdentifier == followPID
      cancelFollow(uncover: !activeMatchesFollow && placement != nil)
    }
    guard !isFullDesktopMode, let placed = placement else { return }
    let processAlive = checkRunning(placed.processIdentifier)
    let windowAlive = placed.windowID == 0 || liveWindowIDs.contains(placed.windowID)
    if !processAlive || !windowAlive {
      await handlePlacedWindowLost()
    }
  }

  /// The stage is about to be made: the windows' frames now are where those macOS brings onto it go back to.
  func stageWillBeMade() {
    homes = WindowServer.frames()
  }

  /// Stops post-launch settling and clears earlier room overrides before the stage itself changes size, so window events
  /// emitted mid-resize don't race against the new geometry.
  func stageWillResize() {
    guard !isFullDesktopMode else { return }
    onTargetPending()
    settling?.cancel()
    settling = nil
    extraRoom = .zero
  }

  /// The stage took a new size at its own scale again, which the shown window and any focused auxiliary panel follow.
  func stageResized() async {
    guard !isFullDesktopMode else { return }
    await fitPlacedWindow(resized: true)
    guard let placement, placement.windowID != 0 else { return }
    if windowButtons.isEmpty {
      windowButtons = await launcher.titleBarButtons(of: placement) ?? []
      placeButtons()
    }
    if let area = stage()?.area,
       let focus = await launcher.focusedWindow(of: placement.processIdentifier),
       focus.kind == .auxiliary, let frame = focus.frame,
       frame.width > 0, frame.height > 0, !area.insetBy(dx: -2, dy: -2).contains(frame) {
      await launcher.fitAuxiliary(window: focus.id, of: placement.processIdentifier, in: area)
    }
  }

  /// The last session ended and the stage is no longer shown.
  func stageClosed() {
    isFullDesktopMode = false
    onTargetPending()
    cancelFollow(uncover: false)
    placementWatch?.cancel()
    placementWatch = nil
    pendingCloseRecovery = false
    windowsAtPlacement = nil
    settling?.cancel()
    settling = nil
    extraRoom = .zero
    windowButtons = []
    titleBarButtons = []
  }

  /// Puts every window shown on the stage back where it came from — both those Host placed and any others macOS
  /// placed onto `stageBounds` — and returns how many.
  func restoreAll(offStage stageBounds: CGRect) async -> Int {
    isFullDesktopMode = false
    onTargetPending()
    cancelFollow(uncover: false)
    placementWatch?.cancel()
    placementWatch = nil
    settling?.cancel()
    settling = nil
    pendingCloseRecovery = false
    let placed = [placement].compactMap { $0 } + kept
    placement = nil
    kept = []
    windowsAtPlacement = nil
    extraRoom = .zero
    windowButtons = []
    titleBarButtons = []
    let placedIDs = Set(placed.map(\.windowID))
    let others: [WindowPlacement]
    if let windowsShown = environment.windowsShown {
      others = await windowsShown(stageBounds).filter { !placedIDs.contains($0.windowID) }
    } else if stageBounds.width > 0, stageBounds.height > 0 {
      others = await launcher.windowsShown(in: stageBounds).filter { !placedIDs.contains($0.windowID) }
    } else {
      others = []
    }
    let all = placed + others
    guard !all.isEmpty else { return 0 }
    for entry in all {
      let target = home(of: entry.windowID, offStage: stageBounds)
      if let restoreWindow = environment.restoreWindow {
        await restoreWindow(entry, target)
      } else {
        await launcher.restore(entry, to: target)
      }
    }
    return all.count
  }

  /// Runs `body` with the stage's usable area, made ready for the window it places, and replies `launched`, or
  /// `launchFailed` when either fails. The window shown before stays on the stage, unless it is `windowID`, and goes back
  /// when the last session ends.
  private func launch(
    showing windowID: UInt32? = nil,
    reply: (ControlResponse) -> Void,
    _ body: (@escaping AppLauncher.WindowArea) async throws(LaunchError) -> WindowPlacement
  ) async {
    cancelFollow(uncover: false)
    onTargetPending()
    launching += 1
    defer { launching -= 1 }
    let start = ContinuousClock.now
    let step = { (name: String) in
      log.notice("Launch: \(name, privacy: .public) at \(ContinuousClock.now - start, privacy: .public)")
    }
    do throws(LaunchError) {
      guard let stage = stage() else { throw .displayNotFound("Pinnace") }
      // The window shown before stays on the phone's display, behind the next one, until the session ends.
      if let previous = placement, previous.windowID != windowID {
        placement = nil
        // Without an ID it can't be found again anyway.
        if previous.windowID != 0 { kept.append(previous) }
      }
      extraRoom = .zero
      let placed = try await body { [self] id in
        await makeRoom(for: id)
        return stage.area
      }
      step("window \(placed.windowID) placed")
      if let frame = placed.frame { homes[placed.windowID] = frame }
      // A window shown before keeps its first placement, which still knows where it came from; so does the shown one
      // shown again.
      let earlier = kept.first { $0.windowID == placed.windowID }
      kept.removeAll { $0.windowID == placed.windowID }
      if placement == nil { placement = earlier ?? placed }
      pendingCloseRecovery = false
      watchPlacements()
      windowsAtPlacement = environment.allWindowIDs()
      // The window is on the phone's display, already filled to it, so the phone stops waiting. A window that needs more
      // room gets it after: its app is often too busy right after the move to be asked again for seconds.
      reply(.launched)
      step("launched sent")
      let targetID = (placement ?? placed).windowID
      if targetID != 0 { onTargetWindow(targetID) }
      settle()
      // An input focused before the window came over is now on the phone's display, though focus never moved.
      onPlaced()
    } catch {
      reply(.launchFailed(message: error.description))
      step("failed: \(error.description)")
    }
  }

  /// Clears the currently placed window and its cached layout/button state.
  private func clearActivePlacement() {
    onTargetPending()
    placementWatch?.cancel()
    placementWatch = nil
    settling?.cancel()
    settling = nil
    placement = nil
    windowsAtPlacement = nil
    extraRoom = .zero
    windowButtons = []
    titleBarButtons = []
  }

  private func handlePlacedWindowLost() async {
    guard !isFullDesktopMode, placement != nil else { return }
    clearActivePlacement()
    onActiveWindowDisappeared()
    if launching > 0 {
      pendingCloseRecovery = true
      return
    }
    pendingCloseRecovery = false
    await resumeUnderlyingWindow()
  }

  private func recoverIfPlacementLost(hadPlacementBefore: Bool) async {
    guard !isFullDesktopMode, stage() != nil, launching == 0 else { return }
    if pendingCloseRecovery || (hadPlacementBefore && placement == nil) {
      pendingCloseRecovery = false
      await resumeUnderlyingWindow()
    }
  }

  /// Tells the operating session when the shown window closes and nothing remains on the stage, for the phone to open
  /// its launcher; when an earlier window is still on the stage underneath, it takes over instead.
  private func watchPlacements() {
    placementWatch?.cancel()
    guard let placed = placement, placed.windowID != 0 else { return placementWatch = nil }
    let windowID = placed.windowID
    let pid = placed.processIdentifier
    if !environment.isProcessRunning(pid) {
      placementWatch = Task { @MainActor [weak self] in
        guard let self, self.placement?.windowID == windowID else { return }
        await self.handlePlacedWindowLost()
      }
      return
    }
    let events = environment.windowEvents([windowID])
    placementWatch = Task { @MainActor [weak self] in
      for await event in events where event == .closed(windowID) {
        guard let self, !Task.isCancelled, self.placement?.windowID == windowID else { return }
        await self.handlePlacedWindowLost()
        return
      }
    }
  }

  private func resumeUnderlyingWindow() async {
    guard !isFullDesktopMode, stage() != nil else { return }
    while placement == nil, launching == 0, !isFullDesktopMode, stage() != nil,
          let underlying = kept.last(where: isOnStage) {
      await show(window: underlying.windowID, of: underlying.processIdentifier) { [self] response in
        if case .launched = response { tellController(.launched) }
      }
      if placement == nil { kept.removeAll { $0.windowID == underlying.windowID } }
    }
    if placement == nil, launching == 0, !isFullDesktopMode, stage() != nil {
      tellController(.windowClosed)
    }
  }

  /// Keeps the shown window filling the stage for 15 s after it was placed, then reads its title bar buttons. Many apps
  /// lay a window out again on the display it came to, as the phone's has twice the pixels per point, which left it
  /// shorter than the display, after it had filled it; the window server tells each move and size change.
  private func settle() {
    settling?.cancel()
    windowButtons = []
    titleBarButtons = []
    guard let windowID = placement?.windowID, windowID != 0 else { return }
    // Made before the task starts, so no change is missed meanwhile.
    let events = environment.windowEventsWithTimeout([windowID], 15)
    settling = Task {
      await fitPlacedWindow()
      if let placement, placement.windowID == windowID {
        windowButtons = if let customButtons = environment.titleBarButtons {
          await customButtons(placement) ?? []
        } else {
          await launcher.titleBarButtons(of: placement) ?? []
        }
        placeButtons()
      }
      for await event in events where event == .moved(windowID) || event == .resized(windowID) {
        guard !Task.isCancelled, placement?.windowID == windowID else { return }
        await fitPlacedWindow()
      }
    }
  }

  /// Fills the shown window to the stage's area, after the stage changed size or the window was placed. When its app
  /// answers and still keeps the window larger than the area, the stage gets more points so the rest of it shows.
  private func fitPlacedWindow(resized: Bool = false) async {
    guard let stage = stage(), let placement, placement.windowID != 0 else { return }
    defer { placeButtons() }
    await makeRoom(for: placement.windowID, notify: !resized)
    let fillResult: CGSize? = if let customFill = environment.fillWindow {
      await customFill(placement, stage.area, resized)
    } else {
      await launcher.fill(placement, in: stage.area, resized: resized)
    }
    guard let kept = fillResult,
          kept.width > stage.area.width + 1 || kept.height > stage.area.height + 1
    else { return }
    log.info("Window \(placement.windowID) kept \(Int(kept.width))x\(Int(kept.height)) pt on a \(Int(stage.area.width))x\(Int(stage.area.height)) pt area; making room")
    extraRoom = CGSize(width: max(extraRoom.width, kept.width), height: max(extraRoom.height, kept.height))
    await makeRoom(for: placement.windowID, notify: !resized)
    if let customFill = environment.fillWindow {
      _ = await customFill(placement, stage.area, false)
    } else {
      await launcher.fill(placement, in: stage.area)
    }
  }

  /// Puts `titleBarButtons` where the shown window is now on the stage.
  private func placeButtons() {
    guard let area = stage()?.area, let windowID = placement?.windowID, let frame = environment.windowFrame(windowID)
    else { return titleBarButtons = [] }
    titleBarButtons = windowButtons.map { $0.offsetBy(dx: frame.minX - area.minX, dy: frame.minY - area.minY) }
  }

  /// Gives the stage's area the points window `id` needs, and no more: the phone's own size, or the smallest the window's
  /// app lets it be when that is larger, as Music's 980 pt wide window on a phone held upright, which then shows all of
  /// it, smaller. A window that fits the phone gets the phone's size back from the one before.
  private func makeRoom(for id: CGWindowID, notify: Bool = true) async {
    guard let stage = stage() else { return }
    let minimum = environment.windowMinimumSize(id) ?? .zero
    let needed = CGSize(width: max(minimum.width, extraRoom.width), height: max(minimum.height, extraRoom.height))
    guard await stage.fit(needed) else { return }
    log.info("Window \(id) needs at least \(Int(needed.width))x\(Int(needed.height)) pt; display points scaled \(stage.pointScale)")
    if notify { onDisplayChanged() }
  }

  /// Follows focus from the shown window: within the same app without covering the stream (pulling auxiliary panels such
  /// as Quick Look onto the stage if they opened elsewhere), or into another regular app when the shown window is still
  /// open on the stage.
  func focusChanged() async {
    guard !isFullDesktopMode else { return }
    guard let placed = placement, launching == 0,
          let app = NSWorkspace.shared.frontmostApplication, app != .current, app.activationPolicy == .regular
    else { return }

    if app.processIdentifier != placed.processIdentifier {
      guard follow?.pid != app.processIdentifier, isStillShowing(placed) else { return }
      cancelFollow(uncover: false)
      let pid = app.processIdentifier
      follow = (pid, Task { await awaitWindow(of: app, replacing: placed.windowID) })
      return
    }

    cancelFollow(uncover: true)
    guard let focus = await launcher.focusedWindow(of: placed.processIdentifier),
          placement?.windowID == placed.windowID, launching == 0, focus.id != placed.windowID
    else { return }

    switch focus.kind {
    case .standard where windowsAtPlacement?.contains(focus.id) == false || isStillShowing(placed):
      await show(window: focus.id, of: placed.processIdentifier, reply: tellController)
    case .auxiliary:
      if let area = stage()?.area, let frame = focus.frame,
         frame.width > 0, frame.height > 0, !area.insetBy(dx: -2, dy: -2).contains(frame) {
        await launcher.fitAuxiliary(window: focus.id, of: placed.processIdentifier, in: area)
      }
    default:
      break
    }
  }

  /// Watches `app` after it took focus from `shownID` on the stage: a new standard window comes over at once; an
  /// existing focused window (such as Safari opening a new tab) comes over after `350 ms` if no new window opens first.
  private func awaitWindow(of app: NSRunningApplication, replacing shownID: CGWindowID) async {
    let pid = app.processIdentifier
    onTargetPending()
    tellController(.awaitingWindow(appName: app.localizedName ?? ""))
    let start = ContinuousClock.now
    var reusableSince: ContinuousClock.Instant?
    while ContinuousClock.now - start < .seconds(10) || !app.isFinishedLaunching && ContinuousClock.now - start < .seconds(30) {
      if let focus = await launcher.focusedWindow(of: pid), focus.kind == .standard, focus.id != shownID {
        let isNew = windowsAtPlacement?.contains(focus.id) == false
        if isNew || reusableSince.map({ ContinuousClock.now - $0 >= .milliseconds(350) }) == true {
          follow = nil
          return await show(window: focus.id, of: pid, reply: tellController)
        }
        if app.isFinishedLaunching, reusableSince == nil { reusableSince = .now }
      } else {
        reusableSince = nil
      }
      try? await Task.sleep(for: .milliseconds(100))
      guard !Task.isCancelled, follow?.pid == pid, placement?.windowID == shownID, launching == 0 else { return }
    }
    guard !Task.isCancelled, follow?.pid == pid, placement?.windowID == shownID, launching == 0 else { return }
    follow = nil
    tellController(.noWindowOpened)
  }

  private func cancelFollow(uncover: Bool) {
    guard let active = follow else { return }
    follow = nil
    active.task.cancel()
    if uncover { tellController(.noWindowOpened) }
  }

  private func isStillShowing(_ placed: WindowPlacement) -> Bool {
    guard placed.windowID != 0,
          environment.isProcessRunning(placed.processIdentifier)
    else { return false }
    if let owner = NSRunningApplication(processIdentifier: placed.processIdentifier), owner.isHidden {
      return false
    }
    return environment.isWindowOnScreen(placed.windowID)
  }

  private func isOnStage(_ placed: WindowPlacement) -> Bool {
    guard let stage = stage() else { return false }
    if let custom = environment.isOnStage {
      return custom(placed, stage)
    }
    guard isStillShowing(placed), let frame = environment.windowFrame(placed.windowID) else {
      return false
    }
    return CGDisplayBounds(stage.id).intersects(frame.insetBy(dx: 2, dy: 2))
  }

  private func frontmostStandardWindow() async -> (id: CGWindowID, pid: pid_t)? {
    guard let app = TargetApp.frontmost, app.activationPolicy == .regular,
          let focus = await launcher.focusedWindow(of: app.processIdentifier), focus.kind == .standard
    else { return nil }
    return (focus.id, app.processIdentifier)
  }

  /// Window `id`'s home, unless it is off the Mac's own displays: off every display, or where the stage is, as for a
  /// window an app parked left of the main display to keep for later, or one left on the spare when it was taken. Nil
  /// also for a window opened on the stage.
  private func home(of id: CGWindowID, offStage stageBounds: CGRect) -> CGRect? {
    homes[id].flatMap { home in
      let center = CGPoint(x: home.midX, y: home.midY)
      var displays: UInt32 = 0
      CGGetDisplaysWithPoint(center, 0, nil, &displays)
      return displays > 0 && !stageBounds.contains(center) ? home : nil
    }
  }
}
