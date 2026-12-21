import AVFoundation
import CoreMedia
import CoreVideo
import os
import PinnaceProtocol
import UIKit
import VideoToolbox

private let videoLog = Logger(subsystem: "com.veil.client", category: "Video")

/// Thread-safe `CADisplayLink` driver tracking actual UIKit frame presentation ticks without blocking `deinit` in Swift 6.
private final class DisplayLinkDriver: NSObject, @unchecked Sendable {
  private let lock = NSLock()
  private var displayLink: CADisplayLink?
  private weak var boundScene: UIWindowScene?
  private var telemetry: StreamTelemetry?
  private var isPaused = false

  func setTelemetry(_ telemetry: StreamTelemetry?) {
    lock.withLock {
      self.telemetry = telemetry
    }
  }

  func setPaused(_ paused: Bool) {
    let existing: CADisplayLink? = lock.withLock {
      guard isPaused != paused else { return nil }
      isPaused = paused
      return displayLink
    }
    guard let existing else { return }
    if Thread.isMainThread {
      existing.isPaused = paused
    } else {
      DispatchQueue.main.async {
        existing.isPaused = paused
      }
    }
  }

  @MainActor
  func startOnMain() {
    restartOnMain(for: nil)
  }

  @MainActor
  func restartOnMain(for windowScene: UIWindowScene?) {
    let alreadyMatching = lock.withLock {
      displayLink != nil && boundScene === windowScene
    }
    guard !alreadyMatching else { return }

    stop()

    let link: CADisplayLink
    #if compiler(>=6.4)
    if #available(iOS 27.0, *), let sceneLink = windowScene?.displayLink(target: self, selector: #selector(onTick)) {
      link = sceneLink
    } else if let screenLink = windowScene?.screen.displayLink(withTarget: self, selector: #selector(onTick)) {
      link = screenLink
    } else {
      link = CADisplayLink(target: self, selector: #selector(onTick))
    }
    #else
    if let screenLink = windowScene?.screen.displayLink(withTarget: self, selector: #selector(onTick)) {
      link = screenLink
    } else {
      link = CADisplayLink(target: self, selector: #selector(onTick))
    }
    #endif
    link.add(to: .main, forMode: .common)
    lock.withLock {
      link.isPaused = isPaused
      displayLink = link
      boundScene = windowScene
    }
  }

  func stop() {
    let existing: CADisplayLink? = lock.withLock {
      let current = displayLink
      displayLink = nil
      boundScene = nil
      return current
    }
    guard let existing else { return }
    if Thread.isMainThread {
      existing.invalidate()
    } else {
      DispatchQueue.main.async {
        existing.invalidate()
      }
    }
  }

  @objc private func onTick() {
    let activeTelemetry = lock.withLock { telemetry }
    activeTelemetry?.recordDisplayLinkTick()
  }
}

/// Off-MainActor serial video parsing and `AVSampleBufferVideoRenderer` submission pipeline.
private final class VideoDisplayPipeline: @unchecked Sendable {
  private let parser = VideoPacketParser()
  private let decodeQueue = DispatchQueue(label: "com.veil.client.video-decode", qos: .userInteractive)
  private var renderer: AVSampleBufferVideoRenderer?
  private var _telemetry: StreamTelemetry?
  private var _qualityCollector: StreamQualityCollector?
  private let lock = NSLock()
  private var _videoDimensions: CGSize = .zero
  private var lastKeyframeRequestAt: ContinuousClock.Instant = .now - .seconds(10)
  private var _isSuspended = false
  private var _isPiPPowerSaveActive = false
  private var _isPiPHostControlledFPS = false
  private var _awaitingKeyframeAfterPiPExit = false
  private var _lastPiPDisplayedAt: ContinuousClock.Instant?
  private var _lastPiPKeyframeRequestAt: ContinuousClock.Instant = .now - .seconds(10)
  private var _pipThrottledFrames = 0
  private var _sessionSuspendedPackets = 0
  private var _totalEnqueuedFrames = 0
  private var _currentSwapchainEnqueuedFrames = 0
  private var _lastEnqueuedFrameDimensions: CGSize = .zero
  private var _lastEnqueuedFrameDate: Date?
  private var _needsPerFrameSampleCallback = false
  private var recoveryEpoch: UInt64 = 0
  private var pendingFlushEpoch: UInt64 = 0
  private var decodeAppliedEpoch: UInt64 = 0
  private var receivedSampleInCurrentRecoveryEpoch = false
  private var waitingForKeyframeLogPending = false
  private var keyframeRetryWorkItems: [DispatchWorkItem] = []

  func setNeedsPerFrameSampleCallback(_ needed: Bool) {
    lock.withLock {
      _needsPerFrameSampleCallback = needed
    }
  }

  func diagnosticsCounters() -> (
    totalEnqueued: Int,
    currentSwapchainEnqueued: Int,
    lastDimensions: CGSize,
    lastDate: Date?
  ) {
    lock.withLock {
      (
        _totalEnqueuedFrames,
        _currentSwapchainEnqueuedFrames,
        _lastEnqueuedFrameDimensions,
        _lastEnqueuedFrameDate
      )
    }
  }

  /// Packets refused because the pipeline was suspended (backgrounded).
  var sessionSuspendedPackets: Int {
    lock.withLock { _sessionSuspendedPackets }
  }

  var isSuspended: Bool {
    lock.withLock { _isSuspended }
  }

  var isPiPPowerSaveActive: Bool {
    lock.withLock { _isPiPPowerSaveActive }
  }

  var pipThrottledFrames: Int {
    lock.withLock { _pipThrottledFrames }
  }

  var onNeedsKeyframe: (@Sendable () -> Void)?
  var onDimensionsChanged: (@MainActor @Sendable (CGSize) -> Void)?
  var onFrameEnqueuedWithDimensions: (@MainActor @Sendable (CGSize) -> Void)?
  var onFrameEnqueuedWithEpoch: (@Sendable (CGSize, Bool, UInt64) -> Void)?
  var onRecoveryFrameEnqueued: (@MainActor @Sendable () -> Void)?
  var onSampleEnqueuedForRenderer: (@MainActor @Sendable (ObjectIdentifier, CGSize, Int) -> Void)?
  var onUnrecoverableRendererFailure: (@MainActor @Sendable (ObjectIdentifier) -> Void)?

  var telemetry: StreamTelemetry? {
    get { lock.withLock { _telemetry } }
    set { lock.withLock { _telemetry = newValue } }
  }

  var qualityCollector: StreamQualityCollector? {
    get { lock.withLock { _qualityCollector } }
    set { lock.withLock { _qualityCollector = newValue } }
  }

  func setPictureInPicturePowerSave(_ enabled: Bool, hostControlledFPS: Bool = false) {
    let shouldRequestKeyframe = lock.withLock { () -> Bool in
      let effectiveHostControlled = enabled && hostControlledFPS
      guard _isPiPPowerSaveActive != enabled || _isPiPHostControlledFPS != effectiveHostControlled else {
        return false
      }
      let wasHostControlled = _isPiPHostControlledFPS
      _isPiPPowerSaveActive = enabled
      _isPiPHostControlledFPS = effectiveHostControlled
      if enabled {
        _awaitingKeyframeAfterPiPExit = false
        _lastPiPDisplayedAt = .now
        _lastPiPKeyframeRequestAt = .now
        return false
      } else {
        _awaitingKeyframeAfterPiPExit = !wasHostControlled
        _lastPiPDisplayedAt = nil
        _lastPiPKeyframeRequestAt = .now - .seconds(10)
        return !_isSuspended
      }
    }
    videoLog.notice("[pip-power] Video pipeline PiP power save=\(enabled, privacy: .public) hostControlledFPS=\(hostControlledFPS, privacy: .public)")
    if shouldRequestKeyframe {
      requestKeyframeAfterRecovery()
    }
  }

  func attach(renderer: AVSampleBufferVideoRenderer) {
    lock.withLock {
      self.renderer = renderer
    }
  }

  /// Atomically swaps in a freshly recreated `AVSampleBufferVideoRenderer`, flushes the old renderer,
  /// and resets H.264/HEVC parser state so no stale-dimension frames can ever render onto the new swapchain.
  func replaceRenderer(with newRenderer: AVSampleBufferVideoRenderer, removeOldDisplayedImage: Bool = true) {
    let (oldRenderer, targetEpoch) = lock.withLock { () -> (AVSampleBufferVideoRenderer?, UInt64) in
      let previous = self.renderer
      self.renderer = newRenderer
      self._videoDimensions = .zero
      self._currentSwapchainEnqueuedFrames = 0
      self.lastKeyframeRequestAt = .now - .seconds(10)
      self.cancelKeyframeRetriesLocked()
      self.recoveryEpoch &+= 1
      self.pendingFlushEpoch &+= 1
      self.receivedSampleInCurrentRecoveryEpoch = false
      self.waitingForKeyframeLogPending = true
      return (previous, self.pendingFlushEpoch)
    }
    oldRenderer?.flush(removingDisplayedImage: removeOldDisplayedImage, completionHandler: nil)
    decodeQueue.async { [self] in
      parser.reset(waitForKeyframe: true)
      decodeAppliedEpoch = targetEpoch
    }
  }

  var videoDimensions: CGSize {
    lock.withLock { _videoDimensions }
  }

  func reset() {
    let targetEpoch = lock.withLock { () -> UInt64 in
      cancelKeyframeRetriesLocked()
      recoveryEpoch &+= 1
      pendingFlushEpoch &+= 1
      receivedSampleInCurrentRecoveryEpoch = false
      waitingForKeyframeLogPending = false
      _currentSwapchainEnqueuedFrames = 0
      _isPiPPowerSaveActive = false
      _isPiPHostControlledFPS = false
      _awaitingKeyframeAfterPiPExit = false
      _lastPiPDisplayedAt = nil
      _lastPiPKeyframeRequestAt = .now - .seconds(10)
      _pipThrottledFrames = 0
      return pendingFlushEpoch
    }
    decodeQueue.async { [self] in
      parser.reset(waitForKeyframe: true)
      decodeAppliedEpoch = targetEpoch
      let currentRenderer = lock.withLock { () -> AVSampleBufferVideoRenderer? in
        _videoDimensions = .zero
        return renderer
      }
      currentRenderer?.flush(removingDisplayedImage: true, completionHandler: nil)
    }
  }

  /// Freezes the hardware pipeline before iOS stops scheduling the app: no more `VTDecompressSession` work, no
  /// `AVSampleBufferDisplayLayer` submissions and no keyframe churn while nothing can be presented.
  func suspendForBackground() {
    let alreadySuspended = lock.withLock { () -> Bool in
      let previous = _isSuspended
      _isSuspended = true
      cancelKeyframeRetriesLocked()
      return previous
    }
    guard !alreadySuspended else { return }
    decodeQueue.async { [self] in
      parser.reset(waitForKeyframe: true)
      let currentRenderer = lock.withLock { renderer }
      currentRenderer?.flush(removingDisplayedImage: false, completionHandler: nil)
    }
    videoLog.notice("[video-lifecycle] Video pipeline suspended (background)")
  }

  /// Resumes submissions and asks for a keyframe, because the parser was rewound while suspended.
  func resumeFromBackground() {
    let wasSuspended = lock.withLock { _isSuspended }
    guard wasSuspended else { return }
    recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: true)
    videoLog.notice("[video-lifecycle] Video pipeline resumed (foreground)")
  }

  /// Unconditionally prepares the decode/render pipeline for inline foreground or post-PiP presentation,
  /// even when `isSuspended` was `false` (as during Picture in Picture).
  /// When `flushRenderer` is true, always flushes the renderer with `removingDisplayedImage: false` so the
  /// renderer's PTS timeline stays aligned after `parser.reset` rewinds PTS back to `0`.
  func recoverForForegroundOrPiP(requestKeyframe: Bool, flushRenderer: Bool = true) {
    lock.withLock {
      _isSuspended = false
      lastKeyframeRequestAt = .now - .seconds(10)
      waitingForKeyframeLogPending = true
    }
    decodeQueue.async { [self] in
      parser.reset(waitForKeyframe: true)
      lock.withLock {
        _awaitingKeyframeAfterPiPExit = false
      }
      if let currentRenderer = lock.withLock({ renderer }) {
        let unhealthy = (currentRenderer.status == .failed || currentRenderer.requiresFlushToResumeDecoding)
        if flushRenderer || unhealthy {
          let errText = currentRenderer.error?.localizedDescription ?? "none"
          videoLog.notice(
            "[video-lifecycle] Flushing renderer on recovery (flushRequested=\(flushRenderer) unhealthy=\(unhealthy)) status=\(currentRenderer.status.rawValue) requiresFlush=\(currentRenderer.requiresFlushToResumeDecoding) err=\(errText, privacy: .public)"
          )
          currentRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
        }
      }
    }
    if requestKeyframe {
      requestKeyframeAfterRecovery()
    }
  }

  /// Fires an immediate, unthrottled keyframe request and schedules short verification retries in case
  /// the first request races a quiescent screen or transient transport wake-up.
  func requestKeyframeAfterRecovery() {
    let epoch: UInt64 = lock.withLock {
      cancelKeyframeRetriesLocked()
      recoveryEpoch &+= 1
      receivedSampleInCurrentRecoveryEpoch = false
      lastKeyframeRequestAt = .now
      waitingForKeyframeLogPending = true
      return recoveryEpoch
    }
    videoLog.notice("[video-lifecycle] Requesting immediate keyframe for recovery (epoch=\(epoch))")
    onNeedsKeyframe?()

    let retryDelaysMs = [350, 900]
    let scheduledItems: [DispatchWorkItem] = retryDelaysMs.map { delayMs in
      let item = DispatchWorkItem { [weak self] in
        guard let self else { return }
        let shouldRetry = self.lock.withLock { () -> Bool in
          guard !self._isSuspended,
                self.recoveryEpoch == epoch,
                !self.receivedSampleInCurrentRecoveryEpoch
          else { return false }
          self.lastKeyframeRequestAt = .now
          return true
        }
        if shouldRetry {
          videoLog.notice("[video-lifecycle] Recovery keyframe retry after \(delayMs)ms (epoch=\(epoch))")
          self.onNeedsKeyframe?()
        }
      }
      decodeQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
      return item
    }
    lock.withLock {
      guard recoveryEpoch == epoch, !receivedSampleInCurrentRecoveryEpoch, !_isSuspended else {
        for item in scheduledItems { item.cancel() }
        return
      }
      keyframeRetryWorkItems.append(contentsOf: scheduledItems)
    }
  }

  private func cancelKeyframeRetriesLocked() {
    for item in keyframeRetryWorkItems {
      item.cancel()
    }
    keyframeRetryWorkItems.removeAll()
  }

  /// Flushes the displayed frame immediately on window switches while retaining parser/layer readiness,
  /// returning a monotonic barrier epoch so any earlier in-flight decode frame can be ignored by launch gating.
  @discardableResult
  func flushForWindowSwitch() -> UInt64 {
    let targetEpoch = lock.withLock { () -> UInt64 in
      cancelKeyframeRetriesLocked()
      recoveryEpoch &+= 1
      pendingFlushEpoch &+= 1
      receivedSampleInCurrentRecoveryEpoch = false
      waitingForKeyframeLogPending = true
      return pendingFlushEpoch
    }
    decodeQueue.async { [self] in
      parser.reset(waitForKeyframe: true)
      let currentRenderer = lock.withLock { renderer }
      if let currentRenderer {
        videoLog.notice(
          "[video-lifecycle] flushForWindowSwitch epoch=\(targetEpoch) suspended=\(self.isSuspended) status=\(currentRenderer.status.rawValue) requiresFlush=\(currentRenderer.requiresFlushToResumeDecoding)"
        )
        currentRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
      }
      decodeAppliedEpoch = targetEpoch
    }
    return targetEpoch
  }

  /// Prepares the parser, epoch gate, and renderer for a clean post-reconnect IDR resume without flashing black.
  @discardableResult
  func prepareForReconnect() -> UInt64 {
    let targetEpoch = lock.withLock { () -> UInt64 in
      cancelKeyframeRetriesLocked()
      recoveryEpoch &+= 1
      pendingFlushEpoch &+= 1
      receivedSampleInCurrentRecoveryEpoch = false
      waitingForKeyframeLogPending = true
      _videoDimensions = .zero
      lastKeyframeRequestAt = .now - .seconds(10)
      return pendingFlushEpoch
    }
    decodeQueue.async { [self] in
      parser.reset(waitForKeyframe: true)
      let currentRenderer = lock.withLock { renderer }
      if let currentRenderer {
        videoLog.notice(
          "[video-lifecycle] prepareForReconnect epoch=\(targetEpoch) suspended=\(self.isSuspended) status=\(currentRenderer.status.rawValue) requiresFlush=\(currentRenderer.requiresFlushToResumeDecoding)"
        )
        currentRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
      }
      decodeAppliedEpoch = targetEpoch
    }
    return targetEpoch
  }

  func enqueue(packet: VideoPacket, codec: VideoCodec) {
    guard !isSuspended else {
      lock.withLock { _sessionSuspendedPackets += 1 }
      return
    }
    decodeQueue.async { [self] in
      let (
        currentRenderer,
        activeTelemetry,
        activeQualityCollector,
        suspended,
        pipPowerSave,
        pipHostControlledFPS,
        awaitingPiPExitKF,
        lastPiPDisplayedAt,
        lastPiPKFReqAt
      ) = lock.withLock {
        (
          renderer,
          _telemetry,
          _qualityCollector,
          _isSuspended,
          _isPiPPowerSaveActive,
          _isPiPHostControlledFPS,
          _awaitingKeyframeAfterPiPExit,
          _lastPiPDisplayedAt,
          _lastPiPKeyframeRequestAt
        )
      }
      guard let currentRenderer, !suspended else {
        if suspended { lock.withLock { _sessionSuspendedPackets += 1 } }
        return
      }

      if pipPowerSave && !pipHostControlledFPS {
        let now = ContinuousClock.now
        let elapsedSinceDisplay = lastPiPDisplayedAt.map { now - $0 } ?? .seconds(10)
        // Decode only self-contained IDR keyframes at ~1fps during PiP; skipping P-frames avoids
        // reference chain corruption without resetting the decoder timeline.
        if !(packet.keyframe && elapsedSinceDisplay >= .milliseconds(850)) {
          lock.withLock { _pipThrottledFrames += 1 }
          activeQualityCollector?.recordPiPThrottledFrame()
          if !packet.keyframe,
             elapsedSinceDisplay >= .milliseconds(1_000),
             now - lastPiPKFReqAt >= .milliseconds(1_000)
          {
            let shouldRequest = lock.withLock { () -> Bool in
              guard _isPiPPowerSaveActive, now - _lastPiPKeyframeRequestAt >= .milliseconds(1_000) else {
                return false
              }
              _lastPiPKeyframeRequestAt = now
              return true
            }
            if shouldRequest {
              onNeedsKeyframe?()
            }
          }
          return
        }
      } else if awaitingPiPExitKF {
        if packet.keyframe {
          lock.withLock {
            _awaitingKeyframeAfterPiPExit = false
          }
        } else {
          activeQualityCollector?.recordFrameDrop()
          requestKeyframeThrottled()
          return
        }
      }

      if currentRenderer.status == .failed || currentRenderer.requiresFlushToResumeDecoding {
        let errText = currentRenderer.error?.localizedDescription ?? "none"
        videoLog.error("[video-lifecycle] Renderer failed/needsFlush status=\(currentRenderer.status.rawValue) requiresFlush=\(currentRenderer.requiresFlushToResumeDecoding) err=\(errText, privacy: .public)")
        activeTelemetry?.recordRendererFlush(error: currentRenderer.error?.localizedDescription)
        activeQualityCollector?.recordRendererFlush()
        currentRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
        parser.reset(waitForKeyframe: true)
        requestKeyframeThrottled()
        if currentRenderer.status == .failed, let failureCallback = onUnrecoverableRendererFailure {
          let rendererID = ObjectIdentifier(currentRenderer)
          Task { @MainActor in
            failureCallback(rendererID)
          }
        }
      }

      let t0 = ReceiverMetrics.monotonicNowUs()
      switch parser.parse(packet, codec: codec) {
      case .sample(let sampleBuffer, let dims):
        currentRenderer.enqueue(sampleBuffer)
        let decodedCleanly = (currentRenderer.status != .failed && !currentRenderer.requiresFlushToResumeDecoding)
        let t1 = ReceiverMetrics.monotonicNowUs()
        guard decodedCleanly else {
          let errText = currentRenderer.error?.localizedDescription ?? "none"
          videoLog.error(
            "[video-lifecycle] Renderer unhealthy after enqueue status=\(currentRenderer.status.rawValue) requiresFlush=\(currentRenderer.requiresFlushToResumeDecoding) err=\(errText, privacy: .public)"
          )
          activeTelemetry?.recordRendererFlush(error: currentRenderer.error?.localizedDescription)
          activeQualityCollector?.recordRendererFlush()
          currentRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
          parser.reset(waitForKeyframe: true)
          requestKeyframeThrottled()
          if currentRenderer.status == .failed, let failureCallback = onUnrecoverableRendererFailure {
            let rendererID = ObjectIdentifier(currentRenderer)
            Task { @MainActor in
              failureCallback(rendererID)
            }
          }
          return
        }

        let (previous, clearedRecoveryWait, swapchainEnqueuedCount, needsPerFrameSampleCallback) = lock.withLock { () -> (CGSize, Bool, Int, Bool) in
          let old = _videoDimensions
          _videoDimensions = dims
          _totalEnqueuedFrames += 1
          _currentSwapchainEnqueuedFrames += 1
          _lastEnqueuedFrameDimensions = dims
          _lastEnqueuedFrameDate = Date()
          if _isPiPPowerSaveActive {
            _lastPiPDisplayedAt = .now
          }
          let firstSinceRecovery = !receivedSampleInCurrentRecoveryEpoch
          receivedSampleInCurrentRecoveryEpoch = true
          cancelKeyframeRetriesLocked()
          let wasWaiting = waitingForKeyframeLogPending
          waitingForKeyframeLogPending = false
          return (old, firstSinceRecovery || wasWaiting, _currentSwapchainEnqueuedFrames, _needsPerFrameSampleCallback)
        }
        let enqueueUs = t1 >= t0 ? (t1 - t0) : 0
        activeTelemetry?.recordSampleEnqueued(dimensions: dims, parseEnqueueUs: enqueueUs)
        activeQualityCollector?.recordDecodedFrame(dimensions: dims, decodeEnqueueUs: enqueueUs, isKeyframe: packet.keyframe)

        if clearedRecoveryWait {
          videoLog.notice(
            "[video-lifecycle] Enqueued recovery sample keyframe=\(packet.keyframe) dims=\(Int(dims.width))x\(Int(dims.height)) status=\(currentRenderer.status.rawValue) requiresFlush=\(currentRenderer.requiresFlushToResumeDecoding)"
          )
          if let recoveryCallback = onRecoveryFrameEnqueued {
            Task { @MainActor in
              recoveryCallback()
            }
          }
        }
        let shouldNotifySampleEnqueued = swapchainEnqueuedCount <= 2
          || previous != dims
          || clearedRecoveryWait
          || needsPerFrameSampleCallback
        if shouldNotifySampleEnqueued, let enqueuedCallback = onSampleEnqueuedForRenderer {
          let rendererID = ObjectIdentifier(currentRenderer)
          Task { @MainActor in
            enqueuedCallback(rendererID, dims, swapchainEnqueuedCount)
          }
        }
        if previous != dims {
          videoLog.notice("Enqueued sample dims=\(Int(dims.width))x\(Int(dims.height)) rendererStatus=\(currentRenderer.status.rawValue) flushRequired=\(currentRenderer.requiresFlushToResumeDecoding)")
          if let callback = onDimensionsChanged {
            Task { @MainActor in
              callback(dims)
            }
          }
        }
        if let frameGateCallback = onFrameEnqueuedWithDimensions {
          Task { @MainActor in
            frameGateCallback(dims)
          }
        }
        if let epochGateCallback = onFrameEnqueuedWithEpoch {
          let frameEpoch = decodeAppliedEpoch
          let isKeyframe = packet.keyframe
          epochGateCallback(dims, isKeyframe, frameEpoch)
        }

      case .needsKeyframe:
        let shouldLogWait = lock.withLock { () -> Bool in
          let first = !waitingForKeyframeLogPending
          waitingForKeyframeLogPending = true
          return first
        }
        if shouldLogWait {
          videoLog.notice("[video-lifecycle] Waiting for keyframe (P-frame dropped, seq=\(packet.sequence))")
        }
        activeTelemetry?.recordNeedsKeyframe()
        activeQualityCollector?.recordNeedsKeyframe()
        requestKeyframeThrottled()

      case .dropped:
        activeTelemetry?.recordDropped()
        activeQualityCollector?.recordFrameDrop()
      }
    }
  }

  private func requestKeyframeThrottled() {
    let now = ContinuousClock.now
    let shouldSend = lock.withLock { () -> Bool in
      guard now - lastKeyframeRequestAt >= .milliseconds(500) else { return false }
      lastKeyframeRequestAt = now
      return true
    }
    if shouldSend {
      onNeedsKeyframe?()
    }
  }
}

/// Manages `NotificationCenter` tokens for `AVSampleBufferDisplayLayer` / `AVSampleBufferVideoRenderer`
/// without actor isolation issues during `deinit`.
private final class LayerNotificationMonitor: @unchecked Sendable {
  private let lock = NSLock()
  private var tokens: [NSObjectProtocol] = []

  func replaceTokens(_ newTokens: [NSObjectProtocol]) {
    let oldTokens = lock.withLock { () -> [NSObjectProtocol] in
      let old = tokens
      tokens = newTokens
      return old
    }
    for token in oldTokens {
      NotificationCenter.default.removeObserver(token)
    }
  }

  func removeAll() {
    replaceTokens([])
  }

  deinit {
    let existing = lock.withLock { () -> [NSObjectProtocol] in
      let old = tokens
      tokens = []
      return old
    }
    for token in existing {
      NotificationCenter.default.removeObserver(token)
    }
  }
}

/// Live layer, renderer, and frame-submission diagnostics for `VideoDisplayView`.
public struct VideoDisplayDiagnosticsSnapshot: Equatable, Sendable {
  public let isAttachedToWindow: Bool
  public let windowFrame: CGRect
  public let bounds: CGRect
  public let displayLayerFrame: CGRect
  public let displayLayerContentsScale: CGFloat
  public let displayLayerIsHidden: Bool
  public let displayLayerOpacity: Float
  public let displayLayerSuperlayerAttached: Bool
  public let displayLayerReadyForDisplay: Bool
  public let rendererStatusRawValue: Int
  public let displayLayerStatusLabel: String
  public let rendererRequiresFlush: Bool
  public let rendererErrorDescription: String?
  public let isPlaybackSuspended: Bool
  public let isRotationTailFrameActive: Bool
  public let swapchainGeneration: Int
  public let hasRenderedFrameInCurrentSwapchain: Bool
  public let totalEnqueuedFrames: Int
  public let currentSwapchainEnqueuedFrames: Int
  public let lastEnqueuedFrameDimensions: CGSize
  public let lastEnqueuedFrameDate: Date?
}

/// Hardware-backed video surface managing a recreatable `AVSampleBufferDisplayLayer` swapchain (zero third-party libraries).
public final class VideoDisplayView: UIView {
  public private(set) var displayLayer = AVSampleBufferDisplayLayer()
  private weak var retiredDisplayLayer: AVSampleBufferDisplayLayer?
  private var retiredLayerCleanupTask: Task<Void, Never>?
  private let rotationSnapshotView = UIImageView()
  public private(set) var isRotationTailFrameActive: Bool = false
  public private(set) var hasRenderedFrameInCurrentSwapchain: Bool = false
  public var isAwaitingRotationRenderedFrame: Bool = false {
    didSet {
      guard oldValue != isAwaitingRotationRenderedFrame else { return }
      syncNeedsPerFrameSampleCallback()
    }
  }
  public var onSampleRenderedInCurrentSwapchain: ((CGSize) -> Void)?
  public var onSwapchainFrameEnqueued: ((CGSize, Int) -> Void)?
  public var onDisplayLayerHealthChanged: (() -> Void)?
  /// Called whenever the presentation layer is swapped for a new one (a Picture in Picture session must be rebuilt
  /// because `AVPictureInPictureController.ContentSource` keeps the layer it was created with).
  public var onDisplayLayerReplaced: ((AVSampleBufferDisplayLayer) -> Void)?
  public private(set) var swapchainGeneration: Int = 0
  public private(set) var activeSwapchainDisplaySize: DisplaySize?
  public var expectedHostDisplaySize: DisplaySize?

  public var onNeedsKeyframe: (@Sendable () -> Void)? {
    get { pipeline.onNeedsKeyframe }
    set { pipeline.onNeedsKeyframe = newValue }
  }

  public var onVideoDimensionsChanged: (@MainActor @Sendable (CGSize) -> Void)? {
    get { pipeline.onDimensionsChanged }
    set { pipeline.onDimensionsChanged = newValue }
  }

  public var onFrameEnqueuedWithDimensions: (@MainActor @Sendable (CGSize) -> Void)? {
    get { pipeline.onFrameEnqueuedWithDimensions }
    set { pipeline.onFrameEnqueuedWithDimensions = newValue }
  }

  public var onFrameEnqueuedWithEpoch: (@Sendable (CGSize, Bool, UInt64) -> Void)? {
    get { pipeline.onFrameEnqueuedWithEpoch }
    set { pipeline.onFrameEnqueuedWithEpoch = newValue }
  }

  public var onRecoveryFrameEnqueued: (@MainActor @Sendable () -> Void)? {
    get { pipeline.onRecoveryFrameEnqueued }
    set { pipeline.onRecoveryFrameEnqueued = newValue }
  }

  public nonisolated var telemetry: StreamTelemetry? {
    get { pipeline.telemetry }
    set {
      pipeline.telemetry = newValue
      displayLinkDriver.setTelemetry(newValue)
    }
  }

  public nonisolated var qualityCollector: StreamQualityCollector? {
    get { pipeline.qualityCollector }
    set { pipeline.qualityCollector = newValue }
  }

  public nonisolated var isPictureInPicturePowerSaveActive: Bool {
    pipeline.isPiPPowerSaveActive
  }

  public nonisolated var pipThrottledFrameCount: Int {
    pipeline.pipThrottledFrames
  }

  /// Throttles display decoding to ~1fps keyframes (or relies on host-controlled 1fps when supported)
  /// and pauses CADisplayLink during PiP; restores immediately on exit.
  public func setPictureInPicturePowerSave(_ enabled: Bool, hostControlledFPS: Bool = false) {
    pipeline.setPictureInPicturePowerSave(enabled, hostControlledFPS: hostControlledFPS)
    displayLinkDriver.setPaused(enabled)
  }

  public var videoScaleMode: VideoScaleMode = .aspectFill {
    didSet {
      guard oldValue != videoScaleMode else { return }
      displayLayer.videoGravity = (videoScaleMode == .aspectFill) ? .resizeAspectFill : .resizeAspect
    }
  }

  private nonisolated let pipeline = VideoDisplayPipeline()
  private nonisolated let displayLinkDriver = DisplayLinkDriver()
  private nonisolated let layerMonitor = LayerNotificationMonitor()
  private var lastInvalidationRecoveryGeneration: Int = -1

  public override init(frame: CGRect) {
    super.init(frame: frame)
    setupInitialSwapchain()
  }

  public required init?(coder: NSCoder) {
    super.init(coder: coder)
    setupInitialSwapchain()
  }

  deinit {
    displayLinkDriver.stop()
    layerMonitor.removeAll()
  }

  private var resolvedContentsScale: CGFloat {
    if let sceneScale = window?.windowScene?.screen.scale, sceneScale >= 1.0 {
      return sceneScale
    }
    if contentScaleFactor >= 1.0 {
      return contentScaleFactor
    }
    return max(1.0, traitCollection.displayScale)
  }

  public override func didMoveToWindow() {
    super.didMoveToWindow()
    let scale = resolvedContentsScale
    let sceneRole = window?.windowScene?.session.role.rawValue ?? "none"
    videoLog.notice(
      "[video-lifecycle] didMoveToWindow hasWindow=\(self.window != nil) role=\(sceneRole, privacy: .public) bounds=\(Int(self.bounds.width))x\(Int(self.bounds.height)) scale=\(scale)"
    )
    if let window {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      displayLayer.contentsScale = scale
      displayLayer.frame = bounds
      retiredDisplayLayer?.contentsScale = scale
      retiredDisplayLayer?.frame = bounds
      CATransaction.commit()
      displayLinkDriver.restartOnMain(for: window.windowScene)
    } else {
      displayLinkDriver.stop()
    }
    onDisplayLayerHealthChanged?()
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    rotationSnapshotView.frame = bounds
    let scale = resolvedContentsScale
    let inheritedDuration = UIView.inheritedAnimationDuration
    CATransaction.begin()
    if inheritedDuration > 0.001 && !isRotationTailFrameActive {
      CATransaction.setAnimationDuration(inheritedDuration)
    } else {
      CATransaction.setDisableActions(true)
    }
    retiredDisplayLayer?.contentsScale = scale
    retiredDisplayLayer?.frame = bounds
    displayLayer.contentsScale = scale
    displayLayer.frame = bounds
    CATransaction.commit()
  }

  private func setupInitialSwapchain() {
    backgroundColor = .black
    isOpaque = true

    rotationSnapshotView.backgroundColor = .black
    rotationSnapshotView.contentMode = .scaleAspectFit
    rotationSnapshotView.clipsToBounds = true
    rotationSnapshotView.isUserInteractionEnabled = false
    rotationSnapshotView.isHidden = true
    rotationSnapshotView.alpha = 0
    rotationSnapshotView.frame = bounds
    rotationSnapshotView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(rotationSnapshotView)

    pipeline.onSampleEnqueuedForRenderer = { [weak self] enqueuedRendererID, dims, swapchainCount in
      guard let self else { return }
      self.retirePreviousLayerIfRendered(by: enqueuedRendererID)
      if enqueuedRendererID == ObjectIdentifier(self.displayLayer.sampleBufferRenderer) {
        self.hasRenderedFrameInCurrentSwapchain = true
        self.onSampleRenderedInCurrentSwapchain?(dims)
        self.onSwapchainFrameEnqueued?(dims, swapchainCount)
      }
    }
    pipeline.onUnrecoverableRendererFailure = { [weak self] failedRendererID in
      self?.handleUnrecoverableRendererFailure(for: failedRendererID)
    }
    installDisplayLayer(AVSampleBufferDisplayLayer(), incrementGeneration: false, backgroundColor: UIColor.black.cgColor)
  }

  private func handleUnrecoverableRendererFailure(for rendererID: ObjectIdentifier) {
    guard rendererID == ObjectIdentifier(displayLayer.sampleBufferRenderer) else { return }
    guard !isPlaybackSuspended else { return }
    guard lastInvalidationRecoveryGeneration != swapchainGeneration else { return }
    lastInvalidationRecoveryGeneration = swapchainGeneration
    videoLog.error("[video-lifecycle] Escalating persistent renderer failure to swapchain rebuild gen=\(self.swapchainGeneration)")
    recreateSwapchain(
      targetDisplaySize: activeSwapchainDisplaySize ?? expectedHostDisplaySize,
      force: true,
      preserveDisplayedFrame: true
    )
    pipeline.recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: false)
    onDisplayLayerHealthChanged?()
  }

  private func installDisplayLayer(
    _ newLayer: AVSampleBufferDisplayLayer,
    incrementGeneration: Bool,
    backgroundColor: CGColor,
    removeOldDisplayedImage: Bool = true
  ) {
    let scale = resolvedContentsScale
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    newLayer.frame = bounds
    newLayer.contentsScale = scale
    newLayer.videoGravity = (videoScaleMode == .aspectFill) ? .resizeAspectFill : .resizeAspect
    newLayer.backgroundColor = backgroundColor
    newLayer.preventsDisplaySleepDuringVideoPlayback = true
    if rotationSnapshotView.superview === self {
      layer.insertSublayer(newLayer, below: rotationSnapshotView.layer)
    } else {
      layer.addSublayer(newLayer)
    }
    CATransaction.commit()

    hasRenderedFrameInCurrentSwapchain = false
    displayLayer = newLayer
    observeDisplayLayerHealth(newLayer)
    onDisplayLayerReplaced?(newLayer)
    if incrementGeneration {
      swapchainGeneration += 1
      pipeline.replaceRenderer(with: newLayer.sampleBufferRenderer, removeOldDisplayedImage: removeOldDisplayedImage)
    } else {
      pipeline.attach(renderer: newLayer.sampleBufferRenderer)
    }
    onDisplayLayerHealthChanged?()
  }

  private func observeDisplayLayerHealth(_ targetLayer: AVSampleBufferDisplayLayer) {
    let targetRenderer = targetLayer.sampleBufferRenderer
    let center = NotificationCenter.default
    let handleNotification: @MainActor (String) -> Void = { [weak self, weak targetLayer] reason in
      guard let self, let targetLayer, targetLayer === self.displayLayer else { return }
      let renderer = targetLayer.sampleBufferRenderer
      let errText = renderer.error?.localizedDescription ?? "none"
      videoLog.notice(
        "[video-lifecycle] Layer notification \(reason, privacy: .public) gen=\(self.swapchainGeneration) status=\(renderer.status.rawValue) requiresFlush=\(renderer.requiresFlushToResumeDecoding) suspended=\(self.isPlaybackSuspended) err=\(errText, privacy: .public)"
      )
      guard !self.isPlaybackSuspended else {
        self.onDisplayLayerHealthChanged?()
        return
      }
      guard renderer.status == .failed || renderer.requiresFlushToResumeDecoding else {
        self.onDisplayLayerHealthChanged?()
        return
      }

      // Try in-place flush + keyframe first so healthy inline/PiP layers are not needlessly torn down.
      renderer.flush(removingDisplayedImage: false, completionHandler: nil)
      let stillFailedAfterFlush = (renderer.status == .failed || renderer.requiresFlushToResumeDecoding)
      if !stillFailedAfterFlush {
        videoLog.notice("[video-lifecycle] Layer recovered in place after \(reason, privacy: .public) flush")
        self.pipeline.recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: true)
        self.onDisplayLayerHealthChanged?()
        return
      }

      guard self.lastInvalidationRecoveryGeneration != self.swapchainGeneration else {
        self.onDisplayLayerHealthChanged?()
        return
      }
      self.lastInvalidationRecoveryGeneration = self.swapchainGeneration
      videoLog.error("[video-lifecycle] In-place flush did not clear \(reason, privacy: .public); rebuilding swapchain")
      self.recreateSwapchain(
        targetDisplaySize: self.activeSwapchainDisplaySize ?? self.expectedHostDisplaySize,
        force: true,
        preserveDisplayedFrame: true
      )
      self.pipeline.recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: false)
      self.onDisplayLayerHealthChanged?()
    }
    let handleReadyForDisplay: @MainActor () -> Void = { [weak self, weak targetLayer] in
      guard let self, let targetLayer, targetLayer === self.displayLayer else { return }
      videoLog.notice(
        "[video-lifecycle] Layer readyForDisplay=\(targetLayer.isReadyForDisplay) gen=\(self.swapchainGeneration) bounds=\(Int(self.bounds.width))x\(Int(self.bounds.height))"
      )
      self.onDisplayLayerHealthChanged?()
    }

    let tokens: [NSObjectProtocol] = [
      center.addObserver(
        forName: .AVSampleBufferDisplayLayerFailedToDecode,
        object: targetLayer,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { handleNotification("failedToDecode") }
      },
      center.addObserver(
        forName: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange,
        object: targetLayer,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { handleNotification("layerRequiresFlushDidChange") }
      },
      center.addObserver(
        forName: AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification,
        object: targetRenderer,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { handleNotification("rendererRequiresFlushDidChange") }
      },
      center.addObserver(
        forName: .AVSampleBufferDisplayLayerReadyForDisplayDidChange,
        object: targetLayer,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { handleReadyForDisplay() }
      },
    ]
    layerMonitor.replaceTokens(tokens)
  }

  private func syncNeedsPerFrameSampleCallback() {
    pipeline.setNeedsPerFrameSampleCallback(isAwaitingRotationRenderedFrame || retiredDisplayLayer != nil)
  }

  private func clearRetiredDisplayLayer() {
    retiredLayerCleanupTask?.cancel()
    retiredLayerCleanupTask = nil
    guard let retired = retiredDisplayLayer else {
      syncNeedsPerFrameSampleCallback()
      return
    }
    retiredDisplayLayer = nil
    syncNeedsPerFrameSampleCallback()
    retired.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    retired.removeFromSuperlayer()
    displayLayer.backgroundColor = UIColor.black.cgColor
    CATransaction.commit()
  }

  private func retirePreviousLayerIfRendered(by rendererID: ObjectIdentifier) {
    guard retiredDisplayLayer != nil, rendererID == ObjectIdentifier(displayLayer.sampleBufferRenderer) else { return }
    retiredLayerCleanupTask?.cancel()
    retiredLayerCleanupTask = Task { @MainActor [weak self] in
      // Allow CoreMedia/FigVideoQueue one frame interval to composite the fresh IOSurface before
      // removing the preserved old layer beneath it, preventing a 1-frame black flash.
      try? await Task.sleep(for: .milliseconds(50))
      guard !Task.isCancelled else { return }
      self?.clearRetiredDisplayLayer()
    }
  }

  /// Ensures `displayLayer` remains properly attached, visible, sized, and unencumbered by stale AVKit timebases.
  @discardableResult
  private func repairDisplayLayerStateOnMainActor() -> Bool {
    let hadRetired = retiredDisplayLayer != nil
    clearRetiredDisplayLayer()
    let superSame = (displayLayer.superlayer === layer)
    let scale = resolvedContentsScale
    let targetGravity: AVLayerVideoGravity = (videoScaleMode == .aspectFill) ? .resizeAspectFill : .resizeAspect
    let needsGeometryOrAppearanceUpdate = !superSame
      || abs(displayLayer.contentsScale - scale) > 0.01
      || !displayLayer.frame.equalTo(bounds)
      || displayLayer.isHidden
      || abs(displayLayer.opacity - 1.0) > 0.01
      || displayLayer.videoGravity != targetGravity
      || displayLayer.controlTimebase != nil
    guard hadRetired || needsGeometryOrAppearanceUpdate else {
      return false
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if !superSame {
      videoLog.notice("[video-lifecycle] Re-attaching detached displayLayer to VideoDisplayView layer")
      if rotationSnapshotView.superview === self {
        layer.insertSublayer(displayLayer, below: rotationSnapshotView.layer)
      } else {
        layer.addSublayer(displayLayer)
      }
    }
    displayLayer.contentsScale = scale
    displayLayer.frame = bounds
    displayLayer.isHidden = false
    displayLayer.opacity = 1.0
    displayLayer.backgroundColor = UIColor.black.cgColor
    displayLayer.videoGravity = targetGravity
    if displayLayer.controlTimebase != nil {
      videoLog.notice("[video-lifecycle] Clearing stale controlTimebase on displayLayer")
      displayLayer.controlTimebase = nil
    }
    CATransaction.commit()
    return true
  }

  /// Rebuilds the `AVSampleBufferDisplayLayer` swapchain after moving into a new `UIWindowScene` / `UIWindow`
  /// so CoreMedia/FigVideoQueue binds cleanly to the destination screen compositor without stalling.
  public func prepareForWindowSceneTransfer(
    targetDisplaySize: DisplaySize?,
    updateActiveSwapchainSize: Bool = true,
    requestKeyframe: Bool = true
  ) {
    endRotationTailFrameHold(animated: false)
    clearRetiredDisplayLayer()
    let normalizedTarget = targetDisplaySize.map(ViewportInputCoordinateMapper.evenPixelSize)
    recreateSwapchain(
      targetDisplaySize: updateActiveSwapchainSize ? normalizedTarget : nil,
      force: true,
      preserveDisplayedFrame: false
    )
    if !updateActiveSwapchainSize, let normalizedTarget {
      expectedHostDisplaySize = normalizedTarget
    }
    repairDisplayLayerStateOnMainActor()
    if !isPlaybackSuspended {
      pipeline.recoverForForegroundOrPiP(requestKeyframe: requestKeyframe, flushRenderer: false)
    }
    let renderer = displayLayer.sampleBufferRenderer
    let role = window?.windowScene?.session.role.rawValue ?? "none"
    videoLog.notice(
      "[video-lifecycle] prepareForWindowSceneTransfer gen=\(self.swapchainGeneration) bounds=\(Int(self.bounds.width))x\(Int(self.bounds.height)) scale=\(self.resolvedContentsScale) hasWindow=\(self.window != nil) role=\(role, privacy: .public) status=\(renderer.status.rawValue) requiresFlush=\(renderer.requiresFlushToResumeDecoding) requestKeyframe=\(requestKeyframe)"
    )
    onDisplayLayerHealthChanged?()
  }

  /// Ensures external display geometry & layer health stay synchronized when scene geometry updates from zero or resizes.
  public func refreshExternalDisplaySurfaceLayoutIfNeeded(requestKeyframeIfNoFrames: Bool) {
    let didRepair = repairDisplayLayerStateOnMainActor()
    var didTriggerRecovery = false
    if !isPlaybackSuspended,
       bounds.width > 1,
       bounds.height > 1,
       requestKeyframeIfNoFrames,
       !hasRenderedFrameInCurrentSwapchain
    {
      pipeline.recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: true)
      didTriggerRecovery = true
    }
    if didRepair || didTriggerRecovery {
      onDisplayLayerHealthChanged?()
    }
  }

  public func diagnosticsSnapshot() -> VideoDisplayDiagnosticsSnapshot {
    let counters = pipeline.diagnosticsCounters()
    let renderer = displayLayer.sampleBufferRenderer
    let statusLabel: String = switch renderer.status {
    case .rendering: "ready"
    case .failed: "failed"
    case .unknown: "unknown"
    @unknown default: "status(\(renderer.status.rawValue))"
    }
    return VideoDisplayDiagnosticsSnapshot(
      isAttachedToWindow: window != nil,
      windowFrame: window?.frame ?? .zero,
      bounds: bounds,
      displayLayerFrame: displayLayer.frame,
      displayLayerContentsScale: displayLayer.contentsScale,
      displayLayerIsHidden: displayLayer.isHidden,
      displayLayerOpacity: displayLayer.opacity,
      displayLayerSuperlayerAttached: displayLayer.superlayer != nil,
      displayLayerReadyForDisplay: displayLayer.isReadyForDisplay,
      rendererStatusRawValue: renderer.status.rawValue,
      displayLayerStatusLabel: statusLabel,
      rendererRequiresFlush: renderer.requiresFlushToResumeDecoding,
      rendererErrorDescription: renderer.error?.localizedDescription,
      isPlaybackSuspended: isPlaybackSuspended,
      isRotationTailFrameActive: isRotationTailFrameActive,
      swapchainGeneration: swapchainGeneration,
      hasRenderedFrameInCurrentSwapchain: hasRenderedFrameInCurrentSwapchain,
      totalEnqueuedFrames: counters.totalEnqueued,
      currentSwapchainEnqueuedFrames: counters.currentSwapchainEnqueued,
      lastEnqueuedFrameDimensions: counters.lastDimensions,
      lastEnqueuedFrameDate: counters.lastDate
    )
  }

  /// Records the initial display size served by the current swapchain without tearing down `displayLayer`.
  public func setInitialSwapchainDisplaySize(_ size: DisplaySize?) {
    guard let size, size.width > 0, size.height > 0 else { return }
    let even = ViewportInputCoordinateMapper.evenPixelSize(size)
    if activeSwapchainDisplaySize == nil {
      activeSwapchainDisplaySize = even
    }
    if expectedHostDisplaySize == nil {
      expectedHostDisplaySize = even
    }
  }

  /// Flushes and tears down the current `AVSampleBufferDisplayLayer` and installs a fresh presentation swapchain
  /// ONLY when the even-rounded target pixel dimensions genuinely changed (unless `force` is `true` for
  /// invalidation or fallback recovery).
  public func recreateSwapchain(
    targetDisplaySize: DisplaySize? = nil,
    force: Bool = false,
    preserveDisplayedFrame: Bool = false
  ) {
    let normalizedTarget = targetDisplaySize.map(ViewportInputCoordinateMapper.evenPixelSize)
    if let normalizedTarget {
      expectedHostDisplaySize = normalizedTarget
      if !force, let current = activeSwapchainDisplaySize, current == normalizedTarget {
        return
      }
      activeSwapchainDisplaySize = normalizedTarget
    }

    clearRetiredDisplayLayer()
    let oldLayer = displayLayer
    if preserveDisplayedFrame {
      oldLayer.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
      retiredDisplayLayer = oldLayer
      syncNeedsPerFrameSampleCallback()
      videoLog.notice(
        "[video-lifecycle] Rebuilding swapchain gen=\(self.swapchainGeneration)->\(self.swapchainGeneration + 1) force=\(force) preserveFrame=true"
      )
      installDisplayLayer(
        AVSampleBufferDisplayLayer(),
        incrementGeneration: true,
        backgroundColor: UIColor.clear.cgColor,
        removeOldDisplayedImage: false
      )
      retiredLayerCleanupTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        self?.clearRetiredDisplayLayer()
      }
    } else {
      oldLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      oldLayer.removeFromSuperlayer()
      CATransaction.commit()
      videoLog.notice(
        "[video-lifecycle] Rebuilding swapchain gen=\(self.swapchainGeneration)->\(self.swapchainGeneration + 1) force=\(force) preserveFrame=false"
      )
      installDisplayLayer(
        AVSampleBufferDisplayLayer(),
        incrementGeneration: true,
        backgroundColor: UIColor.black.cgColor,
        removeOldDisplayedImage: true
      )
    }
  }

  public nonisolated var videoDimensions: CGSize {
    pipeline.videoDimensions
  }

  public func coordinateMapper() -> ViewportInputCoordinateMapper {
    let fallbackHost = expectedHostDisplaySize ?? DisplaySize(
      width: max(1, Int(bounds.width.rounded())),
      height: max(1, Int(bounds.height.rounded()))
    )
    return ViewportInputCoordinateMapper(
      viewportBounds: bounds,
      hostDisplaySize: fallbackHost,
      videoDimensions: videoDimensions,
      scaleMode: videoScaleMode
    )
  }

  public func videoRect() -> CGRect {
    let dims = videoDimensions
    if dims.width > 0, dims.height > 0 {
      return coordinateMapper().activeVideoRect()
    }
    if let expected = expectedHostDisplaySize, expected.width > 0, expected.height > 0, bounds.width > 0, bounds.height > 0 {
      return coordinateMapper().activeVideoRect()
    }
    return bounds
  }

  public func normalizedPoint(from pointInView: CGPoint) -> CGPoint {
    let rect = videoRect()
    guard rect.width > 0, rect.height > 0 else {
      return CGPoint(x: 0.5, y: 0.5)
    }
    let nx = min(max((pointInView.x - rect.minX) / rect.width, 0), 1)
    let ny = min(max((pointInView.y - rect.minY) / rect.height, 0), 1)
    return CGPoint(x: nx, y: ny)
  }

  public func viewPoint(fromNormalized point: CGPoint) -> CGPoint {
    let rect = videoRect()
    return CGPoint(
      x: rect.minX + min(max(point.x, 0), 1) * rect.width,
      y: rect.minY + min(max(point.y, 0), 1) * rect.height
    )
  }

  /// `true` while background suspension holds the pipeline frozen (read by the lifecycle tests and the UI).
  /// Computed directly from `pipeline.isSuspended` so view and decode pipeline states can never diverge.
  public nonisolated var isPlaybackSuspended: Bool { pipeline.isSuspended }

  /// Packets dropped because the pipeline was suspended instead of being handed to the decoder.
  public nonisolated var sessionSuspendedPackets: Int { pipeline.sessionSuspendedPackets }

  /// Freezes decoding/rendering while the app cannot present frames (entering background).
  public func setPlaybackSuspended(_ suspended: Bool) {
    guard suspended != pipeline.isSuspended else { return }
    if suspended {
      displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
      pipeline.suspendForBackground()
    } else {
      pipeline.resumeFromBackground()
    }
  }

  /// Foreground recovery: repairs/flushes the display layer, only rebuilding if iOS left it unrecoverably invalid,
  /// then resumes with a keyframe request. Never asks for a display reconfiguration — the viewport did not change.
  public func resumeAfterBackground(forceKeyframe: Bool = true) {
    repairDisplayLayerStateOnMainActor()
    let renderer = displayLayer.sampleBufferRenderer
    let wasSuspended = isPlaybackSuspended
    let wasFailed = (renderer.status == .failed)
    let wasRequiresFlush = renderer.requiresFlushToResumeDecoding
    if wasFailed || wasRequiresFlush {
      let errText = renderer.error?.localizedDescription ?? "none"
      videoLog.notice(
        "[video-lifecycle] Flushing unhealthy renderer in resumeAfterBackground status=\(renderer.status.rawValue) requiresFlush=\(wasRequiresFlush) err=\(errText, privacy: .public)"
      )
      renderer.flush(removingDisplayedImage: false, completionHandler: nil)
    }

    let timebaseRate = CMTimebaseGetRate(renderer.timebase)
    let hasControlTimebase = (displayLayer.controlTimebase != nil)
    let stillUnhealthy = (renderer.status == .failed || renderer.requiresFlushToResumeDecoding)
    let needsSwapchainRebuild = stillUnhealthy || hasControlTimebase || timebaseRate == 0

    videoLog.notice(
      "[video-lifecycle] resumeAfterBackground suspended=\(wasSuspended) gen=\(self.swapchainGeneration) status=\(renderer.status.rawValue) requiresFlush=\(renderer.requiresFlushToResumeDecoding) controlTimebase=\(hasControlTimebase) timebaseRate=\(timebaseRate) forceKeyframe=\(forceKeyframe) rebuild=\(needsSwapchainRebuild)"
    )

    if needsSwapchainRebuild {
      recreateSwapchain(
        targetDisplaySize: activeSwapchainDisplaySize ?? expectedHostDisplaySize,
        force: true,
        preserveDisplayedFrame: true
      )
      pipeline.recoverForForegroundOrPiP(requestKeyframe: forceKeyframe, flushRenderer: false)
    } else if wasSuspended || forceKeyframe {
      pipeline.recoverForForegroundOrPiP(requestKeyframe: forceKeyframe, flushRenderer: true)
    }
  }

  /// Non-destructive recovery when returning to foreground while PiP is still finishing its stop transition:
  /// avoids tearing down the layer before AVKit finishes handing it back, while ensuring decoding isn't stalled
  /// and requesting a fresh keyframe.
  public func prepareForForegroundFromPictureInPicture(requestKeyframe: Bool = true) {
    setPictureInPicturePowerSave(false)
    let renderer = displayLayer.sampleBufferRenderer
    let timebaseRate = CMTimebaseGetRate(renderer.timebase)
    videoLog.notice(
      "[video-lifecycle] prepareForForegroundFromPiP suspended=\(self.isPlaybackSuspended) gen=\(self.swapchainGeneration) status=\(renderer.status.rawValue) requiresFlush=\(renderer.requiresFlushToResumeDecoding) timebaseRate=\(timebaseRate)"
    )
    pipeline.recoverForForegroundOrPiP(requestKeyframe: requestKeyframe, flushRenderer: true)
  }

  /// Post-PiP recovery invoked once AVKit fires `didStopPictureInPicture` and hands the layer back to the
  /// inline view hierarchy. Reuses the existing healthy `AVSampleBufferDisplayLayer` (and `AVPictureInPictureController`)
  /// after repairing layer geometry/superlayer and flushing renderer+parser in place; falls back to rebuilding the
  /// swapchain ONLY when `forceSwapchainRebuild` is requested or the renderer remains unhealthy after flushing.
  public func recoverAfterPictureInPictureStop(forceSwapchainRebuild: Bool = false) {
    setPictureInPicturePowerSave(false)
    repairDisplayLayerStateOnMainActor()
    let renderer = displayLayer.sampleBufferRenderer
    let wasSuspended = isPlaybackSuspended
    let wasFailed = (renderer.status == .failed)
    let wasRequiresFlush = renderer.requiresFlushToResumeDecoding
    if wasFailed || wasRequiresFlush {
      let errText = renderer.error?.localizedDescription ?? "none"
      videoLog.notice(
        "[video-lifecycle] Flushing unhealthy renderer in recoverAfterPiPStop status=\(renderer.status.rawValue) requiresFlush=\(wasRequiresFlush) err=\(errText, privacy: .public)"
      )
      renderer.flush(removingDisplayedImage: false, completionHandler: nil)
    }

    let timebaseRate = CMTimebaseGetRate(renderer.timebase)
    let hasControlTimebase = (displayLayer.controlTimebase != nil)
    let stillUnhealthy = (renderer.status == .failed || renderer.requiresFlushToResumeDecoding)
    let needsSwapchainRebuild = forceSwapchainRebuild
      || stillUnhealthy
      || hasControlTimebase
      || timebaseRate == 0

    videoLog.notice(
      "[video-lifecycle] recoverAfterPiPStop suspended=\(wasSuspended) gen=\(self.swapchainGeneration) status=\(renderer.status.rawValue) requiresFlush=\(renderer.requiresFlushToResumeDecoding) wasFailed=\(wasFailed) wasRequiresFlush=\(wasRequiresFlush) controlTimebase=\(hasControlTimebase) timebaseRate=\(timebaseRate) force=\(forceSwapchainRebuild) rebuild=\(needsSwapchainRebuild)"
    )

    if needsSwapchainRebuild {
      recreateSwapchain(
        targetDisplaySize: activeSwapchainDisplaySize ?? expectedHostDisplaySize,
        force: true,
        preserveDisplayedFrame: true
      )
      pipeline.recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: false)
    } else {
      pipeline.recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: true)
    }
  }

  public func reset() {
    endRotationTailFrameHold(animated: false)
    clearRetiredDisplayLayer()
    pipeline.reset()
  }

  /// Immediately clears the displayed image back to solid black during single-window switches.
  @discardableResult
  public func flushForWindowSwitch() -> UInt64 {
    endRotationTailFrameHold(animated: false)
    clearRetiredDisplayLayer()
    return pipeline.flushForWindowSwitch()
  }

  /// Prepares the parser, layer, and swapchain epoch before/during network reconnect without flashing black.
  @discardableResult
  public func prepareForReconnect() -> UInt64 {
    endRotationTailFrameHold(animated: false)
    clearRetiredDisplayLayer()
    hasRenderedFrameInCurrentSwapchain = false
    repairDisplayLayerStateOnMainActor()
    let renderer = displayLayer.sampleBufferRenderer
    if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
      renderer.flush(removingDisplayedImage: false, completionHandler: nil)
    }
    let timebaseRate = CMTimebaseGetRate(renderer.timebase)
    let stillUnhealthy = (renderer.status == .failed || renderer.requiresFlushToResumeDecoding || timebaseRate == 0)
    if stillUnhealthy {
      recreateSwapchain(
        targetDisplaySize: activeSwapchainDisplaySize ?? expectedHostDisplaySize,
        force: true,
        preserveDisplayedFrame: true
      )
    }
    return pipeline.prepareForReconnect()
  }

  /// Repairs an unhealthy display layer / decoder pipeline after reconnect if first-frame delivery stalls.
  public func recoverVideoPipelineAfterReconnect() {
    repairDisplayLayerStateOnMainActor()
    let renderer = displayLayer.sampleBufferRenderer
    if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
      renderer.flush(removingDisplayedImage: false, completionHandler: nil)
    }
    let timebaseRate = CMTimebaseGetRate(renderer.timebase)
    let stillUnhealthy = (renderer.status == .failed
      || renderer.requiresFlushToResumeDecoding
      || displayLayer.controlTimebase != nil
      || timebaseRate == 0)
    videoLog.notice(
      "[video-lifecycle] recoverVideoPipelineAfterReconnect gen=\(self.swapchainGeneration) status=\(renderer.status.rawValue) requiresFlush=\(renderer.requiresFlushToResumeDecoding) timebaseRate=\(timebaseRate) rebuild=\(stillUnhealthy)"
    )
    if stillUnhealthy {
      recreateSwapchain(
        targetDisplaySize: activeSwapchainDisplaySize ?? expectedHostDisplaySize,
        force: true,
        preserveDisplayedFrame: true
      )
      pipeline.recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: false)
    } else {
      pipeline.recoverForForegroundOrPiP(requestKeyframe: true, flushRenderer: true)
    }
  }

  /// Captures the currently displayed decoded frame (falling back to layer snapshot).
  public func captureCurrentFrameImage() -> UIImage? {
    if let pb = copyCurrentDisplayedPixelBuffer() {
      var cgImage: CGImage?
      if VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cgImage) == noErr,
         let cgImage
      {
        return UIImage(cgImage: cgImage)
      }
    }
    guard bounds.width > 1, bounds.height > 1, window != nil else { return nil }
    let renderer = UIGraphicsImageRenderer(bounds: bounds)
    return renderer.image { _ in
      drawHierarchy(in: bounds, afterScreenUpdates: false)
    }
  }

  /// Freezes the last displayed frame above the display layer in aspect-fit mode so rotation and
  /// swapchain recreation never flash black. Consecutive rapid rotations keep the already-captured frame.
  public func beginRotationTailFrameHold() {
    if isRotationTailFrameActive && rotationSnapshotView.image != nil {
      rotationSnapshotView.layer.removeAllAnimations()
      rotationSnapshotView.isHidden = false
      rotationSnapshotView.alpha = 1.0
      bringSubviewToFront(rotationSnapshotView)
      return
    }
    guard let snapshot = captureCurrentFrameImage() else { return }
    rotationSnapshotView.layer.removeAllAnimations()
    rotationSnapshotView.image = snapshot
    rotationSnapshotView.frame = bounds
    rotationSnapshotView.isHidden = false
    rotationSnapshotView.alpha = 1.0
    bringSubviewToFront(rotationSnapshotView)
    isRotationTailFrameActive = true
  }

  /// Crossfades out the preserved rotation tail frame once the new orientation's live video layer has rendered.
  public func endRotationTailFrameHold(
    animated: Bool,
    duration: TimeInterval = 0.18,
    completion: (() -> Void)? = nil
  ) {
    guard isRotationTailFrameActive || !rotationSnapshotView.isHidden else {
      completion?()
      return
    }
    isRotationTailFrameActive = false
    if !animated {
      rotationSnapshotView.layer.removeAllAnimations()
      rotationSnapshotView.alpha = 0
      rotationSnapshotView.isHidden = true
      rotationSnapshotView.image = nil
      completion?()
      return
    }
    UIView.animate(
      withDuration: duration,
      delay: 0,
      options: [.beginFromCurrentState, .curveEaseOut]
    ) {
      self.rotationSnapshotView.alpha = 0
    } completion: { [weak self] _ in
      guard let self else {
        completion?()
        return
      }
      if !self.isRotationTailFrameActive {
        self.rotationSnapshotView.isHidden = true
        self.rotationSnapshotView.image = nil
      }
      completion?()
    }
  }

  public nonisolated func enqueue(packet: VideoPacket, codec: VideoCodec) {
    pipeline.enqueue(packet: packet, codec: codec)
  }

  /// Returns the currently displayed decoded frame from the active presentation layer,
  /// falling back to a still-visible preserved transition layer during a swapchain handoff.
  public func copyCurrentDisplayedPixelBuffer() -> CVPixelBuffer? {
    if displayLayer.superlayer != nil,
       !displayLayer.isHidden,
       displayLayer.opacity > 0.01,
       let buffer = displayLayer.sampleBufferRenderer.displayedPixelBuffer()
    {
      return buffer
    }
    if let retired = retiredDisplayLayer,
       retired.superlayer != nil,
       !retired.isHidden,
       retired.opacity > 0.01,
       let buffer = retired.sampleBufferRenderer.displayedPixelBuffer()
    {
      return buffer
    }
    return nil
  }

}
