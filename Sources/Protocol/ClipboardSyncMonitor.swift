import Foundation
import os
import UIKit

private let clipboardMonitorLog = Logger(subsystem: "com.veil.client", category: "Clipboard")

@MainActor
public protocol PasteboardAccessing: AnyObject {
  var changeCount: Int { get }
  var string: String? { get set }
}

@MainActor
public final class SystemPasteboardAccessor: PasteboardAccessing {
  public static let shared = SystemPasteboardAccessor()

  private init() {}

  public var changeCount: Int {
    UIPasteboard.general.changeCount
  }

  public var string: String? {
    get { UIPasteboard.general.string }
    set { UIPasteboard.general.string = newValue }
  }
}

/// Polls local `UIPasteboard.general.changeCount` while the session is ready, the app is active in the foreground,
/// and automatic sync is enabled, while guarding against echo loops when applying remote clipboard pushes.
@MainActor
public final class ClipboardSyncMonitor {
  public static let maxClipboardUTF8Bytes = 262_144
  public static let defaultPollIntervalSeconds: TimeInterval = 0.75

  private let pasteboard: any PasteboardAccessing
  private let isAppActive: @MainActor () -> Bool
  private let pollIntervalSeconds: TimeInterval

  public var onSendLocalClipboard: (@MainActor (String) -> Void)?

  public private(set) var isSessionReady: Bool = false
  public private(set) var isEnabled: Bool
  public private(set) var isTimerRunning: Bool = false
  public private(set) var lastKnownLocalChangeCount: Int
  public private(set) var lastRemoteAppliedText: String?
  public private(set) var lastSentText: String?

  nonisolated(unsafe) private var pollTimer: Timer?
  nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []

  public init(
    pasteboard: any PasteboardAccessing = SystemPasteboardAccessor.shared,
    isAppActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
    pollIntervalSeconds: TimeInterval = ClipboardSyncMonitor.defaultPollIntervalSeconds,
    isEnabled: Bool = true,
    observeLifecycleNotifications: Bool = true,
    onSendLocalClipboard: (@MainActor (String) -> Void)? = nil
  ) {
    self.pasteboard = pasteboard
    self.isAppActive = isAppActive
    self.pollIntervalSeconds = max(0.05, pollIntervalSeconds)
    self.isEnabled = isEnabled
    self.lastKnownLocalChangeCount = pasteboard.changeCount
    self.onSendLocalClipboard = onSendLocalClipboard

    if observeLifecycleNotifications {
      let center = NotificationCenter.default
      observers.append(
        center.addObserver(
          forName: UIApplication.didBecomeActiveNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.handleDidBecomeActive()
          }
        }
      )
      observers.append(
        center.addObserver(
          forName: UIApplication.didEnterBackgroundNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.handleDidEnterBackground()
          }
        }
      )
    }
  }

  deinit {
    pollTimer?.invalidate()
    pollTimer = nil
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  public func setSessionReady(_ ready: Bool) {
    if ready == isSessionReady {
      if ready {
        updateTimerState()
      }
      return
    }
    isSessionReady = ready
    if ready {
      lastKnownLocalChangeCount = pasteboard.changeCount
      lastRemoteAppliedText = nil
      lastSentText = nil
      updateTimerState()
    } else {
      stopTimer()
      lastRemoteAppliedText = nil
      lastSentText = nil
    }
  }

  public func setEnabled(_ enabled: Bool) {
    guard enabled != isEnabled else { return }
    isEnabled = enabled
    if enabled {
      lastKnownLocalChangeCount = pasteboard.changeCount
      updateTimerState()
    } else {
      stopTimer()
    }
  }

  public func handleDidBecomeActive() {
    guard isSessionReady, isEnabled else {
      stopTimer()
      return
    }
    pollOnce()
    startTimerIfNeeded()
  }

  public func handleDidEnterBackground() {
    stopTimer()
  }

  public func noteSentText(_ text: String) {
    lastSentText = text
    lastRemoteAppliedText = nil
  }

  /// Syncs `lastKnownLocalChangeCount` after writing a non-text item (e.g. a remote clipboard image) so the next poll
  /// does not trigger a spurious iOS pasteboard read on iOS 16+.
  public func noteLocalPasteboardUpdated() {
    lastKnownLocalChangeCount = pasteboard.changeCount
  }

  /// Writes remote clipboard text into the local pasteboard with loop prevention.
  /// Returns `true` when an unsolicited push actually updated the local pasteboard.
  @discardableResult
  public func applyRemoteClipboardText(_ text: String?, isPush: Bool) -> Bool {
    guard isSessionReady else { return false }
    if isPush {
      guard isEnabled else { return false }
    }
    guard let text, !text.isEmpty else { return false }
    if isPush {
      guard text != lastRemoteAppliedText, text != lastSentText else {
        clipboardMonitorLog.notice("[clipboard] dir=remote->local event=skip_duplicate len=\(text.utf8.count)")
        return false
      }
    }
    let countBeforeWrite = pasteboard.changeCount
    pasteboard.string = text
    let countAfterWrite = pasteboard.changeCount
    lastKnownLocalChangeCount = countAfterWrite
    lastRemoteAppliedText = text
    lastSentText = nil
    clipboardMonitorLog.notice("[clipboard] dir=remote->local event=\(isPush ? "push_applied" : "fetch_applied") len=\(text.utf8.count) count=\(countBeforeWrite)->\(countAfterWrite)")
    return isPush
  }

  public func pollOnce() {
    guard isSessionReady, isEnabled, isAppActive() else { return }
    let currentChangeCount = pasteboard.changeCount
    guard currentChangeCount != lastKnownLocalChangeCount else { return }

    let previousChangeCount = lastKnownLocalChangeCount
    // Record changeCount before reading `.string` so an iOS 16+ paste denial (`nil`) is not retried repeatedly.
    lastKnownLocalChangeCount = currentChangeCount

    guard let text = pasteboard.string else {
      lastRemoteAppliedText = nil
      lastSentText = nil
      clipboardMonitorLog.notice("[clipboard] dir=local->remote event=skip_nil count=\(previousChangeCount)->\(currentChangeCount)")
      return
    }
    guard !text.isEmpty else {
      clipboardMonitorLog.notice("[clipboard] dir=local->remote event=skip_empty")
      return
    }
    let byteCount = text.utf8.count
    guard byteCount <= Self.maxClipboardUTF8Bytes else {
      clipboardMonitorLog.notice("[clipboard] dir=local->remote event=skip_too_large len=\(byteCount)")
      return
    }
    guard text != lastRemoteAppliedText, text != lastSentText else {
      clipboardMonitorLog.notice("[clipboard] dir=local->remote event=skip_duplicate len=\(byteCount)")
      return
    }

    lastSentText = text
    lastRemoteAppliedText = nil
    clipboardMonitorLog.notice("[clipboard] dir=local->remote event=send len=\(byteCount)")
    onSendLocalClipboard?(text)
  }

  private func updateTimerState() {
    if isSessionReady, isEnabled, isAppActive() {
      startTimerIfNeeded()
    } else {
      stopTimer()
    }
  }

  private func startTimerIfNeeded() {
    guard pollTimer == nil else { return }
    let timer = Timer(timeInterval: pollIntervalSeconds, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.pollOnce()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    pollTimer = timer
    isTimerRunning = true
  }

  private func stopTimer() {
    pollTimer?.invalidate()
    pollTimer = nil
    isTimerRunning = false
  }
}
