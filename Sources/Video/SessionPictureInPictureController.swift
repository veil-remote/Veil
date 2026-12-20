import AVFoundation
import AVKit
import CoreMedia
import os
import UIKit

private let pipLog = Logger(subsystem: "com.veil.client", category: "PiP")

/// What the app can do with Picture in Picture right now.
public enum PictureInPictureSupport: String, Sendable, Equatable {
  /// The OS or this device cannot show a picture in picture window at all.
  case unavailable
  /// A picture in picture window may be presented.
  case supported
  /// The controller could not be built (no display layer, simulator quirks); treat as `unavailable` for UI.
  case unknown
}

/// The surface the lifecycle machine needs from Picture in Picture. Everything the machine does is expressed as
/// `start()` / `stop()` plus a handful of notifications, so the whole transition matrix is testable with a fake.
@MainActor
public protocol PictureInPictureControlling: AnyObject {
  var isSupported: Bool { get }
  /// `AVPictureInPictureController.isPictureInPicturePossible` — the layer has a frame and a video track.
  var isPossible: Bool { get }
  var isActive: Bool { get }
  var isStopping: Bool { get }
  /// Live OS-level PiP state (`AVPictureInPictureController.isPictureInPictureActive`).
  var isSystemActive: Bool { get }
  /// `true` once AVKit has acknowledged stopping (`willStop` or `restoreUserInterface`).
  var isTransitioningOutOfPiP: Bool { get }
  var isPlaybackPaused: Bool { get }
  /// Whether backgrounding the app should shrink the session into the floating window on its own.
  var isAutoStartEnabled: Bool { get set }
  var onWillStart: (() -> Void)? { get set }
  var onBegan: (() -> Void)? { get set }
  var onWillStop: (() -> Void)? { get set }
  /// `restored == true` when the user tapped the "restore full screen" affordance inside the PiP window.
  var onEnded: ((_ restored: Bool) -> Void)? { get set }
  /// Always fires once AVKit finishes stopping PiP and returns the display layer to the app.
  var onDidStop: (() -> Void)? { get set }
  var onPossibleChanged: ((Bool) -> Void)? { get set }
  var onPlaybackPausedChanged: ((Bool) -> Void)? { get set }
  var onFailedToStart: ((String) -> Void)? { get set }

  @discardableResult
  func start() -> Bool
  func stop()
  func invalidatePlaybackState()
}

public extension PictureInPictureControlling {
  var isSystemActive: Bool { isActive }
  var isTransitioningOutOfPiP: Bool { isStopping }
  func invalidatePlaybackState() {}
}

/// Wraps `AVPictureInPictureController` around the session's `AVSampleBufferDisplayLayer`.
///
/// The layer keeps receiving decoded frames for as long as the session is streaming, which is exactly what
/// `AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:playbackDelegate:)` wants: PiP re-presents the
/// same layer, so there is no second decode pipeline and no resize request to the Mac.
@MainActor
public final class SessionPictureInPictureController: NSObject, PictureInPictureControlling {
  public private(set) var isSupported: Bool
  public private(set) var isActive = false
  public private(set) var isStopping = false
  public var isSystemActive: Bool { controller?.isPictureInPictureActive ?? isActive }
  public var isTransitioningOutOfPiP: Bool { didReceiveWillStop || didReportEndedForCurrentSession }
  public private(set) var isPlaybackPaused = false
  /// Render size the PiP window asked for. Recorded only — the Mac display size never follows it.
  public internal(set) var renderSize = CGSize.zero
  /// Number of times the system asked the delegate for a playable time range (diagnostics only).
  public private(set) var timeRangeRequests = 0

  public var onWillStart: (() -> Void)?
  public var onBegan: (() -> Void)?
  public var onWillStop: (() -> Void)?
  public var onEnded: ((Bool) -> Void)?
  public var onDidStop: (() -> Void)?
  public var onPossibleChanged: ((Bool) -> Void)?
  public var onPlaybackPausedChanged: ((Bool) -> Void)?
  public var onFailedToStart: ((String) -> Void)?
  /// Dedicated callback for Line 2 ~1fps PiP power-save transitions (kept separate from `SessionLifecycleCoordinator`).
  public var onPowerSaveTransition: ((Bool) -> Void)?

  public var isAutoStartEnabled: Bool {
    get { controller?.canStartPictureInPictureAutomaticallyFromInline ?? false }
    set {
      controller?.canStartPictureInPictureAutomaticallyFromInline = newValue
      controller?.invalidatePlaybackState()
    }
  }

  public var isPossible: Bool { controller?.isPictureInPicturePossible ?? false }

  private let controller: AVPictureInPictureController?
  /// `ContentSource.sampleBufferPlaybackDelegate` is weak, so the proxy must be retained here.
  private let playbackProxy: SampleBufferPlaybackProxy?
  public private(set) weak var displayLayer: AVSampleBufferDisplayLayer?
  private var possibleObservation: NSKeyValueObservation?
  private var isPendingStart = false
  private var stopRequestedWhilePendingStart = false
  private var didReportEndedForCurrentSession = false
  private var didReceiveWillStop = false
  private var isPowerSaveSignaled = false
  private var stopRetryTask: Task<Void, Never>?

  /// `nil` when the device/OS cannot do sample-buffer Picture in Picture.
  public init?(displayLayer: AVSampleBufferDisplayLayer) {
    guard AVPictureInPictureController.isPictureInPictureSupported() else { return nil }
    let proxy = SampleBufferPlaybackProxy()
    let contentSource = AVPictureInPictureController.ContentSource(
      sampleBufferDisplayLayer: displayLayer,
      playbackDelegate: proxy
    )
    let controller = AVPictureInPictureController(contentSource: contentSource)
    self.controller = controller
    self.playbackProxy = proxy
    self.displayLayer = displayLayer
    self.isSupported = true
    super.init()
    proxy.owner = self
    controller.delegate = self
    controller.canStartPictureInPictureAutomaticallyFromInline = true
    // A live Mac screen has nothing to scrub: keep only "restore" and "close" in the floating window.
    controller.requiresLinearPlayback = true
    controller.invalidatePlaybackState()
    observePossibility(of: controller)
    pipLog.debug("[pip] controller initialized for displayLayer")
  }

  /// Test seam: the mock controller's decisions are supplied by the test.
  public init(supported: Bool, controller: AVPictureInPictureController?) {
    self.controller = controller
    self.playbackProxy = nil
    self.displayLayer = nil
    self.isSupported = supported
    super.init()
    controller?.delegate = self
    controller?.requiresLinearPlayback = true
    controller?.invalidatePlaybackState()
    if let controller {
      observePossibility(of: controller)
    }
  }

  deinit {
    possibleObservation?.invalidate()
  }

  private func observePossibility(of controller: AVPictureInPictureController) {
    possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) {
      [weak self] observed, _ in
      let possible = observed.isPictureInPicturePossible
      Task { @MainActor [weak self] in
        pipLog.debug("[pip] isPictureInPicturePossible=\(possible, privacy: .public)")
        if possible {
          self?.invalidatePlaybackState()
        }
        self?.onPossibleChanged?(possible)
      }
    }
  }

  public func invalidatePlaybackState() {
    controller?.invalidatePlaybackState()
  }

  @discardableResult
  public func start() -> Bool {
    guard let controller else { return false }
    stopRequestedWhilePendingStart = false
    stopRetryTask?.cancel()
    stopRetryTask = nil
    if isActive || controller.isPictureInPictureActive {
      pipLog.debug("[pip] start() ignored: already active")
      return true
    }
    if isPendingStart {
      pipLog.debug("[pip] start() skipped: start already pending")
      return true
    }
    guard controller.isPictureInPicturePossible else {
      pipLog.debug("[pip] start() rejected: isPictureInPicturePossible=false")
      return false
    }
    isPendingStart = true
    isStopping = false
    didReceiveWillStop = false
    didReportEndedForCurrentSession = false
    pipLog.notice("[pip] startPictureInPicture() requested (autoStart=\(self.isAutoStartEnabled, privacy: .public))")
    controller.startPictureInPicture()
    return true
  }

  public func stop() {
    emitPowerSaveIfNeeded(false)
    guard let controller else { return }
    let avActive = controller.isPictureInPictureActive
    if isPendingStart && !isActive && !avActive {
      stopRequestedWhilePendingStart = true
      pipLog.notice("[pip] stop() recorded while start is pending")
    }
    guard isActive || isPendingStart || avActive else {
      isStopping = false
      didReceiveWillStop = false
      stopRetryTask?.cancel()
      stopRetryTask = nil
      pipLog.debug("[pip] stop() ignored: already inactive")
      return
    }
    if isStopping {
      if avActive && !didReceiveWillStop && !didReportEndedForCurrentSession {
        pipLog.notice("[pip] stop() retrying stopPictureInPicture() because AVKit has not started stopping")
        controller.stopPictureInPicture()
        armStopRetryIfNeeded()
        return
      }
      if !avActive && !isPendingStart {
        isActive = false
        isStopping = false
        didReceiveWillStop = false
        stopRetryTask?.cancel()
        stopRetryTask = nil
        pipLog.debug("[pip] stop() cleared stale isStopping because AVKit is inactive")
        return
      }
      pipLog.debug("[pip] stop() ignored: stop already in flight")
      return
    }
    isStopping = true
    didReceiveWillStop = false
    pipLog.notice(
      "[pip] stopPictureInPicture() requested active=\(self.isActive, privacy: .public) pendingStart=\(self.isPendingStart, privacy: .public) avActive=\(avActive, privacy: .public)"
    )
    controller.stopPictureInPicture()
    armStopRetryIfNeeded()
  }

  private func armStopRetryIfNeeded() {
    stopRetryTask?.cancel()
    stopRetryTask = Task { @MainActor [weak self] in
      for delayMs in [250, 450, 600] {
        try? await Task.sleep(for: .milliseconds(delayMs))
        guard !Task.isCancelled, let self, let controller = self.controller else { return }
        guard self.isStopping else { return }
        if !controller.isPictureInPictureActive && !self.isPendingStart {
          let alreadyReportedEnded = self.didReportEndedForCurrentSession
          self.isActive = false
          self.isStopping = false
          self.didReceiveWillStop = false
          self.stopRequestedWhilePendingStart = false
          self.didReportEndedForCurrentSession = false
          self.markPlaybackPaused(false)
          self.emitPowerSaveIfNeeded(false)
          pipLog.notice("[pip] stop watchdog reconciled inactive AVKit state")
          if !alreadyReportedEnded {
            self.onEnded?(false)
          }
          self.onDidStop?()
          return
        }
        if self.didReceiveWillStop || self.didReportEndedForCurrentSession {
          return
        }
        if controller.isPictureInPictureActive && UIApplication.shared.applicationState == .active {
          pipLog.notice("[pip] stop watchdog retrying stopPictureInPicture() in active foreground")
          controller.stopPictureInPicture()
        }
      }
      guard !Task.isCancelled, let self, let controller = self.controller else { return }
      if self.isStopping && !self.didReceiveWillStop && !self.didReportEndedForCurrentSession {
        // Never leave isStopping wedged forever if AVKit ignored or dropped the stop request.
        self.isStopping = false
        if !controller.isPictureInPictureActive && !self.isPendingStart {
          self.isActive = false
          self.emitPowerSaveIfNeeded(false)
          self.onEnded?(false)
          self.onDidStop?()
        }
      }
    }
  }

  fileprivate func markPlaybackPaused(_ paused: Bool) {
    guard paused != isPlaybackPaused else { return }
    isPlaybackPaused = paused
    pipLog.notice("[pip] playbackPaused=\(paused, privacy: .public)")
    controller?.invalidatePlaybackState()
    onPlaybackPausedChanged?(paused)
  }

  fileprivate func emitPowerSaveIfNeeded(_ enabled: Bool) {
    guard isPowerSaveSignaled != enabled else { return }
    isPowerSaveSignaled = enabled
    onPowerSaveTransition?(enabled)
  }

  fileprivate func playableTimeRange() -> CMTimeRange {
    timeRangeRequests += 1
    // A live stream has no duration: a finite range would make AVKit draw a countdown that never ends.
    return CMTimeRange(start: .zero, duration: .positiveInfinity)
  }
}

// MARK: - AVPictureInPictureControllerDelegate

extension SessionPictureInPictureController: AVPictureInPictureControllerDelegate {
  public nonisolated func pictureInPictureControllerWillStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    let avActive = pictureInPictureController.isPictureInPictureActive
    let avPossible = pictureInPictureController.isPictureInPicturePossible
    MainActor.assumeIsolated {
      isPendingStart = true
      isStopping = false
      didReceiveWillStop = false
      didReportEndedForCurrentSession = false
      stopRetryTask?.cancel()
      stopRetryTask = nil
      pipLog.notice(
        "[pip] delegate willStartPictureInPicture avActive=\(avActive, privacy: .public) possible=\(avPossible, privacy: .public)"
      )
      onWillStart?()
    }
  }

  public nonisolated func pictureInPictureControllerDidStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    MainActor.assumeIsolated {
      isPendingStart = false
      isActive = true
      isStopping = false
      didReceiveWillStop = false
      didReportEndedForCurrentSession = false
      stopRetryTask?.cancel()
      stopRetryTask = nil
      let shouldStopImmediately = stopRequestedWhilePendingStart
      stopRequestedWhilePendingStart = false
      pipLog.notice(
        "[pip] delegate didStartPictureInPicture renderSize=\(Int(self.renderSize.width))x\(Int(self.renderSize.height)) shouldStopImmediately=\(shouldStopImmediately, privacy: .public)"
      )
      onBegan?()
      if shouldStopImmediately {
        stop()
      } else {
        emitPowerSaveIfNeeded(true)
      }
    }
  }

  public nonisolated func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: any Error
  ) {
    let message = error.localizedDescription
    MainActor.assumeIsolated {
      isPendingStart = false
      isActive = false
      isStopping = false
      didReceiveWillStop = false
      stopRequestedWhilePendingStart = false
      didReportEndedForCurrentSession = false
      stopRetryTask?.cancel()
      stopRetryTask = nil
      pipLog.error("[pip] delegate failedToStartPictureInPicture err=\(message, privacy: .public)")
      emitPowerSaveIfNeeded(false)
      onFailedToStart?(message)
    }
  }

  public nonisolated func pictureInPictureControllerWillStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    let avActive = pictureInPictureController.isPictureInPictureActive
    MainActor.assumeIsolated {
      isStopping = true
      didReceiveWillStop = true
      stopRetryTask?.cancel()
      stopRetryTask = nil
      pipLog.notice(
        "[pip] delegate willStopPictureInPicture active=\(self.isActive, privacy: .public) avActive=\(avActive, privacy: .public) paused=\(self.isPlaybackPaused, privacy: .public)"
      )
      emitPowerSaveIfNeeded(false)
      onWillStop?()
    }
  }

  public nonisolated func pictureInPictureControllerDidStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    let avActive = pictureInPictureController.isPictureInPictureActive
    let avPossible = pictureInPictureController.isPictureInPicturePossible
    MainActor.assumeIsolated {
      let alreadyReportedEnded = didReportEndedForCurrentSession
      isActive = false
      isPendingStart = false
      isStopping = false
      didReceiveWillStop = false
      stopRequestedWhilePendingStart = false
      didReportEndedForCurrentSession = false
      stopRetryTask?.cancel()
      stopRetryTask = nil
      markPlaybackPaused(false)
      invalidatePlaybackState()
      emitPowerSaveIfNeeded(false)
      pipLog.notice(
        "[pip] delegate didStopPictureInPicture alreadyReportedEnded=\(alreadyReportedEnded, privacy: .public) avActive=\(avActive, privacy: .public) possible=\(avPossible, privacy: .public)"
      )
      if !alreadyReportedEnded {
        onEnded?(false)
      }
      onDidStop?()
    }
  }

  public nonisolated func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
      completionHandler: @escaping (Bool) -> Void
  ) {
    // The session view is always mounted underneath, so "restore" just dismisses the floating window: no reconnect,
    // no display reconfiguration, and no second window to bring up.
    let avActive = pictureInPictureController.isPictureInPictureActive
    MainActor.assumeIsolated {
      isActive = false
      isPendingStart = false
      isStopping = true
      didReceiveWillStop = true
      stopRequestedWhilePendingStart = false
      stopRetryTask?.cancel()
      stopRetryTask = nil
      markPlaybackPaused(false)
      emitPowerSaveIfNeeded(false)
      pipLog.notice(
        "[pip] delegate restoreUserInterfaceForPictureInPictureStop avActive=\(avActive, privacy: .public)"
      )
      if !didReportEndedForCurrentSession {
        didReportEndedForCurrentSession = true
        onEnded?(true)
      }
    }
    completionHandler(true)
  }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

/// The playback delegate is a separate object because AVKit holds it weakly while the content source lives; it
/// forwards to the owning controller. AVKit calls these on the main thread, which is asserted rather than assumed.
final class SampleBufferPlaybackProxy: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
  weak var owner: SessionPictureInPictureController?
  /// Recorded for tests: what the floating window asked for.
  private(set) var lastRenderSize: CGSize = .zero
  private(set) var skipIntervals: [CMTime] = []
  private(set) var setPlayingCalls: [Bool] = []

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    setPlaying playing: Bool
  ) {
    setPlayingCalls.append(playing)
    pipLog.notice("[pip] playbackDelegate setPlaying=\(playing, privacy: .public)")
    let owner = self.owner
    MainActor.assumeIsolated { owner?.markPlaybackPaused(!playing) }
  }

  func pictureInPictureControllerTimeRangeForPlayback(
    _ pictureInPictureController: AVPictureInPictureController
  ) -> CMTimeRange {
    let owner = self.owner
    return MainActor.assumeIsolated {
      owner?.playableTimeRange() ?? CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
  }

  func pictureInPictureControllerIsPlaybackPaused(
    _ pictureInPictureController: AVPictureInPictureController
  ) -> Bool {
    let owner = self.owner
    return MainActor.assumeIsolated { owner?.isPlaybackPaused ?? false }
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    didTransitionToRenderSize newRenderSize: CMVideoDimensions
  ) {
    let size = CGSize(width: CGFloat(newRenderSize.width), height: CGFloat(newRenderSize.height))
    lastRenderSize = size
    pipLog.debug("[pip] playbackDelegate renderSize=\(newRenderSize.width)x\(newRenderSize.height)")
    let owner = self.owner
    MainActor.assumeIsolated { owner?.renderSize = size }
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    skipByInterval skipInterval: CMTime,
    completion completionHandler: @escaping () -> Void
  ) {
    // Live content cannot seek: acknowledge immediately so the PiP UI never sticks in "seeking".
    skipIntervals.append(skipInterval)
    completionHandler()
  }
}
