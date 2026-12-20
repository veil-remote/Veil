import CoreGraphics
import Darwin
import Foundation
import PinnaceHostKit
import PinnaceProtocol
import Testing

@Suite("UpstreamPortBatch2")
nonisolated struct UpstreamPortBatch2Tests {
  @Test("TurnURLFilter drops dead Cloudflare UDP 443 and non-UDP URLs while keeping UDP 3478")
  func filterTurnURLs() {
    let input = [
      "turn:turn.cloudflare.com:3478?transport=udp",
      "turn:turn.cloudflare.com:443?transport=udp",
      "turn:turn.cloudflare.com:443",
      "turn:turn.cloudflare.com:3478?transport=tcp",
      "turns:turn.cloudflare.com:5349?transport=tcp",
      "turns:turn.cloudflare.com:443?transport=tcp",
      "stun:stun.cloudflare.com:3478",
    ]
    #expect(TurnURLFilter.filter(input) == ["turn:turn.cloudflare.com:3478?transport=udp"])
  }

  @Test("VirtualDisplay serialOrder wraps across 1...4 and normalizes invalid starts")
  func virtualDisplaySerialOrder() {
    #expect(VirtualDisplay.serialOrder(startingAt: 0) == [1, 2, 3, 4])
    #expect(VirtualDisplay.serialOrder(startingAt: 1) == [1, 2, 3, 4])
    #expect(VirtualDisplay.serialOrder(startingAt: 2) == [2, 3, 4, 1])
    #expect(VirtualDisplay.serialOrder(startingAt: 3) == [3, 4, 1, 2])
    #expect(VirtualDisplay.serialOrder(startingAt: 4) == [4, 1, 2, 3])
    #expect(VirtualDisplay.serialOrder(startingAt: 99) == [1, 2, 3, 4])
  }

  @Test("VirtualDisplay fit scales down uniformly without upscaling and preserves aspect ratio")
  func virtualDisplayFit() {
    #expect(
      VirtualDisplay.fit(DisplaySize(width: 1200, height: 800), within: DisplaySize(width: 1920, height: 1080))
        == DisplaySize(width: 1200, height: 800)
    )
    #expect(
      VirtualDisplay.fit(DisplaySize(width: 3840, height: 2160), within: DisplaySize(width: 1920, height: 1080))
        == DisplaySize(width: 1920, height: 1080)
    )
    #expect(
      VirtualDisplay.fit(DisplaySize(width: 1200, height: 2400), within: DisplaySize(width: 1000, height: 1000))
        == DisplaySize(width: 500, height: 1000)
    )
  }

  @Test("TargetApp blocks invalid PIDs and the host's own PID while allowing guest PIDs")
  func targetAppAllowsPID() {
    let selfPID = getpid()
    #expect(!TargetApp.allows(pid: 0))
    #expect(!TargetApp.allows(pid: -1))
    #expect(!TargetApp.allows(pid: selfPID))
    #expect(TargetApp.allows(pid: selfPID == 1 ? 2 : 1))
  }

  @MainActor
  @Test("StageWindows restoreAll restores placed and unplaced on-stage windows without duplicates")
  func stageWindowsRestoreAllIncludesUnplacedStageWindows() async {
    let stageBounds = CGRect(x: 4000, y: 0, width: 1200, height: 800)
    let placed = WindowPlacement(
      processIdentifier: 501,
      windowID: 101,
      frame: CGRect(x: 100, y: 100, width: 800, height: 600)
    )
    let unplacedOnStage = WindowPlacement(
      processIdentifier: 502,
      windowID: 202,
      frame: nil
    )
    var restoredIDs: [CGWindowID] = []
    let env = StageWindows.Environment(
      isProcessRunning: { _ in true },
      runningPIDsForAppPath: { _ in [] },
      allWindowIDs: { [101, 202] },
      isWindowOnScreen: { _ in true },
      windowFrame: { _ in nil },
      windowMinimumSize: { _ in nil },
      pressDockMenuItem: { _, _ in },
      frontmostStandardWindow: { nil },
      windowEvents: { _ in AsyncStream { $0.finish() } },
      windowEventsWithTimeout: { _, _ in AsyncStream { $0.finish() } },
      isOnStage: { _, _ in true },
      showWindow: { _, _, _ in placed },
      fillWindow: { _, _, _ in nil },
      titleBarButtons: { _ in nil },
      windowsShown: { bounds in
        #expect(bounds == stageBounds)
        // Includes duplicate of placed (101) plus unplaced window (202).
        return [placed, unplacedOnStage]
      },
      restoreWindow: { entry, _ in
        restoredIDs.append(entry.windowID)
      }
    )
    let fakeStage = FakeStageDisplay(id: 77, area: stageBounds)
    let stageWindows = StageWindows(
      stage: { fakeStage },
      tellController: { _ in },
      onDisplayChanged: {},
      onPlaced: {},
      onTargetPending: {},
      onTargetWindow: { _ in },
      onDockMenuPressed: { _, _ in },
      onActiveWindowDisappeared: {},
      environment: env
    )
    await stageWindows.show(window: 101, of: 501, reply: { _ in })
    let count = await stageWindows.restoreAll(offStage: stageBounds)
    #expect(count == 2)
    #expect(restoredIDs == [101, 202])
  }

  @MainActor
  @Test("FocusWatcher supports repeated start/stop cycles without crashing or leaking tasks")
  func focusWatcherStartStopIdempotent() async {
    let watcher = FocusWatcher { _ in }
    watcher.start()
    watcher.start()
    await watcher.stop().value
    await watcher.stop().value
    watcher.start()
    await watcher.stop().value
  }
}

@MainActor
private final class FakeStageDisplay: StageDisplay {
  let id: CGDirectDisplayID
  var area: CGRect
  var pointScale: Double = 2

  init(id: CGDirectDisplayID, area: CGRect) {
    self.id = id
    self.area = area
  }

  func fit(_ size: CGSize) async -> Bool { false }
}
