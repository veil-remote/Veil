import CryptoKit
import Foundation
import ImageIO
import Network
import Observation
import os
import PinnaceProtocol
import UIKit
import UniformTypeIdentifiers

private let sessionLog = Logger(subsystem: "com.veil.client", category: "Session")
private let clipboardLog = Logger(subsystem: "com.veil.client", category: "Clipboard")

public struct NetworkPathSignature: Equatable, Sendable {
  public let isSatisfied: Bool
  public let interfaceTypes: [String]
  public let interfaceNames: [String]
  public let isExpensive: Bool
  public let isConstrained: Bool

  public init(
    isSatisfied: Bool,
    interfaceTypes: [String],
    interfaceNames: [String],
    isExpensive: Bool,
    isConstrained: Bool
  ) {
    self.isSatisfied = isSatisfied
    self.interfaceTypes = interfaceTypes
    self.interfaceNames = interfaceNames
    self.isExpensive = isExpensive
    self.isConstrained = isConstrained
  }

  public init(path: NWPath) {
    self.isSatisfied = (path.status == .satisfied)
    self.interfaceTypes = path.availableInterfaces.map { Self.label(for: $0.type) }
    self.interfaceNames = path.availableInterfaces.map(\.name)
    self.isExpensive = path.isExpensive
    self.isConstrained = path.isConstrained
  }

  private static func label(for type: NWInterface.InterfaceType) -> String {
    switch type {
    case .wifi: "wifi"
    case .cellular: "cellular"
    case .wiredEthernet: "ethernet"
    case .loopback: "loopback"
    case .other: "other"
    @unknown default: "unknown"
    }
  }
}

/// Serializes outbound frames so pointer/scroll/key/control/blob events strictly preserve FIFO order off MainActor.
internal final class OrderedFrameSender: @unchecked Sendable {
  private struct OutboundItem: Sendable {
    let frame: TransportFrame
    let completion: CheckedContinuation<Void, Error>?
  }

  private let lock = NSLock()
  private var continuation: AsyncStream<OutboundItem>.Continuation?
  private var worker: Task<Void, Never>?
  private var attachedEpoch: UInt64 = 0

  @discardableResult
  func attach(
    connection: any PinnaceConnectionProtocol,
    epoch: UInt64,
    onError: @escaping @Sendable (Error) -> Void
  ) -> Bool {
    let (stream, newContinuation) = AsyncStream.makeStream(of: OutboundItem.self)
    let previous: (continuation: AsyncStream<OutboundItem>.Continuation?, worker: Task<Void, Never>?)? = lock.withLock {
      guard epoch > attachedEpoch else {
        return nil
      }
      let old = (continuation, worker)
      attachedEpoch = epoch
      continuation = newContinuation
      worker = Task.detached(priority: .userInitiated) {
        var iterator = stream.makeAsyncIterator()
        while let item = await iterator.next() {
          if Task.isCancelled {
            newContinuation.finish()
            item.completion?.resume(throwing: CancellationError())
            while let remaining = await iterator.next() {
              remaining.completion?.resume(throwing: CancellationError())
            }
            break
          }
          do {
            try await connection.send(frame: item.frame)
            item.completion?.resume()
          } catch {
            newContinuation.finish()
            item.completion?.resume(throwing: error)
            while let remaining = await iterator.next() {
              remaining.completion?.resume(throwing: error)
            }
            onError(error)
            break
          }
        }
      }
      return old
    }
    guard let previous else {
      newContinuation.finish()
      return false
    }
    previous.continuation?.finish()
    previous.worker?.cancel()
    return true
  }

  func enqueue(_ frame: TransportFrame) {
    lock.withLock {
      _ = continuation?.yield(OutboundItem(frame: frame, completion: nil))
    }
  }

  func enqueueBatch(_ frames: [TransportFrame]) {
    lock.withLock {
      guard let continuation else { return }
      for frame in frames {
        _ = continuation.yield(OutboundItem(frame: frame, completion: nil))
      }
    }
  }

  func sendAndAwait(_ frame: TransportFrame) async throws {
    try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
      let yieldResult = lock.withLock {
        continuation?.yield(OutboundItem(frame: frame, completion: waiter))
      }
      switch yieldResult {
      case .enqueued:
        break
      case .terminated, .dropped, .none:
        waiter.resume(throwing: TransportError.closed)
      @unknown default:
        waiter.resume(throwing: TransportError.closed)
      }
    }
  }

  func detach(maxEpoch: UInt64? = nil) {
    let detached: (continuation: AsyncStream<OutboundItem>.Continuation?, worker: Task<Void, Never>?)? = lock.withLock {
      if let maxEpoch {
        if attachedEpoch > maxEpoch {
          return nil
        }
        attachedEpoch = max(attachedEpoch, maxEpoch)
      }
      let prev = (continuation, worker)
      continuation = nil
      worker = nil
      return prev
    }
    detached?.continuation?.finish()
    detached?.worker?.cancel()
  }
}

public enum DisplayPreset: String, CaseIterable, Identifiable, Sendable {
  case matchScreen
  case mac1280x800
  case mac1440x900
  case mac1920x1080

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .matchScreen: "跟随设备比例"
    case .mac1280x800: "1280 × 800"
    case .mac1440x900: "1440 × 900"
    case .mac1920x1080: "1920 × 1080"
    }
  }

  public func displaySize(screenBounds: CGSize, scale: CGFloat = 2.0) -> DisplaySize {
    switch self {
    case .matchScreen:
      let effectiveScale = scale > 0 ? scale : 2.0
      let w = max(720, Int((screenBounds.width * effectiveScale).rounded()) & ~1)
      let h = max(720, Int((screenBounds.height * effectiveScale).rounded()) & ~1)
      return DisplaySize(width: w, height: h)
    case .mac1280x800:
      return DisplaySize(width: 1280, height: 800)
    case .mac1440x900:
      return DisplaySize(width: 1440, height: 900)
    case .mac1920x1080:
      return DisplaySize(width: 1920, height: 1080)
    }
  }
}

/// Thread-safe video packet relay so frames arriving before UI mounts never race on a stale sink closure.
private final class VideoSinkBox: @unchecked Sendable {
  typealias Sink = @Sendable (VideoPacket, VideoCodec) -> Void

  private let lock = NSLock()
  private var sink: Sink?
  private var lastKeyframe: (VideoPacket, VideoCodec)?
  private var pendingAfterKeyframe: [(VideoPacket, VideoCodec)] = []

  func getSink() -> Sink? {
    lock.withLock { sink }
  }

  /// Replaces the sink and replays any buffered keyframe sequence to a newly mounted sink.
  /// Returns the number of buffered packets replayed.
  func setSink(_ newSink: Sink?) -> Int {
    let toReplay: [(VideoPacket, VideoCodec)] = lock.withLock {
      self.sink = newSink
      guard newSink != nil else { return [] }
      var frames: [(VideoPacket, VideoCodec)] = []
      if let kf = lastKeyframe {
        frames.append(kf)
        frames.append(contentsOf: pendingAfterKeyframe)
      }
      pendingAfterKeyframe.removeAll()
      return frames
    }
    guard let newSink, !toReplay.isEmpty else { return 0 }
    for (packet, codec) in toReplay {
      newSink(packet, codec)
    }
    return toReplay.count
  }

  func deliver(_ packet: VideoPacket, codec: VideoCodec) {
    let activeSink: Sink? = lock.withLock {
      if packet.keyframe {
        lastKeyframe = (packet, codec)
        pendingAfterKeyframe.removeAll()
      } else if sink == nil, lastKeyframe != nil, pendingAfterKeyframe.count < 60 {
        pendingAfterKeyframe.append((packet, codec))
      }
      return sink
    }
    activeSink?(packet, codec)
  }

  func reset() {
    lock.withLock {
      lastKeyframe = nil
      pendingAfterKeyframe.removeAll()
    }
  }
}

/// Hands raw AAC-ELD payloads from the receive loop to whichever audio player is attached, with no replay: audio is
/// live, so a packet older than the currently mounted player is worthless.
private final class AudioSinkBox: @unchecked Sendable {
  typealias Sink = @Sendable (Data) -> Void

  private let lock = NSLock()
  private var sink: Sink?

  func getSink() -> Sink? {
    lock.withLock { sink }
  }

  func setSink(_ newSink: Sink?) {
    lock.withLock { sink = newSink }
  }

  func deliver(_ payload: Data) {
    getSink()?(payload)
  }
}

/// Thread-safe bridge storing the latest video packet's host timestamp and local arrival clock
/// for audio/video sync offset (A/V Δms) and RTT calculation without touching `@MainActor`.
private final class VideoClockBox: @unchecked Sendable {
  struct Snapshot: Sendable {
    let sentAtUs: UInt64
    let arrivalLocalUs: UInt64
    let pipelineWaitUs: UInt64
  }

  private let lock = NSLock()
  private var snapshot: Snapshot?
  private var latestRttMs: UInt32 = 0

  func updateVideo(sentAtUs: UInt64, arrivalLocalUs: UInt64, pipelineWaitUs: UInt64, rttMs: UInt32) {
    lock.withLock {
      snapshot = Snapshot(sentAtUs: sentAtUs, arrivalLocalUs: arrivalLocalUs, pipelineWaitUs: pipelineWaitUs)
      if rttMs > 0 {
        latestRttMs = rttMs
      }
    }
  }

  func updateRtt(_ rttMs: UInt32) {
    guard rttMs > 0 else { return }
    lock.withLock {
      latestRttMs = rttMs
    }
  }

  func currentVideoReference() -> (sentAtUs: UInt64, arrivalLocalUs: UInt64, pipelineWaitUs: UInt64)? {
    lock.withLock {
      guard let snapshot else { return nil }
      return (snapshot.sentAtUs, snapshot.arrivalLocalUs, snapshot.pipelineWaitUs)
    }
  }

  func currentRttMs() -> Double {
    lock.withLock { Double(latestRttMs) }
  }

  func reset() {
    lock.withLock {
      snapshot = nil
      latestRttMs = 0
    }
  }
}

/// Bridges the non-isolated receive loop's `state` mutations to a `@MainActor` handler without touching UIKit off-main.
private final class StateObserverBox: @unchecked Sendable {
  private let lock = NSLock()
  private var _handler: (@MainActor (PinnaceSessionClient.State) -> Void)?

  var handler: (@MainActor (PinnaceSessionClient.State) -> Void)? {
    get { lock.withLock { _handler } }
    set { lock.withLock { _handler = newValue } }
  }

  func notify(_ state: PinnaceSessionClient.State) {
    guard let handler = lock.withLock({ _handler }) else { return }
    // Deliver in place when the change already happened on the main actor (it nearly always does), so a
    // background/foreground transition never races the state it just caused.
    if Thread.isMainThread {
      MainActor.assumeIsolated { handler(state) }
    } else {
      Task { @MainActor in handler(state) }
    }
  }
}

/// Three-tier presentation model for the M5-6b viewport reconfiguration mask (`有图标+名字` / `只有名字` / `都没有`).
public struct ResizeMaskPresentationContent: Equatable {
  public enum VisualState: Equatable {
    case iconAndName(icon: UIImage, appName: String)
    case placeholderAndName(initialGlyph: String, appName: String)
    case statusOnly
  }

  public static let statusText = "正在调整画面…"
  public static let launchingStatusText = "正在打开…"
  public static let iconDimension: CGFloat = 56

  public let state: VisualState
  public let customStatusText: String?

  public init(state: VisualState, customStatusText: String? = nil) {
    self.state = state
    self.customStatusText = customStatusText
  }

  public var resolvedStatusText: String {
    if let customStatusText, !customStatusText.isEmpty {
      return customStatusText
    }
    return Self.statusText
  }

  public static func resolve(
    appName: String?,
    icon: UIImage?,
    customStatusText: String? = nil
  ) -> ResizeMaskPresentationContent {
    let trimmedName = (appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else {
      return ResizeMaskPresentationContent(state: .statusOnly, customStatusText: customStatusText)
    }
    if let icon {
      return ResizeMaskPresentationContent(
        state: .iconAndName(icon: icon, appName: trimmedName),
        customStatusText: customStatusText
      )
    }
    let glyph = String(trimmedName.prefix(1)).uppercased()
    return ResizeMaskPresentationContent(
      state: .placeholderAndName(initialGlyph: glyph.isEmpty ? "A" : glyph, appName: trimmedName),
      customStatusText: customStatusText
    )
  }

  public var appName: String? {
    switch state {
    case .iconAndName(_, let name), .placeholderAndName(_, let name):
      name
    case .statusOnly:
      nil
    }
  }

  public var iconImage: UIImage? {
    if case .iconAndName(let icon, _) = state {
      return icon
    }
    return nil
  }

  public var placeholderGlyph: String? {
    if case .placeholderAndName(let glyph, _) = state {
      return glyph
    }
    return nil
  }
}

// MARK: - M5-13 Evidence-Driven Transition Mask State Machine

public enum MaskDismissReason: String, Equatable, Sendable, Codable {
  case stable
  case firstFrame
  case hostSettled
  case watchdog
}

public struct MaskHideEvidenceRecord: Equatable, Sendable, Codable {
  public let frames: Int
  public let elapsedMs: Int
  public let reason: MaskDismissReason
  public let windowID: UInt32?

  public init(frames: Int, elapsedMs: Int, reason: MaskDismissReason, windowID: UInt32? = nil) {
    self.frames = frames
    self.elapsedMs = elapsedMs
    self.reason = reason
    self.windowID = windowID
  }

  public var maskLogLine: String {
    "[mask] hide frames=\(frames) dt=\(elapsedMs)ms reason=\(reason.rawValue)"
  }

  public var settleLogLine: String {
    "[settle] hide id=\(windowID.map(String.init) ?? "none") frames=\(frames) dt=\(elapsedMs)ms reason=\(reason.rawValue)"
  }
}

public struct ReceivedWindowSettledEvent: Equatable, Sendable, Codable {
  public let id: UInt32
  public let width: UInt32
  public let height: UInt32
  public let expectedWindowID: UInt32?
  public let decodedWidth: Int?
  public let decodedHeight: Int?
  public let matched: Bool
}

/// Deterministic clock-driven state machine for M5-13 loading mask dismissal:
/// - Reconfiguration: `>= 2` consecutive decoded frames matching target size (`±2 px`, inter-frame gap `<= 200ms`) + `120ms` stability window + `>= 300ms` min display, or matching `hostSettled`, or `1.5s` watchdog.
/// - App launch / window switch (`awaitingWindow` / `launched`): first new decoded frame after launch confirmation + `100ms` stability window + `>= 300ms` min display (actively sending up to `3` `requestKeyframe` retries spaced `250ms` apart if `400ms` passes with `0` frames), or matching `hostSettled`, or `1.5s` watchdog.
@MainActor
public final class MaskDismissalEvidenceMachine {
  public enum Mode: Equatable, Sendable {
    case idle
    case reconfiguring(target: DisplaySize)
    case windowLaunch(hostConfirmed: Bool)
  }

  public var requiredConsecutiveFrames: Int = 2
  public var maxInterFrameGap: Duration = .milliseconds(200)
  public var reconfigStabilityWindow: Duration = .milliseconds(120)
  public var launchFirstFrameStabilityWindow: Duration = .milliseconds(180)
  public var launchHostSettledPaintDelay: Duration = .milliseconds(90)
  public var minimumDisplayDuration: Duration = .milliseconds(300)
  public var watchdogTimeout: Duration = .milliseconds(1500)
  public var launchPostConfirmWatchdogTimeout: Duration = .milliseconds(2500)
  public var launchKeyframeInitialDelay: Duration = .milliseconds(400)
  public var launchKeyframeRetryInterval: Duration = .milliseconds(250)
  public var maxLaunchKeyframeRetries: Int = 3
  public var dimensionTolerancePx: Int = 2

  public private(set) var mode: Mode = .idle
  public private(set) var pendingSettleWindowID: UInt32?
  public private(set) var maskShownAt: ContinuousClock.Instant?
  public private(set) var totalQualifyingFrames: Int = 0
  public private(set) var consecutiveMatchingFrames: Int = 0
  public private(set) var keyframeRetriesSent: Int = 0
  public private(set) var lastObservedDecodedSize: DisplaySize?

  private var lastMatchingFrameAt: ContinuousClock.Instant?
  private var postLaunchStartedAt: ContinuousClock.Instant?
  private var stableDeadline: ContinuousClock.Instant?
  private var hostSettledReadyAt: ContinuousClock.Instant?
  private var latchedHostSettledSize: DisplaySize?
  private var watchdogDeadline: ContinuousClock.Instant?
  private var nextKeyframeRetryAt: ContinuousClock.Instant?

  public init() {}

  public var isActive: Bool {
    mode != .idle
  }

  public var isLaunchMode: Bool {
    if case .windowLaunch = mode { return true }
    return false
  }

  public func reset() {
    mode = .idle
    pendingSettleWindowID = nil
    maskShownAt = nil
    totalQualifyingFrames = 0
    consecutiveMatchingFrames = 0
    keyframeRetriesSent = 0
    lastMatchingFrameAt = nil
    postLaunchStartedAt = nil
    stableDeadline = nil
    hostSettledReadyAt = nil
    latchedHostSettledSize = nil
    watchdogDeadline = nil
    nextKeyframeRetryAt = nil
    lastObservedDecodedSize = nil
  }

  public func beginReconfiguration(
    target: DisplaySize,
    settleWindowID: UInt32?,
    now: ContinuousClock.Instant = .now
  ) {
    let evenTarget = ViewportInputCoordinateMapper.evenPixelSize(target)
    if maskShownAt == nil || mode == .idle {
      maskShownAt = now
    }
    mode = .reconfiguring(target: evenTarget)
    pendingSettleWindowID = settleWindowID
    totalQualifyingFrames = 0
    consecutiveMatchingFrames = 0
    keyframeRetriesSent = 0
    lastObservedDecodedSize = nil
    lastMatchingFrameAt = nil
    postLaunchStartedAt = nil
    stableDeadline = nil
    hostSettledReadyAt = nil
    latchedHostSettledSize = nil
    nextKeyframeRetryAt = nil
    watchdogDeadline = now + watchdogTimeout
  }

  public func beginWindowLaunch(
    settleWindowID: UInt32?,
    hostConfirmed: Bool = false,
    now: ContinuousClock.Instant = .now
  ) {
    if maskShownAt == nil || mode == .idle {
      maskShownAt = now
    }
    mode = .windowLaunch(hostConfirmed: hostConfirmed)
    if let settleWindowID {
      pendingSettleWindowID = settleWindowID
    }
    totalQualifyingFrames = 0
    consecutiveMatchingFrames = 0
    keyframeRetriesSent = 0
    lastObservedDecodedSize = nil
    lastMatchingFrameAt = nil
    stableDeadline = nil
    hostSettledReadyAt = nil
    latchedHostSettledSize = nil
    if hostConfirmed {
      postLaunchStartedAt = now
      nextKeyframeRetryAt = now + launchKeyframeInitialDelay
      watchdogDeadline = now + watchdogTimeout
    } else {
      postLaunchStartedAt = nil
      nextKeyframeRetryAt = nil
      // Pre-launch cold start is bounded by launchTimeout; once host confirms (.launched), 1.5s frame watchdog arms.
      watchdogDeadline = nil
    }
  }

  public func updatePendingSettleWindowID(_ id: UInt32?) {
    if let id {
      pendingSettleWindowID = id
    }
  }

  public func markHostLaunchConfirmed(
    settleWindowID: UInt32? = nil,
    now: ContinuousClock.Instant = .now
  ) {
    if let settleWindowID {
      pendingSettleWindowID = settleWindowID
    }
    switch mode {
    case .idle:
      beginWindowLaunch(settleWindowID: pendingSettleWindowID, hostConfirmed: true, now: now)
    case .windowLaunch(let alreadyConfirmed):
      if !alreadyConfirmed {
        mode = .windowLaunch(hostConfirmed: true)
        totalQualifyingFrames = 0
        consecutiveMatchingFrames = 0
        keyframeRetriesSent = 0
        lastObservedDecodedSize = nil
        lastMatchingFrameAt = nil
        stableDeadline = nil
        hostSettledReadyAt = nil
        latchedHostSettledSize = nil
        postLaunchStartedAt = now
        nextKeyframeRetryAt = now + launchKeyframeInitialDelay
        watchdogDeadline = now + launchPostConfirmWatchdogTimeout
      }
    case .reconfiguring:
      break
    }
  }

  public func noteDisplayEvent(_ display: DisplaySize, now: ContinuousClock.Instant = .now) {
    let evenDisplay = ViewportInputCoordinateMapper.evenPixelSize(display)
    switch mode {
    case .idle:
      break
    case .reconfiguring(let currentTarget):
      if !sizesMatch(evenDisplay, currentTarget) {
        mode = .reconfiguring(target: evenDisplay)
        consecutiveMatchingFrames = 0
        lastMatchingFrameAt = nil
        stableDeadline = nil
        hostSettledReadyAt = nil
      } else if stableDeadline != nil, let lastDecoded = lastObservedDecodedSize, !sizesMatch(evenDisplay, lastDecoded) {
        consecutiveMatchingFrames = 0
        lastMatchingFrameAt = nil
        stableDeadline = nil
      }
    case .windowLaunch(let confirmed):
      if confirmed, let lastDecoded = lastObservedDecodedSize, !sizesMatch(evenDisplay, lastDecoded) {
        totalQualifyingFrames = 0
        stableDeadline = nil
        hostSettledReadyAt = nil
      }
    }
  }

  public func noteDecodedFrame(width: Int, height: Int, now: ContinuousClock.Instant = .now) {
    guard width > 0, height > 0 else { return }
    if case .windowLaunch(false) = mode {
      // Ignore pre-confirmation frames from the previous app so old dimensions or trailing frames
      // never pollute `lastObservedDecodedSize` or prematurely trigger `latchedHostSettledSize`.
      return
    }
    let frameSize = DisplaySize(width: width, height: height)
    let previousDecoded = lastObservedDecodedSize
    lastObservedDecodedSize = frameSize
    if let latched = latchedHostSettledSize, sizesMatch(frameSize, latched) {
      let minReady = (maskShownAt ?? now) + minimumDisplayDuration
      let paintReady = isLaunchMode ? (now + launchHostSettledPaintDelay) : now
      hostSettledReadyAt = maxInstant(paintReady, minReady)
      latchedHostSettledSize = nil
    }

    switch mode {
    case .idle:
      return

    case .reconfiguring(let target):
      if sizesMatch(frameSize, target) {
        if let prevAt = lastMatchingFrameAt, now - prevAt <= maxInterFrameGap {
          consecutiveMatchingFrames += 1
        } else {
          consecutiveMatchingFrames = 1
        }
        lastMatchingFrameAt = now
        totalQualifyingFrames += 1
        if consecutiveMatchingFrames >= requiredConsecutiveFrames {
          // Arm the 120ms stability window once >= 2 consecutive matching frames arrive;
          // subsequent same-size 60fps frames must NOT push stableDeadline forward (only display/frame size jumps reset it).
          if stableDeadline == nil {
            stableDeadline = now + reconfigStabilityWindow
          }
        } else {
          stableDeadline = nil
        }
      } else {
        // Dimension mismatch / jump resets streak and stability timer
        consecutiveMatchingFrames = 0
        lastMatchingFrameAt = nil
        stableDeadline = nil
      }

    case .windowLaunch(let confirmed):
      guard confirmed else { return }
      nextKeyframeRetryAt = nil
      if let previousDecoded, totalQualifyingFrames > 0, !sizesMatch(frameSize, previousDecoded) {
        // Dimension jump resets the 100ms stability window
        totalQualifyingFrames = 1
        stableDeadline = now + launchFirstFrameStabilityWindow
      } else {
        totalQualifyingFrames += 1
        if stableDeadline == nil {
          stableDeadline = now + launchFirstFrameStabilityWindow
        }
      }
      lastMatchingFrameAt = now
    }
  }

  /// Processes host `windowSettled(id:width:height:)` signal:
  /// matches `pendingSettleWindowID` AND `currentDecodedSize` within `±2` physical pixels; ignores mismatched IDs.
  @discardableResult
  public func noteHostWindowSettled(
    id: UInt32,
    width: UInt32,
    height: UInt32,
    currentDecodedSize: DisplaySize?,
    now: ContinuousClock.Instant = .now
  ) -> Bool {
    guard isActive else { return false }
    if case .windowLaunch(false) = mode {
      return false
    }
    guard let expectedID = pendingSettleWindowID, expectedID == id else {
      return false
    }
    let settledSize = DisplaySize(width: Int(width), height: Int(height))
    if let explicitDecoded = currentDecodedSize {
      guard sizesMatch(settledSize, explicitDecoded) else {
        return false
      }
      let minReady = (maskShownAt ?? now) + minimumDisplayDuration
      let paintReady = isLaunchMode ? (now + launchHostSettledPaintDelay) : now
      hostSettledReadyAt = maxInstant(paintReady, minReady)
      return true
    }
    if let observed = lastObservedDecodedSize, sizesMatch(settledSize, observed) {
      let minReady = (maskShownAt ?? now) + minimumDisplayDuration
      let paintReady = isLaunchMode ? (now + launchHostSettledPaintDelay) : now
      hostSettledReadyAt = maxInstant(paintReady, minReady)
      return true
    }
    // If host reported windowSettled matching the reconfiguration target before the first new-target frame decoded
    // (while a trailing old-size frame was still draining), latch it until the matching decoded frame lands.
    if case .reconfiguring(let target) = mode {
      guard sizesMatch(settledSize, target) else { return false }
      latchedHostSettledSize = settledSize
      return true
    }
    if lastObservedDecodedSize == nil {
      latchedHostSettledSize = settledSize
      return true
    }
    return false
  }

  public var nextWakeInstant: ContinuousClock.Instant? {
    guard isActive else { return nil }
    let minReady = (maskShownAt ?? .now) + minimumDisplayDuration
    var candidates: [ContinuousClock.Instant] = []
    if let wd = watchdogDeadline {
      candidates.append(wd)
    }
    if let hs = hostSettledReadyAt {
      candidates.append(maxInstant(hs, minReady))
    }
    if let sd = stableDeadline {
      candidates.append(maxInstant(sd, minReady))
    }
    if let kf = nextKeyframeRetryAt, keyframeRetriesSent < maxLaunchKeyframeRetries {
      candidates.append(kf)
    }
    return candidates.min()
  }

  public func pollDueActions(
    now: ContinuousClock.Instant = .now
  ) -> (requestKeyframe: Bool, dismissRecord: MaskHideEvidenceRecord?) {
    guard isActive else { return (false, nil) }
    let shownAt = maskShownAt ?? now
    let minReady = shownAt + minimumDisplayDuration

    // 1. Host windowSettled priority (honoring >= 300ms minimum display duration)
    if let hs = hostSettledReadyAt, now >= maxInstant(hs, minReady) {
      let record = buildRecord(reason: .hostSettled, shownAt: shownAt, now: now)
      reset()
      return (false, record)
    }

    // 2. Frame-evidence stability window (honoring >= 300ms minimum display duration)
    if let sd = stableDeadline, now >= maxInstant(sd, minReady) {
      let reason: MaskDismissReason = switch mode {
      case .reconfiguring: .stable
      case .windowLaunch: .firstFrame
      case .idle: .stable
      }
      let record = buildRecord(reason: reason, shownAt: shownAt, now: now)
      reset()
      return (false, record)
    }

    // 3. 1.5s absolute watchdog fallback
    if let wd = watchdogDeadline, now >= wd {
      let record = buildRecord(reason: .watchdog, shownAt: shownAt, now: now)
      reset()
      return (false, record)
    }

    // 4. Launch-mode 400ms + 250ms * 3 active keyframe retry when 0 frames arrived
    if case .windowLaunch(true) = mode,
       totalQualifyingFrames == 0,
       keyframeRetriesSent < maxLaunchKeyframeRetries,
       let retryAt = nextKeyframeRetryAt,
       now >= retryAt
    {
      keyframeRetriesSent += 1
      if keyframeRetriesSent < maxLaunchKeyframeRetries {
        nextKeyframeRetryAt = retryAt + launchKeyframeRetryInterval
      } else {
        nextKeyframeRetryAt = nil
      }
      return (true, nil)
    }

    return (false, nil)
  }

  private func sizesMatch(_ a: DisplaySize, _ b: DisplaySize) -> Bool {
    abs(a.width - b.width) <= dimensionTolerancePx && abs(a.height - b.height) <= dimensionTolerancePx
  }

  private func maxInstant(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> ContinuousClock.Instant {
    a >= b ? a : b
  }

  private func buildRecord(
    reason: MaskDismissReason,
    shownAt: ContinuousClock.Instant,
    now: ContinuousClock.Instant
  ) -> MaskHideEvidenceRecord {
    let delta = now - shownAt
    let ms = max(0, Int((Double(delta.components.seconds) * 1000.0 + Double(delta.components.attoseconds) * 1e-15).rounded()))
    return MaskHideEvidenceRecord(
      frames: totalQualifyingFrames,
      elapsedMs: ms,
      reason: reason,
      windowID: pendingSettleWindowID
    )
  }
}

/// Launch lifecycle state for App Library and Dock actions so UI can show spinners and non-silent failures.
public enum AppLaunchState: Equatable, Sendable {
  case idle
  case launching(targetKey: String, displayName: String)
  case failed(targetKey: String?, displayName: String, message: String)
}

/// Thread-safe batch collector for incoming `appIcon` blobs so 247 icons don't emit 247 MainActor hops.
private final class IconRelayBatcher: @unchecked Sendable {
  private let lock = NSLock()
  private var pending: [String: Data] = [:]
  private var hasEmittedFirst = false
  private var flushScheduled = false

  enum EnqueueAction {
    case flushNow
    case scheduleTrailing
    case none
  }

  func enqueue(path: String, png: Data) -> EnqueueAction {
    lock.withLock {
      pending[path] = png
      if !hasEmittedFirst {
        hasEmittedFirst = true
        return .flushNow
      }
      if pending.count >= 24 {
        return .flushNow
      }
      if !flushScheduled {
        flushScheduled = true
        return .scheduleTrailing
      }
      return .none
    }
  }

  func drain() -> [String: Data] {
    lock.withLock {
      flushScheduled = false
      let batch = pending
      pending.removeAll(keepingCapacity: true)
      return batch
    }
  }

  func reset() {
    lock.withLock {
      pending.removeAll()
      hasEmittedFirst = false
      flushScheduled = false
    }
  }
}

/// Cached image received from the Mac pasteboard via `ControlResponse.clipboardImage` + `Blob.clipboardImage`.
public struct RemoteClipboardImage: Equatable, Sendable {
  public let info: ClipboardImageInfo
  public let data: Data
  public let receivedAt: Date

  public init(info: ClipboardImageInfo, data: Data, receivedAt: Date = .now) {
    self.info = info
    self.data = data
    self.receivedAt = receivedAt
  }

  public var uiImage: UIImage? {
    UIImage(data: data)
  }

  public var formattedSize: String {
    FileTransferService.formatByteCount(UInt64(data.count))
  }
}

/// Result emitted when Host Batch B answers `ControlRequest.authPromptRespond`.
public struct AuthPromptOutcomeEvent: Equatable, Sendable {
  public let id: UUID
  public let promptID: String
  public let ok: Bool
  public let reason: String?
  public let localizedReason: String?
  public let wasApproval: Bool

  public init(
    id: UUID = UUID(),
    promptID: String,
    ok: Bool,
    reason: String?,
    localizedReason: String?,
    wasApproval: Bool
  ) {
    self.id = id
    self.promptID = promptID
    self.ok = ok
    self.reason = reason
    self.localizedReason = localizedReason
    self.wasApproval = wasApproval
  }
}

/// Result emitted when Host Batch B answers `ControlRequest.restartManagedService`.
public struct ManagedServiceRestartEvent: Equatable, Sendable {
  public let id: UUID
  public let service: ManagedServiceKind
  public let ok: Bool
  public let message: String?
  public let localizedMessage: String

  public init(
    id: UUID = UUID(),
    service: ManagedServiceKind,
    ok: Bool,
    message: String?,
    localizedMessage: String
  ) {
    self.id = id
    self.service = service
    self.ok = ok
    self.message = message
    self.localizedMessage = localizedMessage
  }
}

/// Maps Host Batch B English auth-approval diagnostics into user-facing Chinese guidance.
public enum AuthPromptResultFormatter {
  public static func localizeFailureReason(_ rawReason: String?) -> String {
    let normalized = (rawReason ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if normalized.contains("secure enclave")
      || normalized.contains("cannot be approved programmatically")
      || normalized.contains("no 'use password' fallback")
    {
      return "该弹窗为纯触控 ID 验证，不支持远程密码代批，请在 Mac 上直接确认。"
    }
    if normalized.contains("accessibility permission") {
      return "Mac 端 VeilHost 缺少辅助功能权限，无法代批系统认证弹窗。"
    }
    if normalized.contains("no longer active")
      || normalized.contains("no longer visible")
      || normalized.contains("closed before")
    {
      return "Mac 认证弹窗已关闭。"
    }
    if normalized.contains("already in progress") {
      return "上一条认证审批仍在处理中，请稍候。"
    }
    if normalized.contains("remained open") || normalized.contains("incorrect password") {
      return "密码已提交但弹窗未关闭，请检查保存的 Mac 登录密码是否正确。"
    }
    if normalized.contains("no password field") {
      return "已切换密码模式，但未检测到密码输入框，请稍后重试。"
    }
    if normalized.contains("non-empty password") || normalized.contains("login password is required") {
      return "需要先保存 Mac 登录密码才能远程代批。"
    }
    if normalized.contains("cancel button") {
      return "未能自动点击取消按钮，请在 Mac 上手动取消。"
    }
    return "Mac 端认证代批未能完成，请在 Mac 上查看或重试。"
  }
}

/// Maps Host Batch B process-recovery responses into clear Chinese status and failure messages.
public enum ManagedServiceRestartFormatter {
  public static func localizeResult(
    service: ManagedServiceKind,
    ok: Bool,
    rawMessage: String?
  ) -> String {
    if ok {
      switch service {
      case .pinnaceHostSelf:
        return "正在重启 Mac 宿主，即将自动重连…"
      case .orca:
        return "已重启 Mac 上的 Orca"
      }
    }
    let normalized = (rawMessage ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if normalized.contains("not installed") {
      switch service {
      case .orca:
        return "Mac 上未安装 /Applications/Orca.app，无法重启。"
      case .pinnaceHostSelf:
        return "Mac 上未在 /Applications/PinnaceHost.app 运行，拒绝自重启。"
      }
    }
    if normalized.contains("failed to launch") || normalized.contains("failed to schedule") {
      switch service {
      case .orca:
        return "拉起 Mac 上的 Orca 失败，请检查安装状态后重试。"
      case .pinnaceHostSelf:
        return "计划重启 Mac 宿主失败，请稍后重试。"
      }
    }
    switch service {
    case .orca:
      return "重启 Mac 上 Orca 失败，请稍后重试。"
    case .pinnaceHostSelf:
      return "重启 Mac 宿主失败，请稍后重试。"
    }
  }
}

/// Manages one full Pinnace `v0.1.4` (and Batch A/B opt-in extension) client session lifecycle.
@MainActor
@Observable
public final class PinnaceSessionClient {
  public enum State: Equatable, Sendable {
    case idle
    case connecting(target: String)
    case awaitingCodeEntry(hostKey: String, hostName: String, error: String?)
    case verifyingCode(hostKey: String, hostName: String)
    case awaitingPassword(user: MacUser, hostKey: String, hostName: String, error: String?)
    case verifyingPassword(user: MacUser, hostKey: String, hostName: String)
    case startingSession(host: HostInfo)
    case streaming
    case reconfiguring(display: DisplaySize)
    case reconnecting(attempt: Int, reason: String)
    case failed(message: String)
  }

  public private(set) var state: State = .idle {
    didSet {
      guard state != oldValue else { return }
      let snapshot = state
      stateObservers.notify(snapshot)
      reconcileAppLibraryCalibrationLoop()
    }
  }
  /// True while auto-reconnect retries are active after an unexpected mid-session drop (keeps dial probes in `.reconnecting`).
  public private(set) var isAutoReconnecting: Bool = false
  public private(set) var reconnectDialTarget: String? = nil
  public private(set) var recoveryState = HostRecoveryState()
  public private(set) var reconnectRecoveryEpoch: UInt64 = 0

  public var activeTrustedHost: TrustedHost? {
    guard let hostKey = activeHostKey, !hostKey.isEmpty else { return nil }
    return trustedStore.host(forKey: hostKey)
  }
  /// Mac audio preference (on by default). Muting also tells the host to stop sending silent frames.
  public private(set) var audioMuted: Bool =
    UserDefaults.standard.object(forKey: PinnaceSessionClient.audioMutedDefaultsKey) as? Bool ?? false

  private static let audioMutedDefaultsKey = "veil.session.audioMuted"
  public static let clipboardSyncEnabledDefaultsKey = AppSettings.clipboardSyncEnabledDefaultsKey
  public static let clipboardImageAutoSyncEnabledDefaultsKey = AppSettings.clipboardImageAutoSyncEnabledDefaultsKey
  public private(set) var isClipboardSyncEnabled: Bool
  public private(set) var isClipboardImageAutoSyncEnabled: Bool

  public private(set) var hostInfo: HostInfo?
  public private(set) var hostFeatures: Set<HostFeature> = []
  public private(set) var hasReceivedHostFeaturesExtension: Bool = false
  public private(set) var activeEndpoint: HostEndpoint?
  public private(set) var currentDialingEndpoint: HostEndpoint?
  public private(set) var activePeerIP: String?
  public private(set) var activeHostKey: String?

  public var resolvedConnectionTargetHost: String? {
    if let peer = activePeerIP?.trimmingCharacters(in: .whitespacesAndNewlines), !peer.isEmpty {
      return peer
    }
    if let active = activeEndpoint?.host.trimmingCharacters(in: .whitespacesAndNewlines), !active.isEmpty {
      return active
    }
    if let dialing = currentDialingEndpoint?.host.trimmingCharacters(in: .whitespacesAndNewlines), !dialing.isEmpty {
      return dialing
    }
    return pendingEndpoints.first?.host
  }
  public private(set) var carrier: TransportCarrier?
  public private(set) var rttMs: UInt32 = 0
  public private(set) var pathKind: TransportPathKind = .unknown
  public private(set) var routeSource: ActiveRouteSource?
  public private(set) var dialPhase: ConnectionDialPhase = .idle
  public private(set) var lastHandshakeDurationMs: Int?
  public private(set) var isSameTailnetUser: Bool = false
  public private(set) var lastConnectionRaceReport: ConnectionRaceReport?

  public var tailscaleDiagnosticsSnapshot: TailscaleSessionDiagnostics {
    let snap = telemetry.snapshot()
    let systemSummary = tailnetService?.systemTunnelSummary ?? .empty
    let preferredDerpID = tailnetService?.embeddedPreferredDerpID
    let cachedPeerIP = tailnetService?.cachedPeerIP(forHostKey: activeHostKey)
    let cleanPeer: String? = activePeerIP.flatMap { raw in
      let norm = ConnectionAddressClassifier.normalizeHost(raw)
      return (!norm.isEmpty && !ConnectionAddressClassifier.isPlaceholderHost(norm)) ? norm : nil
    }

    let channelTitle: String
    let deliveryTitle: String
    switch routeSource {
    case .systemTailscale:
      channelTitle = systemSummary.mode == .proxyVPNTunnel ? "系统/Surge 直连" : "系统 Tailscale 直连"
      deliveryTitle = "直连 / 系统 VPN"
    case .embeddedTailnetDirect:
      channelTitle = "应用内 Tailscale 直连"
      deliveryTitle = "直连 P2P"
    case .embeddedTailnetRelay:
      channelTitle = "应用内 Tailscale DERP 中继"
      deliveryTitle = "DERP 中继"
    case .lan:
      channelTitle = "局域网直连"
      deliveryTitle = "直连 P2P"
    case .internet:
      channelTitle = "公网直连"
      deliveryTitle = "直连 P2P"
    case .cloudflareP2P:
      channelTitle = "Cloudflare P2P"
      deliveryTitle = "直连 P2P"
    case .cloudflareRelay:
      channelTitle = "Cloudflare TURN 中继"
      deliveryTitle = "TURN 中继"
    case nil:
      channelTitle = pathKind != .unknown ? pathKind.displayName : "未连接"
      deliveryTitle = pathKind.isRelay ? "中继" : "—"
    }

    let isRelayed = (routeSource == .embeddedTailnetRelay || routeSource == .cloudflareRelay || pathKind.isRelay)
    let isTSRoute = routeSource?.isTailscale == true || (cleanPeer.map { TailscaleAddressDetector.isTailnetAddress($0) } ?? false)

    let peerRole: String?
    switch routeSource {
    case .systemTailscale:
      if let cachedPeerIP, let cleanPeer, cachedPeerIP != cleanPeer {
        peerRole = "系统节点（区别于宿主内置节点 \(cachedPeerIP)）"
      } else if systemSummary.mode == .proxyVPNTunnel {
        peerRole = "系统 / Surge 接管对端节点"
      } else {
        peerRole = "系统 Tailscale 节点"
      }
    case .embeddedTailnetDirect, .embeddedTailnetRelay:
      peerRole = "宿主内置节点 (-pinnace)"
    default:
      peerRole = nil
    }

    let endpointText: String
    if routeSource == .embeddedTailnetRelay {
      let regionLabel = TailscaleDERPRegionCatalog.displayLabel(for: preferredDerpID)
      if let cleanPeer {
        endpointText = "DERP (\(regionLabel)) · \(cleanPeer)"
      } else {
        endpointText = "DERP (\(regionLabel))"
      }
    } else {
      endpointText = resolvedWinningAddressDisplay
    }

    let derpLabel: String
    if routeSource == .embeddedTailnetRelay {
      derpLabel = TailscaleDERPRegionCatalog.displayLabel(for: preferredDerpID)
    } else if routeSource == .embeddedTailnetDirect {
      if let preferredDerpID {
        derpLabel = "未使用（直连） · 首选 \(TailscaleDERPRegionCatalog.displayLabel(for: preferredDerpID))"
      } else {
        derpLabel = "未使用（直连）"
      }
    } else if routeSource == .systemTailscale {
      if let preferredDerpID {
        derpLabel = "未使用（系统路径） · 内置首选 \(TailscaleDERPRegionCatalog.displayLabel(for: preferredDerpID))"
      } else {
        derpLabel = "未使用（系统路径）"
      }
    } else if let preferredDerpID {
      derpLabel = TailscaleDERPRegionCatalog.displayLabel(for: preferredDerpID)
    } else {
      derpLabel = "—"
    }

    let liveMbps = max(liveBitrateKbps, snap.rolling1sBitrateKbps) / 1000.0
    let avgMbps = snap.avgBitrateKbps / 1000.0
    let peakMbps = snap.peak1sBitrateKbps / 1000.0

    return TailscaleSessionDiagnostics(
      routeSource: routeSource,
      channelKindTitle: channelTitle,
      deliveryModeTitle: deliveryTitle,
      isRelayed: isRelayed,
      isTailscaleRoute: isTSRoute,
      peerName: hostInfo?.computerName ?? activeEndpoint?.host,
      peerIP: cleanPeer,
      peerRoleLabel: peerRole,
      cachedEmbeddedPeerIP: cachedPeerIP,
      endpointDisplay: endpointText,
      derpRegionID: preferredDerpID,
      derpRegionLabel: derpLabel,
      isCustomDerpWarningActive: (tailnetService?.isEmbeddedRunning == true)
        && TailscaleDERPRegionCatalog.isCustomRegion(preferredDerpID),
      handshakeDurationMs: lastHandshakeDurationMs,
      rttMs: rttMs,
      carrier: carrier,
      liveThroughputMbps: liveMbps,
      avgThroughputMbps: avgMbps,
      peakThroughputMbps: peakMbps,
      systemTunnelSummary: systemSummary,
      embeddedConnected: tailnetService?.isEmbeddedConnected == true,
      embeddedHostname: tailnetService?.embeddedHostname,
      embeddedIPv4: tailnetService?.embeddedIPv4,
      embeddedTailnetName: tailnetService?.embeddedTailnetName,
      embeddedPeerCount: tailnetService?.embeddedPeerCount ?? 0,
      embeddedPreferredDerpDisplay: tailnetService?.preferredDerpDisplay ?? "未知",
      raceReport: lastConnectionRaceReport
    )
  }

  public var resolvedCompactWinningAddressDisplay: String {
    if routeSource == .cloudflareRelay {
      if let peer = activePeerIP?.trimmingCharacters(in: .whitespacesAndNewlines),
         !peer.isEmpty,
         !ConnectionAddressClassifier.isPlaceholderHost(peer)
      {
        return ConnectionAddressClassifier.normalizeHost(peer)
      }
      return "TURN 中继"
    }
    if routeSource == .embeddedTailnetRelay {
      if let peer = activePeerIP?.trimmingCharacters(in: .whitespacesAndNewlines),
         !peer.isEmpty,
         !ConnectionAddressClassifier.isPlaceholderHost(peer)
      {
        return ConnectionAddressClassifier.normalizeHost(peer)
      }
      if let endpoint = activeEndpoint, !ConnectionAddressClassifier.isPlaceholderHost(endpoint.host) {
        return endpoint.displayString
      }
      return "DERP 中继"
    }
    if let endpoint = activeEndpoint, !ConnectionAddressClassifier.isPlaceholderHost(endpoint.host) {
      if let peer = activePeerIP?.trimmingCharacters(in: .whitespacesAndNewlines),
         !peer.isEmpty,
         !ConnectionAddressClassifier.isPlaceholderHost(peer)
      {
        let lowerHost = ConnectionAddressClassifier.normalizeHost(endpoint.host).lowercased()
        let isHostname = lowerHost.hasSuffix(".local") || lowerHost.hasSuffix(".ts.net")
        if isHostname && endpoint.port == Relay.defaultPort {
          return ConnectionAddressClassifier.normalizeHost(peer)
        }
      }
      return endpoint.displayString
    }
    if let peer = activePeerIP?.trimmingCharacters(in: .whitespacesAndNewlines),
       !peer.isEmpty,
       !ConnectionAddressClassifier.isPlaceholderHost(peer)
    {
      return ConnectionAddressClassifier.normalizeHost(peer)
    }
    return ""
  }

  public var resolvedWinningAddressDisplay: String {
    if routeSource == .cloudflareRelay {
      if let peer = activePeerIP?.trimmingCharacters(in: .whitespacesAndNewlines),
         !peer.isEmpty,
         !ConnectionAddressClassifier.isPlaceholderHost(peer)
      {
        return ConnectionAddressClassifier.normalizeHost(peer)
      }
      return "Cloudflare TURN"
    }
    if routeSource == .embeddedTailnetRelay {
      if let peer = activePeerIP?.trimmingCharacters(in: .whitespacesAndNewlines),
         !peer.isEmpty,
         !ConnectionAddressClassifier.isPlaceholderHost(peer)
      {
        return ConnectionAddressClassifier.normalizeHost(peer)
      }
      if let endpoint = activeEndpoint, !ConnectionAddressClassifier.isPlaceholderHost(endpoint.host) {
        return endpoint.displayString
      }
      return "Tailscale DERP"
    }
    let cleanEndpoint: HostEndpoint? = activeEndpoint.flatMap { ep in
      ConnectionAddressClassifier.isPlaceholderHost(ep.host) ? nil : ep
    }
    let cleanPeer: String? = activePeerIP.flatMap { raw in
      let norm = ConnectionAddressClassifier.normalizeHost(raw)
      return (!norm.isEmpty && !ConnectionAddressClassifier.isPlaceholderHost(norm)) ? norm : nil
    }
    if let cleanEndpoint, let cleanPeer {
      let normEndpoint = ConnectionAddressClassifier.normalizeHost(cleanEndpoint.host).lowercased()
      if normEndpoint != cleanPeer.lowercased() {
        return "\(cleanEndpoint.displayString) (\(cleanPeer))"
      }
      return cleanEndpoint.displayString
    }
    if let cleanEndpoint {
      return cleanEndpoint.displayString
    }
    if let cleanPeer {
      return cleanPeer
    }
    return "—"
  }
  public private(set) var displaySize: DisplaySize?
  public private(set) var videoCodec: VideoCodec = .hevc
  public private(set) var streamQuality: StreamQuality?
  public private(set) var controller: Controller = .nobody
  public private(set) var showsWindow: Bool = false
  public private(set) var activeWindow: (id: UInt32, pid: Int32)?
  public private(set) var activeAppPath: String?
  public enum UnlockCredentialSource: Sendable, Equatable {
    case manual
    case savedBiometric
  }

  public private(set) var lockedUser: MacUser?
  public private(set) var unlockError: String?
  public private(set) var isUnlocking: Bool = false
  public private(set) var savedCredentialInvalidatedSequence: UInt64 = 0
  public private(set) var launcher: LauncherContents?
  public private(set) var launcherUpdatedAt: Date?
  public private(set) var launcherRevision: UInt64 = 0
  public private(set) var isFetchingLauncher: Bool = false
  public private(set) var currentUserConnectionEpoch: UInt64 = 0
  public private(set) var hasRenderedFirstSampleInCurrentConnection: Bool = false
  public private(set) var appIcons: [String: Data] = [:]
  public private(set) var windowThumbnails: [UInt32: Data] = [:]
  public private(set) var thumbnailRevision: Int = 0
  public private(set) var awaitingWindowAppName: String?
  public private(set) var launchingAppPath: String?
  public private(set) var launchState: AppLaunchState = .idle
  public private(set) var launchStartedAt: Date?
  public private(set) var isWindowTransitionCurtainVisible: Bool = false
  public private(set) var launchSuccessCount: Int = 0
  public private(set) var pendingLaunchWindowID: UInt32?
  public private(set) var menuBar: MenuBar?
  public private(set) var fetchedMenus: [Int: [MenuItem]] = [:]
  public private(set) var loadingMenuIndices: Set<Int> = []
  public private(set) var menuError: String?
  public private(set) var touchBarPID: Int32?
  public private(set) var touchBarItems: [TouchBarItem] = []
  public private(set) var adaptiveDataSaverEnabled: Bool = false
  public private(set) var hostQualitySettings: HostQualitySettings = .default
  public private(set) var textInputState: TextInputState?
  public private(set) var textInputEventSequence: UInt64 = 0
  public private(set) var lastTextInputEventKind: TextInputEventKind = .none
  public private(set) var bottleMessage: String?
  public private(set) var receivedVideoFrames: Int = 0
  public private(set) var initialVideoFrameImage: UIImage?
  public private(set) var decodedWindowFrameReady: Bool = false
  public struct SessionToastEvent: Equatable, Sendable {
    public let id: UUID
    public let message: String
    public let systemImage: String

    public init(id: UUID = UUID(), message: String, systemImage: String = "exclamationmark.circle") {
      self.id = id
      self.message = message
      self.systemImage = systemImage
    }
  }

  public struct PendingWindowCloseRecord: Equatable, Sendable {
    public let requestedAt: ContinuousClock.Instant
    public let pid: Int32

    public init(requestedAt: ContinuousClock.Instant, pid: Int32) {
      self.requestedAt = requestedAt
      self.pid = pid
    }
  }

  public static let pendingWindowCloseTTL: Duration = .seconds(8)
  /// How long after a close request the client re-reads the host's window list to prove the close landed.
  static let closeVerificationDelay: Duration = .milliseconds(1_200)
  public static let defaultAppLibraryCalibrationInterval: Duration = .milliseconds(2_500)
  public static let defaultDockActionReconcileOffsets: [Duration] = [
    .milliseconds(250),
    .milliseconds(800),
    .milliseconds(1_600),
  ]
  static let launcherFetchInFlightTimeout: Duration = .seconds(3)
  public static let noDockMenuToastText = "这个 App 没有 Dock 菜单"
  public static let menuActionSlowCaptionText = "正在打开…"
  public static let menuActionTimeoutToastText = "操作未打开新窗口或响应超时"

  public enum MenuActionLoadingPhase: Equatable, Sendable {
    case hidden
    case spinnerOnly
    case slowCaption(String)
  }

  public private(set) var menuActionLoadingPhase: MenuActionLoadingPhase = .hidden

  public private(set) var lastBannerMessage: String?
  public private(set) var latestToastEvent: SessionToastEvent?
  public private(set) var pendingClosingWindows: [UInt32: PendingWindowCloseRecord] = [:]
  private var pendingCloseOrder: [UInt32] = []
  private var closingActiveWindowID: UInt32?
  private var resizeMaskPrewarmEpoch: Int = 0
  public private(set) var hasNoDisplayableWindowAfterClose: Bool = false

  /// Active non-expired window IDs currently awaiting host close confirmation (`[windowID: timestamp]` backed).
  public var pendingClosingWindowIDs: Set<UInt32> {
    let now = ContinuousClock.now
    var active = Set<UInt32>()
    for (winID, record) in pendingClosingWindows where now - record.requestedAt < Self.pendingWindowCloseTTL {
      active.insert(winID)
    }
    return active
  }
  public private(set) var loadingDockMenuPath: String?
  public private(set) var activeDockMenuPath: String?
  public private(set) var activeDockMenuItems: [MenuItem]?
  private struct PendingDockActionReconciliation {
    let generation: UInt64
    let epoch: UInt64
    let canonicalAppPath: String
    let baselineWindowIDs: Set<UInt32>
    let wasAppRunningOrHadWindows: Bool
    let isQuitAction: Bool
  }

  private var dockMenuTimeoutTask: Task<Void, Never>?
  private var dockActionReconcileTask: Task<Void, Never>?
  private var dockActionReconcileGeneration: UInt64 = 0
  private var pendingDockActionReconciliation: PendingDockActionReconciliation?
  private var launcherAppliedGeneration: UInt64 = 0
  private var lastLauncherReceivedInstant: ContinuousClock.Instant?
  private var lastLauncherFetchSentInstant: ContinuousClock.Instant?
  private var isAppLibraryVisible: Bool = false
  private var isAppForegroundActive: Bool = true
  private var appLibraryCalibrationTask: Task<Void, Never>?
  private var appLibraryCalibrationGeneration: UInt64 = 0
  internal var appLibraryCalibrationInterval: Duration = PinnaceSessionClient.defaultAppLibraryCalibrationInterval
  internal var dockActionReconcileOffsets: [Duration] = PinnaceSessionClient.defaultDockActionReconcileOffsets
  internal var closeVerificationProbeOffsets: [Duration] = [.milliseconds(250), .milliseconds(800)]
  internal var closeVerificationFinalDelay: Duration = PinnaceSessionClient.closeVerificationDelay
  internal var isAppLibraryCalibrationActive: Bool { appLibraryCalibrationTask != nil }
  internal var isDockActionReconciliationActive: Bool { dockActionReconcileTask != nil }
  private var dockMenuRequestGeneration: UInt64 = 0
  private var pendingDockMenuRequest: (generation: UInt64, path: String)?
  public private(set) var liveDecodeFPS: Double = 0
  public private(set) var liveDisplayFPS: Double = 0
  public private(set) var liveBitrateKbps: Double = 0
  public private(set) var liveAudioJitterStats: AudioJitterStats?
  public var isAudioActivelyPlaying: Bool {
    !audioMuted && (liveAudioJitterStats?.isAudioActivelyPlaying ?? false)
  }
  public private(set) var ttffMs: Int?
  public private(set) var committedDisplaySize: DisplaySize?
  public private(set) var reconfigurationCommitCount: Int = 0
  public private(set) var reconfigurationTimeoutCount: Int = 0
  public private(set) var reconfigurationSuppressedCount: Int = 0
  public private(set) var isTransitionMaskVisible: Bool = false
  public var isLaunchTransitionMaskActive: Bool {
    isTransitionMaskVisible && (isWindowTransitionCurtainVisible || maskEvidenceMachine.isLaunchMode)
  }
  public private(set) var pendingSettleWindowID: UInt32?
  public private(set) var latestDecodedFrameSize: DisplaySize?
  public private(set) var lastMaskHideRecord: MaskHideEvidenceRecord?
  public private(set) var maskHideHistory: [MaskHideEvidenceRecord] = []
  public private(set) var isMaskDebugBadgeVisible: Bool = false
  public var optsInWindowSettled: Bool = true
  public private(set) var hasSubscribedWindowSettled: Bool = false
  public private(set) var windowSettledSubscribeCount: Int = 0
  public private(set) var unsubscribedWindowSettledIgnoredCount: Int = 0
  public private(set) var receivedWindowSettledEvents: [ReceivedWindowSettledEvent] = []
  public private(set) var remoteClipboardText: String?
  public private(set) var hasSubscribedClipboard: Bool = false
  public private(set) var remoteClipboardImage: RemoteClipboardImage?
  public private(set) var hasSubscribedClipboardImage: Bool = false
  public private(set) var hasSubscribedHostFiles: Bool = false
  public private(set) var remoteCursorShape: CursorShape? = nil
  public private(set) var hasSubscribedCursorShape: Bool = false
  public private(set) var activeAuthPrompt: AuthPromptInfo? = nil
  public private(set) var hasSubscribedAuthPrompts: Bool = false
  public private(set) var isRespondingToAuthPrompt: Bool = false
  public private(set) var latestAuthPromptOutcome: AuthPromptOutcomeEvent? = nil
  public private(set) var restartingManagedService: ManagedServiceKind? = nil
  public private(set) var latestManagedServiceRestartEvent: ManagedServiceRestartEvent? = nil
  public private(set) var activeDesktopMode: DesktopMode = .singleApp
  public private(set) var preferredBuiltInDesktopMode: DesktopMode = .singleApp
  public private(set) var preferredAudioProfile: AudioProfile = {
    if let raw = UserDefaults.standard.string(forKey: AppSettings.preferredAudioProfileDefaultsKey),
       let pref = AudioQualityPreference(rawValue: raw)
    {
      return pref.protocolProfile
    }
    return .auto
  }()
  public private(set) var preferredAudioDeliveryMode: AudioDeliveryMode = {
    if let raw = UserDefaults.standard.object(forKey: AppSettings.audioDeliveryModeDefaultsKey) as? String,
       let mode = AudioDeliveryMode(storageKey: raw)
    {
      return mode
    }
    if UserDefaults.standard.object(forKey: AppSettings.audioDeliveryModeDefaultsKey) != nil,
       let mode = AudioDeliveryMode(rawValue: UserDefaults.standard.integer(forKey: AppSettings.audioDeliveryModeDefaultsKey))
    {
      return mode
    }
    return .qualityPriority
  }()
  public private(set) var preferredMuteHostAudio: Bool = {
    if UserDefaults.standard.object(forKey: AppSettings.muteHostAudioDefaultsKey) != nil {
      return UserDefaults.standard.bool(forKey: AppSettings.muteHostAudioDefaultsKey)
    }
    return true
  }()
  public private(set) var activeAudioConfig: AudioStreamConfig? = nil

  @ObservationIgnored
  public let clipboardMonitor: ClipboardSyncMonitor

  @ObservationIgnored
  public let fileTransferService: FileTransferService

  @ObservationIgnored
  public let streamQualityMonitor = StreamQualityMonitor()

  @ObservationIgnored
  public let adaptiveQualityController = AdaptiveStreamQualityController()

  @ObservationIgnored
  public let remoteCameraService = RemoteCameraCaptureService()

  public private(set) var isPictureInPicturePowerSaveActive: Bool = false
  public private(set) var appliedEncodingScale: Double = 1.0
  public private(set) var activeCameraWant: CameraWant? = nil
  private let targetSessionMaxFPS: Int = 60
  private var lastSentMaxBitrateBps: Int? = nil
  private var lastSentMaxFPS: Int? = nil
  private var lastSentEncodingScale: Double? = nil

  public var supportsCamera: Bool {
    hostFeatures.contains(.camera)
  }

  public var supportsDynamicStreamControl: Bool {
    hostFeatures.contains(.dynamicStreamControl)
  }

  public var supportsRichClipboard: Bool {
    hostFeatures.contains(.richClipboard)
  }

  public var supportsFileTransfer: Bool {
    hostFeatures.contains(.fileTransfer)
  }

  public var supportsStylusPressure: Bool {
    hostFeatures.contains(.stylusPressure)
  }

  public var supportsAuthApproval: Bool {
    hostFeatures.contains(.authApproval)
  }

  public var supportsProcessRecovery: Bool {
    hostFeatures.contains(.processRecovery)
  }

  public var supportsCursorShape: Bool {
    hostFeatures.contains(.cursorShape)
  }

  public var supportsFullDesktop: Bool {
    hostFeatures.contains(.fullDesktop)
  }

  public var supportsHighFidelityAudio: Bool {
    hostFeatures.contains(.highFidelityAudio)
  }

  @ObservationIgnored
  public let maskEvidenceMachine = MaskDismissalEvidenceMachine()
  private var maskEvidenceDriverTask: Task<Void, Never>?
  private var maskDebugBadgeAutoHideTask: Task<Void, Never>?
  #if DEBUG
  public var debugPinMaskBadge: Bool = false
  public var debugHideTouchBarForCapture: Bool = false
  public var debugSimulateTouchBarEnabled: Bool = false

  public func hideMaskDebugBadgeImmediately() {
    maskDebugBadgeAutoHideTask?.cancel()
    isMaskDebugBadgeVisible = false
    debugPinMaskBadge = false
  }

  public func debugSetSimulatedTouchBarItems(_ items: [TouchBarItem]?) {
    if let items, !items.isEmpty {
      debugSimulateTouchBarEnabled = true
      touchBarPID = activeWindow?.pid ?? touchBarPID ?? 1
      touchBarItems = items
    } else {
      debugSimulateTouchBarEnabled = false
      touchBarItems = []
      touchBarPID = nil
    }
  }

  public func debugEnterSimulatedStreamingSession(previewImage: UIImage? = nil) {
    let simulatedInfo = HostInfo(
      computerName: "MacBook Pro",
      platform: .macos,
      features: [.launcher, .menuBar, .touchBar, .textInput, .fullDesktop],
      controller: nil,
      locked: nil
    )
    hostInfo = simulatedInfo
    hostFeatures = Set(simulatedInfo.features)
    activeHostKey = "debug-sim-host"
    activeEndpoint = HostEndpoint(host: "127.0.0.1", port: 5988)
    carrier = .quic
    rttMs = 3
    pathKind = .lan
    routeSource = .lan
    dialPhase = .connected(routeSource: .lan, address: "127.0.0.1")
    controller = .you
    lockedUser = nil
    activeWindow = (id: 101, pid: 200)
    activeAppPath = "/Applications/Safari.app"
    initialVideoFrameImage = previewImage
    hasRenderedFirstSampleInCurrentConnection = true
    menuBar = MenuBar(
      pid: 200,
      appName: "Safari 浏览器",
      titles: ["Safari 浏览器", "文件", "编辑", "显示", "历史记录", "书签", "窗口", "帮助"]
    )
    launcher = LauncherContents(
      windows: [
        LauncherWindow(id: 101, pid: 200, title: "Apple — Safari", appName: "Safari 浏览器", appPath: "/Applications/Safari.app", width: 1280, height: 800),
        LauncherWindow(id: 102, pid: 201, title: "文稿", appName: "访达", appPath: "/System/Library/CoreServices/Finder.app", width: 960, height: 640),
        LauncherWindow(id: 103, pid: 201, title: "下载", appName: "访达", appPath: "/System/Library/CoreServices/Finder.app", width: 960, height: 640),
        LauncherWindow(id: 104, pid: 202, title: "zsh — 120×40", appName: "终端", appPath: "/System/Applications/Utilities/Terminal.app", width: 900, height: 580),
      ],
      dock: [
        DockApp(path: "/System/Library/CoreServices/Finder.app", name: "访达", isRunning: true),
        DockApp(path: "/Applications/Safari.app", name: "Safari 浏览器", isRunning: true),
        DockApp(path: "/System/Applications/Utilities/Terminal.app", name: "终端", isRunning: true),
        DockApp(path: "/System/Applications/Notes.app", name: "备忘录", isRunning: false),
      ],
      apps: [
        LauncherApp(path: "/Applications/Safari.app", name: "Safari 浏览器", fileName: "Safari"),
        LauncherApp(path: "/System/Library/CoreServices/Finder.app", name: "访达", fileName: "Finder"),
        LauncherApp(path: "/System/Applications/Utilities/Terminal.app", name: "终端", fileName: "Terminal"),
        LauncherApp(path: "/System/Applications/Notes.app", name: "备忘录", fileName: "Notes"),
        LauncherApp(path: "/System/Applications/Preview.app", name: "预览", fileName: "Preview"),
        LauncherApp(path: "/System/Applications/System Settings.app", name: "系统设置", fileName: "System Settings"),
      ]
    )
    touchBarPID = 200
    touchBarItems = [
      .buttons([TouchBarButton(path: [0], title: "完成", symbol: "checkmark", isSelected: true)]),
      .buttons([
        TouchBarButton(path: [1, 0], symbol: "chevron.backward"),
        TouchBarButton(path: [1, 1], symbol: "chevron.forward"),
      ]),
      .buttons([TouchBarButton(path: [2], title: "新建标签", symbol: "plus")]),
      .buttons([TouchBarButton(path: [3], title: "标记", symbol: "pencil.tip.crop.circle")]),
      .slider(TouchBarSlider(path: [4], symbol: "sun.max", value: 0.72)),
    ]
    debugSimulateTouchBarEnabled = true
    state = .streaming
  }

  public func debugSetSimulatedDesktopMode(_ mode: DesktopMode) {
    guard activeHostKey == "debug-sim-host" else { return }
    preferredBuiltInDesktopMode = mode
    activeDesktopMode = mode
    let size = mode == .fullDesktop
      ? DisplaySize(width: 2560, height: 1600)
      : DisplaySize(width: 1280, height: 800)
    committedDisplaySize = size
    displaySize = size
  }
  #endif

  /// True while the session is actively streaming or reconfiguring its virtual display swapchain.
  public var isActiveStreamingSession: Bool {
    switch state {
    case .streaming, .reconfiguring:
      true
    default:
      false
    }
  }

  public var isReconfiguring: Bool {
    if case .reconfiguring = state { return true }
    return false
  }

  public var isFirstVideoFrameReady: Bool {
    initialVideoFrameImage != nil
  }

  public var isInteractivePairingState: Bool {
    switch state {
    case .awaitingCodeEntry, .verifyingCode, .awaitingPassword, .verifyingPassword:
      true
    default:
      false
    }
  }

  public var supportsMenuBar: Bool {
    hostFeatures.contains(.menuBar)
  }

  public var supportsTouchBar: Bool {
    hostFeatures.contains(.touchBar)
  }

  /// True only when the host declares `.touchBar` capability, the active window/app PID (when known) matches `touchBarPID`,
  /// and the frontmost Mac app reported at least one actionable Touch Bar control.
  public var hasActiveTouchBar: Bool {
    #if DEBUG
    if debugHideTouchBarForCapture {
      return false
    }
    if debugSimulateTouchBarEnabled, !touchBarItems.isEmpty {
      return true
    }
    #endif
    guard supportsTouchBar, !touchBarItems.isEmpty else { return false }
    if let activePID = activeWindow?.pid, let tbPID = touchBarPID, activePID != tbPID {
      return false
    }
    if let appPath = activeAppPath, !appPath.isEmpty,
       let tbPID = touchBarPID,
       let tbPath = resolveAppPath(pid: tbPID, appName: menuBar?.pid == tbPID ? menuBar?.appName : nil),
       tbPath != appPath
    {
      return false
    }
    return touchBarItems.contains { item in
      switch item {
      case .buttons(let buttons):
        return buttons.contains(where: \.isEnabled)
      case .scrubber(_, let items):
        return items.contains(where: \.isEnabled)
      case .slider:
        return true
      }
    }
  }

  public var currentAppDisplayInfo: (name: String, path: String?) {
    if case .launching(_, let displayName) = launchState {
      return (displayName, launchingAppPath ?? pendingLaunchAppPath ?? activeAppPath)
    }
    if let awaiting = awaitingWindowAppName, !awaiting.isEmpty {
      return (awaiting, launchingAppPath ?? pendingLaunchAppPath ?? activeAppPath)
    }
    if let fence = activePendingAppSwitchFence() {
      if let bar = menuBar {
        let resolvedPath = resolveAppPath(pid: bar.pid, appName: bar.appName) ?? activeAppPath
        if doesAppMatchSwitchFence(fence: fence, pid: bar.pid, appName: bar.appName, appPath: resolvedPath, windowID: nil) {
          let trimmedName = bar.appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
          if !trimmedName.isEmpty {
            return (trimmedName, resolvedPath)
          }
        }
      }
      return (fence.targetAppName, fence.targetAppPath ?? activeAppPath)
    }
    if let bar = menuBar {
      let resolvedPath = resolveAppPath(pid: bar.pid, appName: bar.appName) ?? activeAppPath
      let trimmedName = bar.appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !trimmedName.isEmpty {
        return (trimmedName, resolvedPath)
      }
      if let resolvedPath {
        return (resolveAppName(forPath: resolvedPath), resolvedPath)
      }
    }
    if let winID = activeWindow?.id,
       let win = launcher?.windows.first(where: { $0.id == winID })
    {
      return (win.appName, win.appPath)
    }
    if let path = activeAppPath, !path.isEmpty {
      return (resolveAppName(forPath: path), path)
    }
    return (SessionHUDFormatting.compactHostName(hostInfo?.computerName ?? activeEndpoint?.host), nil)
  }

  /// Resolves the active app path & display name strictly along `launchingAppPath ?? pendingLaunchAppPath ?? activeAppPath`
  /// for the M5-6b resize mask, returning `(nil, nil)` when no active app path is known yet (never falling back to host name or querying the host).
  public var resizeMaskAppCandidate: (name: String?, path: String?) {
    let prioritizedPath = [launchingAppPath, pendingLaunchAppPath, activeAppPath]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first(where: { !$0.isEmpty })

    if case .launching(_, let displayName) = launchState {
      let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return (trimmed, prioritizedPath)
      }
    }
    if let awaiting = awaitingWindowAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !awaiting.isEmpty {
      return (awaiting, prioritizedPath)
    }
    guard let path = prioritizedPath else {
      return (nil, nil)
    }
    if let bar = menuBar,
       let barPath = resolveAppPath(pid: bar.pid, appName: bar.appName),
       barPath == path,
       let barName = bar.appName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !barName.isEmpty
    {
      return (barName, path)
    }
    let resolved = resolveAppName(forPath: path).trimmingCharacters(in: .whitespacesAndNewlines)
    return (resolved.isEmpty ? nil : resolved, path)
  }

  /// Builds the three-tier M5-6b resize mask presentation content strictly from O(1) in-memory `NSCache` state
  /// (zero host traffic, zero main-thread disk I/O or synchronous PNG decoding; misses return `.placeholderAndName` and prewarm asynchronously).
  public var resizeMaskPresentationContent: ResizeMaskPresentationContent {
    _ = resizeMaskPrewarmEpoch
    let candidate = resizeMaskAppCandidate
    let statusOverride: String? = maskEvidenceMachine.isLaunchMode ? ResizeMaskPresentationContent.launchingStatusText : nil
    guard let appName = candidate.name, !appName.isEmpty else {
      return .resolve(appName: nil, icon: nil, customStatusText: statusOverride)
    }
    let hostKey = activeHostKey ?? ""
    let cachedIcon: UIImage?
    if let path = candidate.path, !path.isEmpty {
      cachedIcon = iconCache.cachedImageMemoryOnly(
        forPath: path,
        hostKey: hostKey,
        prewarmIfMissed: true
      ) { [weak self] in
        Task { @MainActor [weak self] in
          self?.resizeMaskPrewarmEpoch &+= 1
        }
      }
    } else {
      cachedIcon = nil
    }
    return .resolve(appName: appName, icon: cachedIcon, customStatusText: statusOverride)
  }

  @ObservationIgnored
  public let telemetry = StreamTelemetry()

  @ObservationIgnored
  public let iconCache: LauncherIconCache

  @ObservationIgnored
  public var onVideoPacket: (@Sendable (VideoPacket, VideoCodec) -> Void)? {
    get { videoSinkBox.getSink() }
    set {
      let replayed = videoSinkBox.setSink(newValue)
      if newValue != nil {
        telemetry.markVideoSinkAttached()
        sessionLog.notice("Video sink attached (replayed \(replayed) buffered packet(s), stateStreaming=\(self.isActiveStreamingSession, privacy: .public))")
      }
      if newValue != nil, replayed == 0, isActiveStreamingSession {
        requestKeyframe()
      }
    }
  }

  @ObservationIgnored
  public var onStreamQualityChanged: (@MainActor (StreamQuality) -> Void)?

  /// Raw host audio packets (AAC-ELD). An empty payload is the host's "the Mac fell silent" marker.
  @ObservationIgnored
  public var onAudioPacket: (@Sendable (Data) -> Void)? {
    get { audioSinkBox.getSink() }
    set { audioSinkBox.setSink(newValue) }
  }

  /// Pulls a snapshot of real-time jitter buffer metrics from the active audio player for diagnostics UI.
  @ObservationIgnored
  public var audioJitterStatsProvider: (@Sendable () -> AudioJitterStats)?

  /// Fires on `@MainActor` when the host confirms concrete high-fidelity audio stream settings (`ControlResponse.audioConfigApplied`).
  @ObservationIgnored
  public var onAudioConfigApplied: (@MainActor (AudioStreamConfig) -> Void)?

  nonisolated func currentVideoClockReference() -> (sentAtUs: UInt64, arrivalLocalUs: UInt64, pipelineWaitUs: UInt64)? {
    videoClockBox.currentVideoReference()
  }

  nonisolated func currentAudioRttMs() -> Double {
    videoClockBox.currentRttMs()
  }

  /// Fired whenever `state` changes, off the receive loop, for the lifecycle coordinator.
  @ObservationIgnored
  public var onStateChanged: (@MainActor (State) -> Void)? {
    get { stateObservers.handler }
    set { stateObservers.handler = newValue }
  }

  /// Fired when the user turns Mac audio on or off.
  @ObservationIgnored
  public var onAudioMuteChanged: (@MainActor (Bool) -> Void)?

  @ObservationIgnored
  public var onPrepareWindowSwitch: (@MainActor () -> Void)?

  @ObservationIgnored
  public var onFlushForWindowSwitch: (@MainActor () -> UInt64)?

  #if DEBUG
  public func debugSimulateLaunchErrorForTesting(appName: String, message: String) {
    launchState = .failed(targetKey: "debug.test.app", displayName: appName, message: message)
  }
  #endif

  @ObservationIgnored
  public var onRecreateVideoSwapchain: (@MainActor (DisplaySize) -> Void)?

  @ObservationIgnored
  public var onDesktopModeDisplayChanged: (@MainActor (DesktopMode, DisplaySize) -> Void)?

  @ObservationIgnored
  public var onDisplayReconfigurationSkippedOrCancelled: (@MainActor () -> Void)?

  @ObservationIgnored
  public var onPrepareReconnect: (@MainActor () -> UInt64)?

  @ObservationIgnored
  public var onRecoverVideoPipeline: (@MainActor () -> Void)?

  public func setReconnectBridgeImageIfNeeded(_ image: UIImage?) {
    guard let image else { return }
    initialVideoFrameImage = image
  }

  @ObservationIgnored
  internal var onControlRequestSentForTesting: ((ControlRequest) -> Void)?

  @ObservationIgnored
  internal var onBottleFrameSentForTesting: ((String) -> Void)?

  @ObservationIgnored
  internal var onBlobSentForTesting: ((Blob) -> Void)?

  @ObservationIgnored
  internal var onInputEventSentForTesting: ((InputEvent) -> Void)?

  private enum InboundSessionEvent: Sendable {
    case control(ControlResponse)
    case bottle(String?)
    case clipboardImageBlob(id: String, data: Data)
    case fileChunkBlob(transferID: String, chunkIndex: UInt32, data: Data)
  }

  private let identity: TransportIdentity
  private let trustedStore: TrustedHostStore
  private let passwordStore: HostPasswordStore
  private let transport: any PinnaceTransportProtocol
  private let tailnetService: TailnetService?
  private let cloudflareService: CloudflareRemoteService?
  private let bonjourBrowser: BonjourHostBrowser?
  private let clientDeviceName: String
  private let clientDeviceKind: DeviceKind
  private let metrics = ReceiverMetrics()
  private let videoSinkBox = VideoSinkBox()
  private let audioSinkBox = AudioSinkBox()
  private let videoClockBox = VideoClockBox()
  private let stateObservers = StateObserverBox()
  private let sender = OrderedFrameSender()
  private let iconRelayBatcher = IconRelayBatcher()
  private let launchTimeout: Duration

  private var currentDialOrigin: ConnectionDialOrigin = .direct
  private var connection: (any PinnaceConnectionProtocol)?
  private var receiveTask: Task<Void, Never>?
  private var controlTask: Task<Void, Never>?
  private var inboundContinuation: AsyncStream<InboundSessionEvent>.Continuation?
  private var connectTask: Task<Void, Never>?
  private var reportTask: Task<Void, Never>?
  private var reconnectTask: Task<Void, Never>?
  private var deferredLauncherTask: Task<Void, Never>?
  private var initialKeyframeTask: Task<Void, Never>?
  private var launchTimeoutTask: Task<Void, Never>?
  private var unlockTimeoutTask: Task<Void, Never>?
  private var closeVerificationTasks: [UInt32: Task<Void, Never>] = [:]
  private var closeVerificationFetchIDs: Set<UInt32> = []
  private var delayedLaunchCompletionTask: Task<Void, Never>?
  private var reconfigureCoalesceTask: Task<Void, Never>?
  private var reconfigureGateTimeoutTask: Task<Void, Never>?
  private var pendingCoalescedDisplaySize: DisplaySize?
  private var pendingCoalescedReason: String = "layout"
  private var awaitingFirstFrameDisplaySize: DisplaySize?
  private var awaitingFirstFrameReason: String = "layout"
  private var recentReconfigCommitInstants: [ContinuousClock.Instant] = []
  private var pendingTouchBarActionInFlight = false
  private var menuBarWaiters: [UUID: CheckedContinuation<MenuBar?, Never>] = [:]
  private var menuItemWaiters: [Int: [UUID: CheckedContinuation<[MenuItem]?, Never>]] = [:]
  private var dockMenuWaiters: [UUID: (generation: UInt64, path: String, continuation: CheckedContinuation<[MenuItem]?, Never>)] = [:]
  private var clipboardFetchWaiters: [UUID: CheckedContinuation<ClipboardFetchResult, Never>] = [:]
  private var clipboardImageFetchWaiters: [UUID: CheckedContinuation<ClipboardImageFetchResult, Never>] = [:]
  private var pendingRemoteClipboardImageInfo: ClipboardImageInfo?
  private var lastSentClipboardImageSHA256: String?
  private var lastAppliedRemoteClipboardImageID: String?
  private var menuActionGeneration: UInt64 = 0
  private var menuActionStartedAt: ContinuousClock.Instant?
  private var menuActionSlowCaptionTask: Task<Void, Never>?
  private var menuActionTimeoutTask: Task<Void, Never>?
  private var menuActionMinDurationDismissTask: Task<Void, Never>?
  private var menuActionPollTask: Task<Void, Never>?
  private var menuActionBaselineWindowSignature: [String] = []
  private var menuActionBaselineDisplay: DisplaySize?
  private var menuActionBaselineShowsWindow: Bool = false
  #if DEBUG
  internal var debugLaunchDelayMs: Int = 0
  public var debugMenuFetchDelayMs: Int = 0
  #endif

  private var passkeyExchange: PasskeyExchange?
  private var pendingEndpoints: [HostEndpoint] = []
  private var pendingCustomName: String?
  private var pendingViewportSize = DisplaySize(width: 393, height: 852)
  private var pendingPasswordUser: MacUser?
  private var pendingAuthPassword: String?
  private var pendingSaveAuthPassword: Bool = false
  private var unlockRequestGeneration: UInt64 = 0
  private var pendingUnlockPassword: String?
  private var pendingUnlockSource: UnlockCredentialSource?
  private struct PendingAppSwitchFence: Equatable, Sendable {
    let generation: UInt64
    let targetAppPath: String?
    let targetAppName: String
    var targetPID: Int32?
    var targetWindowID: UInt32?
    var hostLaunchConfirmed: Bool
    var expiresAt: ContinuousClock.Instant
  }

  private var pendingLaunchAppPath: String?
  private var pendingLaunchWasOpenApp = false
  private var launchPreviousActiveWindowID: UInt32?
  private var minimumQualifyingVideoEpoch: UInt64 = 0
  private var windowBeforePendingLaunch: (id: UInt32, pid: Int32)?
  private var windowIDsBeforeLaunch: Set<UInt32> = []
  private var appSwitchGeneration: UInt64 = 0
  private var pendingAppSwitchFence: PendingAppSwitchFence?
  private var appSwitchFenceTimeoutTask: Task<Void, Never>?
  private var autoReconnect = false
  private var reconnectAttempt = 0
  private var wasAdmitted = false
  private var sessionEpoch: UInt64 = 0
  private var transportEpoch: UInt64 = 0
  private var dialGeneration: UInt64 = 0
  private var cachedIconsHostKey: String?
  private var thumbnailRevisionCoalesceTask: Task<Void, Never>?
  private var loggedFirstSampleMilestones = false
  private var pendingAuthPromptAction: (id: String, approved: Bool)? = nil
  private var authPromptRespondTimeoutTask: Task<Void, Never>? = nil
  private var managedServiceRestartTimeoutTask: Task<Void, Never>? = nil
  private var awaitingHostSelfRestartReconnect: Bool = false
  private var hostSelfRestartFallbackTask: Task<Void, Never>? = nil
  private var lastRequestedDesktopMode: DesktopMode? = nil
  private var lastRequestedDesktopModeDisplay: DisplaySize? = nil
  private var hasNegotiatedHighFidelityAudio: Bool = false
  @ObservationIgnored nonisolated(unsafe) private var networkPathMonitor: NWPathMonitor?
  @ObservationIgnored private let networkPathQueue = DispatchQueue(label: "com.veil.client.netpath", qos: .utility)
  @ObservationIgnored private var networkPathDebounceTask: Task<Void, Never>?
  @ObservationIgnored private var boundNetworkPathSignature: NetworkPathSignature?
  @ObservationIgnored private var lastObservedNetworkPathSignature: NetworkPathSignature?

  public init(
    identity: TransportIdentity,
    trustedStore: TrustedHostStore,
    passwordStore: HostPasswordStore = .shared,
    transport: any PinnaceTransportProtocol = CoreTransport(),
    tailnetService: TailnetService? = nil,
    cloudflareService: CloudflareRemoteService? = nil,
    bonjourBrowser: BonjourHostBrowser? = nil,
    clientDeviceName: String = UIDevice.current.name,
    clientDeviceKind: DeviceKind = UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone,
    iconCache: LauncherIconCache = LauncherIconCache(),
    launchTimeout: Duration = .seconds(15),
    pasteboard: any PasteboardAccessing = SystemPasteboardAccessor.shared,
    isAppActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
    clipboardPollIntervalSeconds: TimeInterval = ClipboardSyncMonitor.defaultPollIntervalSeconds,
    clipboardSyncEnabled: Bool? = nil,
    clipboardImageAutoSyncEnabled: Bool? = nil,
    observeClipboardLifecycleNotifications: Bool = true,
    fileTransferService: FileTransferService = FileTransferService()
  ) {
    self.identity = identity
    self.trustedStore = trustedStore
    self.passwordStore = passwordStore
    self.transport = transport
    if transport is CoreTransport {
      self.tailnetService = tailnetService ?? .shared
      self.cloudflareService = cloudflareService ?? .shared
    } else {
      self.tailnetService = tailnetService
      self.cloudflareService = cloudflareService
    }
    self.bonjourBrowser = bonjourBrowser
    let sanitized = Pairing.deviceName(clientDeviceName)
    self.clientDeviceName = sanitized.isEmpty ? "iPhone" : sanitized
    self.clientDeviceKind = clientDeviceKind
    self.iconCache = iconCache
    self.launchTimeout = launchTimeout
    self.fileTransferService = fileTransferService
    let resolvedSyncEnabled = clipboardSyncEnabled
      ?? (UserDefaults.standard.object(forKey: Self.clipboardSyncEnabledDefaultsKey) as? Bool ?? true)
    self.isClipboardSyncEnabled = resolvedSyncEnabled
    self.isClipboardImageAutoSyncEnabled = clipboardImageAutoSyncEnabled
      ?? UserDefaults.standard.bool(forKey: Self.clipboardImageAutoSyncEnabledDefaultsKey)
    self.clipboardMonitor = ClipboardSyncMonitor(
      pasteboard: pasteboard,
      isAppActive: isAppActive,
      pollIntervalSeconds: clipboardPollIntervalSeconds,
      isEnabled: resolvedSyncEnabled,
      observeLifecycleNotifications: observeClipboardLifecycleNotifications
    )
    self.clipboardMonitor.onSendLocalClipboard = { [weak self] text in
      self?.sendLocalClipboardFromMonitor(text)
    }
    self.remoteCameraService.onEncodedVideoPacket = { [weak self] packet in
      self?.enqueueCameraVideoPacket(packet)
    }
    self.remoteCameraService.onCaptureFailed = { [weak self] reason in
      guard let self, self.isActiveStreamingSession else { return }
      self.sendControl(.captureFailed(reason: reason))
    }
  }

  deinit {
    networkPathMonitor?.cancel()
    networkPathMonitor = nil
  }

  public var isSessionPresented: Bool {
    switch state {
    case .idle: false
    default: true
    }
  }

  private func canRemoteDial(expectedHostKey: String?) -> Bool {
    if tailnetService?.isEmbeddedRunning == true {
      return true
    }
    if cloudflareService?.isSignedIn == true,
       let expectedHostKey,
       !expectedHostKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return true
    }
    return false
  }

  public func connect(
    to endpoints: [HostEndpoint],
    customName: String? = nil,
    expectedHostKey: String? = nil,
    viewportSize: DisplaySize,
    adaptiveDataSaver: Bool = false,
    qualitySettings: HostQualitySettings = .default
  ) {
    let cleaned = endpoints.filter { !$0.host.isEmpty }
    let trimmedExpected = expectedHostKey?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedExpectedKey = (trimmedExpected?.isEmpty == false) ? trimmedExpected : nil
    let preCollected = collectDirectCandidates(passed: cleaned, expectedHostKey: resolvedExpectedKey)
    let hasRemoteFallback = canRemoteDial(expectedHostKey: resolvedExpectedKey)
    guard !preCollected.isEmpty || hasRemoteFallback else {
      state = .failed(message: "请输入有效的 Mac 地址。")
      return
    }

    tearDownConnectionOnly(preservingReconnectBridge: false)
    reconnectTask?.cancel()
    reconnectTask = nil
    connectTask?.cancel()

    sessionEpoch &+= 1
    dialGeneration &+= 1
    let epoch = sessionEpoch
    let dialGen = dialGeneration
    currentUserConnectionEpoch = epoch
    hasRenderedFirstSampleInCurrentConnection = false
    pendingEndpoints = cleaned
    pendingCustomName = customName
    pendingViewportSize = viewportSize
    adaptiveDataSaverEnabled = adaptiveDataSaver
    hostQualitySettings = qualitySettings
    activeHostKey = resolvedExpectedKey
    autoReconnect = true
    reconnectAttempt = 0
    isAutoReconnecting = false
    reconnectDialTarget = nil
    recoveryState.finish()
    wasAdmitted = false
    telemetry.resetAndMarkConnectStart()
    resetSessionRuntimeState()
    startNetworkPathMonitor(epoch: epoch)
    adaptiveQualityController.isEnabled = qualitySettings.resolved(adaptiveDataSaverEnabled: adaptiveDataSaver).usesAdaptiveQuality
    hydrateCachedLauncherIfAvailable(for: resolvedExpectedKey)
    let initialEndpoints = preCollected.isEmpty ? cleaned : preCollected
    currentDialingEndpoint = initialEndpoints.first
    activePeerIP = nil
    state = .connecting(target: initialEndpoints.first?.displayString ?? "远程连接")

    connectTask = Task { [weak self] in
      await self?.dialEndpoints(
        cleaned,
        expectedHostKey: resolvedExpectedKey,
        epoch: epoch,
        dialGeneration: dialGen
      )
    }
  }

  public func retryNow() {
    let hasCandidates = !collectDirectCandidates(passed: pendingEndpoints, expectedHostKey: activeHostKey).isEmpty
    guard hasCandidates || canRemoteDial(expectedHostKey: activeHostKey) else { return }
    connect(
      to: pendingEndpoints,
      customName: pendingCustomName,
      expectedHostKey: activeHostKey,
      viewportSize: pendingViewportSize,
      adaptiveDataSaver: adaptiveDataSaverEnabled,
      qualitySettings: hostQualitySettings
    )
  }

  /// Retries from a mid-session `.failed` state (e.g. after reconnect timeout) without dismissing `SessionContainerView`.
  public func retryFromMidSessionFailure() {
    let hasCandidates = !collectDirectCandidates(passed: pendingEndpoints, expectedHostKey: activeHostKey).isEmpty
    guard hasCandidates || canRemoteDial(expectedHostKey: activeHostKey) else { return }

    tearDownConnectionOnly(preservingReconnectBridge: true)
    reconnectTask?.cancel()
    reconnectTask = nil
    connectTask?.cancel()
    connectTask = nil

    if sessionEpoch == 0 {
      sessionEpoch = 1
    }
    let epoch = sessionEpoch
    autoReconnect = true
    reconnectAttempt = 0
    awaitingHostSelfRestartReconnect = false
    recoveryState.finish()
    startNetworkPathMonitor(epoch: epoch)
    scheduleReconnect(reason: "正在重新连接…", epoch: epoch, immediate: true)
  }

  public func submitPairingCode(_ rawCode: String) {
    guard case .awaitingCodeEntry(let hostKey, let hostName, _) = state else { return }
    let digits = rawCode.filter(\.isNumber)
    do {
      let exchange = try PasskeyExchange(code: digits, ownKey: identity.key, peerKey: hostKey)
      let firstRequest = try exchange.startRequest()
      passkeyExchange = exchange
      state = .verifyingCode(hostKey: hostKey, hostName: hostName)
      sendControl(firstRequest)
    } catch {
      state = .awaitingCodeEntry(hostKey: hostKey, hostName: hostName, error: error.localizedDescription)
    }
  }

  public func submitPassword(_ password: String, saveForBiometricUnlock: Bool = true) {
    guard case .awaitingPassword(let user, let hostKey, let hostName, _) = state else { return }
    guard !password.isEmpty else {
      state = .awaitingPassword(user: user, hostKey: hostKey, hostName: hostName, error: "请输入 Mac 登录密码。")
      return
    }
    pendingAuthPassword = password
    pendingSaveAuthPassword = saveForBiometricUnlock
    state = .verifyingPassword(user: user, hostKey: hostKey, hostName: hostName)
    let client = ClientInfo(name: clientDeviceName, kind: clientDeviceKind)
    sendControl(.authenticate(password: password, client: client))
  }

  public func unlockScreen(password: String, source: UnlockCredentialSource = .manual) {
    guard !isUnlocking else { return }
    guard !password.isEmpty else {
      unlockError = "请输入登录密码。"
      return
    }
    guard isActiveStreamingSession else {
      unlockError = "当前未连接到 Mac，无法解锁。"
      return
    }
    if let info = hostInfo, !info.features.contains(.unlock) {
      unlockError = "当前 Mac 主机不支持远程解锁。"
      return
    }
    guard controller == .you else {
      takeControl()
      unlockError = "当前会话暂无控制权，正在接管控制权，请稍后重试。"
      return
    }

    unlockError = nil
    isUnlocking = true
    pendingUnlockPassword = password
    pendingUnlockSource = source
    unlockRequestGeneration &+= 1
    let gen = unlockRequestGeneration
    let epoch = sessionEpoch
    unlockTimeoutTask?.cancel()
    unlockTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(10))
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.unlockRequestGeneration == gen,
            self.isUnlocking
      else { return }
      self.unlockTimeoutTask = nil
      self.isUnlocking = false
      self.pendingUnlockPassword = nil
      self.pendingUnlockSource = nil
      self.unlockError = "解锁响应超时，请确认 Mac 状态后重试。"
    }
    sessionLog.notice("[Timing] T3 unlock sent source=\(source == .savedBiometric ? "biometric" : "manual", privacy: .public)")
    sendControl(.unlock(password: password))
  }

  /// Types an authenticated password (retrieved after Face ID / Touch ID verification) into the currently focused Mac input field.
  /// Never logs or persists the plaintext password.
  @discardableResult
  public func autofillAuthenticatedPassword(_ password: String, pressReturn: Bool = true) -> Bool {
    guard !password.isEmpty, isActiveStreamingSession else { return false }
    if controller != .you {
      takeControl()
    }
    let epoch = sessionEpoch
    sendControl(.text(password))
    if pressReturn {
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(80))
        guard let self,
              !Task.isCancelled,
              self.sessionEpoch == epoch,
              self.isActiveStreamingSession
        else { return }
        self.sendKeyTap(keysym: Keysym.returnKey)
      }
    }
    return true
  }

  public func sendPointer(x: Double, y: Double, buttons: PointerButtons) {
    let clampedX = min(max(x, 0), 1)
    let clampedY = min(max(y, 0), 1)
    if buttons.contains(.left) {
      telemetry.recordClick(
        kind: "pointerClick",
        label: String(format: "(%.3f,%.3f)", clampedX, clampedY)
      )
    }
    sendInput(.pointer(x: clampedX, y: clampedY, buttons: buttons.rawValue))
  }

  /// Sends Apple Pencil pressure & tilt over Batch B `.stylus` when supported, or smoothly degrades to `.pointer`
  /// on legacy v0.1.4 hosts without ever emitting unsupported frames.
  public func sendStylus(
    x: Double,
    y: Double,
    pressure: Float,
    tiltX: Float,
    tiltY: Float,
    buttons: PointerButtons,
    phase: StylusPhase
  ) {
    let clampedX = min(max(x, 0), 1)
    let clampedY = min(max(y, 0), 1)

    guard supportsStylusPressure else {
      switch phase {
      case .hover:
        sendPointer(x: clampedX, y: clampedY, buttons: [])
      case .down, .move:
        sendPointer(x: clampedX, y: clampedY, buttons: buttons)
      case .up, .cancelled:
        sendPointer(x: clampedX, y: clampedY, buttons: [])
      case .exit:
        break
      }
      return
    }

    let safePressure: Float = pressure.isFinite ? min(max(pressure, 0), 1) : 0
    let safeTiltX: Float = tiltX.isFinite ? min(max(tiltX, -1), 1) : 0
    let safeTiltY: Float = tiltY.isFinite ? min(max(tiltY, -1), 1) : 0

    if phase == .down {
      telemetry.recordClick(
        kind: "stylusDown",
        label: String(format: "(%.3f,%.3f) p=%.2f", clampedX, clampedY, safePressure)
      )
    }
    sendInput(.stylus(
      x: clampedX,
      y: clampedY,
      pressure: safePressure,
      tiltX: safeTiltX,
      tiltY: safeTiltY,
      buttons: buttons.rawValue,
      phase: phase
    ))
  }

  public func sendScroll(x: Double, y: Double, dx: Double, dy: Double, phase: ScrollGesturePhase) {
    let clampedX = min(max(x, 0), 1)
    let clampedY = min(max(y, 0), 1)
    sendInput(.scroll(x: clampedX, y: clampedY, dx: dx, dy: dy, phase: phase))
  }

  public func sendMagnify(x: Double, y: Double, amount: Double, phase: MagnifyPhase) {
    let clampedX = min(max(x, 0), 1)
    let clampedY = min(max(y, 0), 1)
    let phaseName: String = switch phase {
    case .began: "began"
    case .changed: "changed"
    case .ended: "ended"
    }
    sessionLog.notice(
      "[input] magnify x=\(String(format: "%.3f", clampedX), privacy: .public) y=\(String(format: "%.3f", clampedY), privacy: .public) amount=\(String(format: "%.4f", amount), privacy: .public) phase=\(phaseName, privacy: .public)"
    )
    telemetry.recordClick(
      kind: "magnify",
      label: String(format: "%@ (%.3f,%.3f) d=%.4f", phaseName, clampedX, clampedY, amount)
    )
    sendInput(.magnify(x: clampedX, y: clampedY, amount: amount, phase: phase))
  }

  public func sendKey(keysym: UInt32, down: Bool) {
    sendInput(.key(keysym: keysym, down: down))
  }

  public func sendKeyTap(keysym: UInt32) {
    sendInput(.key(keysym: keysym, down: true))
    sendInput(.key(keysym: keysym, down: false))
  }

  public func sendKeyCombo(modifiers: [UInt32], keysym: UInt32) {
    for mod in modifiers { sendInput(.key(keysym: mod, down: true)) }
    sendInput(.key(keysym: keysym, down: true))
    sendInput(.key(keysym: keysym, down: false))
    for mod in modifiers.reversed() { sendInput(.key(keysym: mod, down: false)) }
  }

  public func sendCustomShortcut(_ shortcut: CustomMacShortcut) {
    let combo = shortcut.protocolKeyCombo
    if combo.modifiers.isEmpty {
      sendKeyTap(keysym: combo.keysym)
    } else {
      sendKeyCombo(modifiers: combo.modifiers, keysym: combo.keysym)
    }
  }

  public func sendText(_ text: String) {
    guard !text.isEmpty else { return }
    sendControl(.text(text))
  }

  public func requestKeyframe() {
    sendControl(.requestKeyframe)
  }

  /// Turns Mac audio on or off mid-session. The lifecycle coordinator calls this from the settings toggle; the host
  /// honours `setAudio(on:)` by starting or stopping the audio stream entirely.
  public func setAudioMuted(_ muted: Bool) {
    guard muted != audioMuted else { return }
    audioMuted = muted
    UserDefaults.standard.set(muted, forKey: Self.audioMutedDefaultsKey)
    if isActiveStreamingSession {
      sendControl(.setAudio(on: !muted))
      if !muted, supportsHighFidelityAudio, activeAudioConfig == nil, !hasNegotiatedHighFidelityAudio {
        hasNegotiatedHighFidelityAudio = true
        sendControl(.setAudioConfig(
          profile: preferredAudioProfile,
          bitrate: nil,
          deliveryMode: preferredAudioDeliveryMode,
          muteHostAudio: preferredMuteHostAudio
        ))
      }
    }
    if let handler = onAudioMuteChanged {
      Task { @MainActor in handler(muted) }
    }
  }

  /// Foreground recovery hook, called by `SessionLifecycleCoordinator` when the app becomes active again.
  ///
  /// Three distinct states need three different answers: a live stream only needs a keyframe (the decoder was frozen
  /// while suspended), a reconnect already in flight must fire immediately instead of after its backoff sleep, and a
  /// transport that actually died while we were suspended has to be re-dialed or the user stares at a black screen.
  public func resumeAfterBackground(forceReconnect: Bool = false) {
    switch state {
    case .streaming, .reconfiguring:
      if receivedVideoFrames > 0 {
        requestKeyframe()
      }
    case .reconnecting:
      reconnectTask?.cancel()
      reconnectTask = nil
      dialGeneration &+= 1
      let endpoints = pendingEndpoints
      let pinnedKey = activeHostKey
      let epoch = sessionEpoch
      let dialGen = dialGeneration
      sessionLog.notice("Resuming reconnect immediately after foreground")
      reconnectTask = Task { [weak self] in
        guard let self,
              !Task.isCancelled,
              self.sessionEpoch == epoch,
              self.dialGeneration == dialGen,
              self.autoReconnect
        else { return }
        await self.dialEndpoints(
          endpoints,
          expectedHostKey: pinnedKey,
          epoch: epoch,
          dialGeneration: dialGen
        )
      }
    case .failed(let message):
      guard forceReconnect,
            autoReconnect,
            wasAdmitted,
            (!pendingEndpoints.isEmpty || canRemoteDial(expectedHostKey: activeHostKey))
      else { return }
      reconnectAttempt = 0
      sessionLog.notice("Re-dialing after background failure: \(message, privacy: .public)")
      scheduleReconnect(reason: "foreground-resume", epoch: sessionEpoch)
    case .idle, .connecting, .awaitingCodeEntry, .verifyingCode, .awaitingPassword, .verifyingPassword, .startingSession:
      break
    }
  }

  /// Takes keyboard focus out of the Mac text input, as our own keyboard goes away: the round trip that
  /// `textInputFocus` starts.
  ///
  /// The host reports where focus went with `textInputFocus`, so the field is unfocused on the Mac and its next tap
  /// counts as a fresh focus, which raises our keyboard again.  Without it the Mac keeps keyboard focus in the field,
  /// and because the host only reports Accessibility *changes* of focus, tapping the same field emits nothing at all
  /// and the keyboard can never come back.
  public func leaveTextInput() {
    guard textInputState != nil else { return }
    sendControl(.leaveTextInput)
  }

  public func resizeDisplay(to size: DisplaySize) {
    let evenSize = ViewportInputCoordinateMapper.evenPixelSize(size)
    pendingViewportSize = evenSize
    committedDisplaySize = evenSize
    sendControl(.resizeDisplay(evenSize))
  }

  /// Display-mode change state machine (`streaming -> reconfiguring(display:) -> streaming`):
  /// 1. Even-rounds `pixelSize` first and ignores `< 1.5%` or `< 8px` jitter via hysteresis.
  /// 2. Requires `coalesceWindow` (`250ms`) of continuous stability before committing `.reconfiguring(display:)`.
  /// 3. Circuit-breaks repetitive `viewDidLayoutSubviews` loops (`> 3` commits within `5s`) while allowing `viewWillTransition` / `sceneDidActivate` to recover immediately.
  /// 4. Recreates the `AVSampleBufferDisplayLayer` swapchain only when even dimensions changed, sends `resizeDisplay` + `requestKeyframe`, and exits on first matching frame or `600ms` timeout.
  public func requestDisplayModeReconfiguration(
    to pixelSize: DisplaySize,
    reason: String = "layout",
    coalesceWindow: Duration = .milliseconds(250),
    firstFrameTimeout: Duration = .milliseconds(600),
    circuitBreakerWindow: Duration = .seconds(5),
    maxCommitsInWindow: Int = 3
  ) {
    guard pixelSize.width > 0, pixelSize.height > 0 else { return }
    let target = ViewportInputCoordinateMapper.evenPixelSize(pixelSize)
    guard isActiveStreamingSession else {
      pendingViewportSize = target
      return
    }

    let currentApplied = (committedDisplaySize ?? displaySize).map(ViewportInputCoordinateMapper.evenPixelSize)

    // Hysteresis filter: ignore sub-threshold jitter (< 1.5% or < 8px) relative to the current applied display size.
    if let currentApplied,
       !ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: currentApplied, to: target)
    {
      // If an unstable transient size was pending and the viewport bounced back to the applied size within 250ms, cancel it.
      if pendingCoalescedDisplaySize != nil {
        reconfigureCoalesceTask?.cancel()
        reconfigureCoalesceTask = nil
        pendingCoalescedDisplaySize = nil
      }
      onDisplayReconfigurationSkippedOrCancelled?()
      return
    }

    // Swallow duplicate requests while already awaiting the first frame for this exact committed size.
    if pendingCoalescedDisplaySize == nil, awaitingFirstFrameDisplaySize == target {
      return
    }

    // If the candidate is already stabilizing at this exact even pixel size, keep the running 250ms stability timer
    // (only upgrading the reason if an authoritative rotation/scene transition arrived).
    if pendingCoalescedDisplaySize == target {
      if ViewportInputCoordinateMapper.isAuthoritativeTransitionReason(reason) {
        pendingCoalescedReason = reason
      }
      return
    }

    pendingCoalescedDisplaySize = target
    if ViewportInputCoordinateMapper.isAuthoritativeTransitionReason(reason) || reconfigureCoalesceTask == nil {
      pendingCoalescedReason = reason
    }

    let epoch = sessionEpoch
    reconfigureCoalesceTask?.cancel()
    reconfigureCoalesceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: coalesceWindow)
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            let settledTarget = self.pendingCoalescedDisplaySize
      else { return }

      let settledReason = self.pendingCoalescedReason
      self.pendingCoalescedDisplaySize = nil
      self.commitDisplayModeReconfiguration(
        target: settledTarget,
        reason: settledReason,
        firstFrameTimeout: firstFrameTimeout,
        circuitBreakerWindow: circuitBreakerWindow,
        maxCommitsInWindow: maxCommitsInWindow,
        epoch: epoch
      )
    }
  }

  private func commitDisplayModeReconfiguration(
    target: DisplaySize,
    reason: String,
    firstFrameTimeout: Duration,
    circuitBreakerWindow: Duration,
    maxCommitsInWindow: Int,
    epoch: UInt64
  ) {
    guard isActiveStreamingSession else { return }

    let currentApplied = (committedDisplaySize ?? displaySize).map(ViewportInputCoordinateMapper.evenPixelSize)
    if let currentApplied,
       !ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: currentApplied, to: target)
    {
      return
    }

    let now = ContinuousClock.now
    recentReconfigCommitInstants.removeAll { now - $0 >= circuitBreakerWindow }
    let appliedDesc = currentApplied.map { "\($0.width)x\($0.height)" } ?? "none"

    if ViewportInputCoordinateMapper.isAuthoritativeTransitionReason(reason) {
      // Authoritative rotation / scene resize recovers immediately and resets any prior layout-loop history.
      recentReconfigCommitInstants.removeAll()
    } else if recentReconfigCommitInstants.count >= maxCommitsInWindow {
      reconfigurationSuppressedCount += 1
      sessionLog.warning(
        "[viewport] viewport loop suppressed (reason=\(reason, privacy: .public), requested=\(target.width)x\(target.height), applied=\(appliedDesc, privacy: .public))"
      )
      return
    }

    recentReconfigCommitInstants.append(now)
    reconfigureGateTimeoutTask?.cancel()
    reconfigureGateTimeoutTask = nil
    dockMenuTimeoutTask?.cancel()
    dockMenuTimeoutTask = nil

    state = .reconfiguring(display: target)
    pendingViewportSize = target
    committedDisplaySize = target
    awaitingFirstFrameDisplaySize = target
    awaitingFirstFrameReason = reason
    reconfigurationCommitCount += 1

    let targetWindowID = activeWindow?.id ?? launcher?.windows.first?.id
    pendingSettleWindowID = targetWindowID
    isWindowTransitionCurtainVisible = false
    isTransitionMaskVisible = true
    maskEvidenceMachine.beginReconfiguration(target: target, settleWindowID: targetWindowID, now: now)
    scheduleMaskEvidenceEvaluation()

    sessionLog.notice(
      "[viewport] state=reconfiguring requested=\(target.width)x\(target.height) applied=\(appliedDesc, privacy: .public) reason=\(reason, privacy: .public)"
    )
    onRecreateVideoSwapchain?(target)
    sendControl(.resizeDisplay(target))
    sendControl(.requestKeyframe)

    reconfigureGateTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: firstFrameTimeout)
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.awaitingFirstFrameDisplaySize == target
      else { return }

      let triggerReason = self.awaitingFirstFrameReason
      self.awaitingFirstFrameDisplaySize = nil
      self.reconfigurationTimeoutCount += 1
      if case .reconfiguring = self.state {
        self.state = .streaming
      }
      sessionLog.warning(
        "[viewport] state=streaming requested=\(target.width)x\(target.height) applied=\(target.width)x\(target.height) reason=timeout600ms(\(triggerReason, privacy: .public))"
      )
    }
  }

  /// Feeds decoded sample dimensions into both the protocol `reconfiguring` first-frame gate and the M5-13
  /// multi-frame + stability-window visual mask evidence machine.
  public func notifyDecodedVideoFrameDimensions(
    _ dimensions: CGSize,
    isKeyframe: Bool = false,
    videoEpoch: UInt64 = 0
  ) {
    _ = isKeyframe
    let w = Int(dimensions.width.rounded())
    let h = Int(dimensions.height.rounded())
    guard w > 0, h > 0 else { return }
    if minimumQualifyingVideoEpoch > 0 && videoEpoch < minimumQualifyingVideoEpoch {
      return
    }
    latestDecodedFrameSize = DisplaySize(width: w, height: h)
    if !hasRenderedFirstSampleInCurrentConnection {
      hasRenderedFirstSampleInCurrentConnection = true
    }

    if maskEvidenceMachine.isActive {
      maskEvidenceMachine.noteDecodedFrame(width: w, height: h, now: .now)
      evaluateAndScheduleMaskEvidence()
    }

    guard case .reconfiguring = state,
          pendingCoalescedDisplaySize == nil,
          let target = awaitingFirstFrameDisplaySize
    else { return }

    let targetIsLandscape = target.width > target.height
    let frameIsLandscape = w > h
    let exactMatch = (w == target.width && h == target.height)
    guard exactMatch || (frameIsLandscape == targetIsLandscape) else { return }

    let triggerReason = awaitingFirstFrameReason
    reconfigureGateTimeoutTask?.cancel()
    reconfigureGateTimeoutTask = nil
    dockMenuTimeoutTask?.cancel()
    dockMenuTimeoutTask = nil
    awaitingFirstFrameDisplaySize = nil
    state = .streaming
    sessionLog.notice(
      "[viewport] state=streaming requested=\(target.width)x\(target.height) applied=\(w)x\(h) reason=firstFrameGate(\(triggerReason, privacy: .public))"
    )
  }

  /// Processes host `windowSettled(id:width:height:)` notification (or test injection):
  /// if `id == pendingSettleWindowID` and dimensions match current decoded size within `±2` physical pixels,
  /// prioritizes mask dismissal (still honoring the `300ms` minimum display duration); ignores mismatched IDs.
  public func onWindowSettled(id: UInt32, width: UInt32, height: UInt32) {
    let transitionDecodedSize = maskEvidenceMachine.lastObservedDecodedSize
    let fallbackDecodedSize = latestDecodedFrameSize
    let decodedDesc = (transitionDecodedSize ?? fallbackDecodedSize).map { "\($0.width)x\($0.height)" } ?? "none"
    let expectedID = pendingSettleWindowID
    let expectedDesc = expectedID.map(String.init) ?? "none"
    let matched = maskEvidenceMachine.noteHostWindowSettled(
      id: id,
      width: width,
      height: height,
      currentDecodedSize: transitionDecodedSize,
      now: .now
    )
    if matched, transitionDecodedSize == nil, isActiveStreamingSession {
      requestKeyframe()
    }
    receivedWindowSettledEvents.append(
      ReceivedWindowSettledEvent(
        id: id,
        width: width,
        height: height,
        expectedWindowID: expectedID,
        decodedWidth: (transitionDecodedSize ?? fallbackDecodedSize)?.width,
        decodedHeight: (transitionDecodedSize ?? fallbackDecodedSize)?.height,
        matched: matched
      )
    )
    sessionLog.notice(
      "[settle] recv windowSettled id=\(id) size=\(width)x\(height) expectedID=\(expectedDesc, privacy: .public) decoded=\(decodedDesc, privacy: .public) matched=\(matched)"
    )
    if matched {
      evaluateAndScheduleMaskEvidence()
    }
  }

  private func evaluateAndScheduleMaskEvidence() {
    let outcome = maskEvidenceMachine.pollDueActions(now: .now)
    if outcome.requestKeyframe, isActiveStreamingSession {
      sessionLog.notice("[mask] launch wait 0 frames -> active requestKeyframe retry #\(self.maskEvidenceMachine.keyframeRetriesSent)")
      requestKeyframe()
    }
    if let record = outcome.dismissRecord {
      applyMaskDismissEvidenceRecord(record)
    }
    scheduleMaskEvidenceEvaluation()
  }

  private func scheduleMaskEvidenceEvaluation() {
    maskEvidenceDriverTask?.cancel()
    maskEvidenceDriverTask = nil
    guard maskEvidenceMachine.isActive, let wakeAt = maskEvidenceMachine.nextWakeInstant else { return }
    let now = ContinuousClock.now
    let delay = wakeAt > now ? (wakeAt - now) : .milliseconds(1)
    let epoch = sessionEpoch
    maskEvidenceDriverTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard let self, !Task.isCancelled, self.sessionEpoch == epoch else { return }
      self.evaluateAndScheduleMaskEvidence()
    }
  }

  private func applyMaskDismissEvidenceRecord(_ record: MaskHideEvidenceRecord) {
    maskEvidenceDriverTask?.cancel()
    maskEvidenceDriverTask = nil
    isTransitionMaskVisible = false
    isWindowTransitionCurtainVisible = false
    pendingSettleWindowID = nil
    launchPreviousActiveWindowID = nil
    minimumQualifyingVideoEpoch = 0
    lastMaskHideRecord = record
    maskHideHistory.append(record)
    sessionLog.notice("\(record.maskLogLine, privacy: .public)")
    sessionLog.notice("\(record.settleLogLine, privacy: .public)")

    isMaskDebugBadgeVisible = true
    maskDebugBadgeAutoHideTask?.cancel()
    #if DEBUG
    let pinned = debugPinMaskBadge
    #else
    let pinned = false
    #endif
    if !pinned {
      maskDebugBadgeAutoHideTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(5))
        guard let self, !Task.isCancelled else { return }
        self.isMaskDebugBadgeVisible = false
      }
    }
  }

  private func cancelTransitionMaskImmediately() {
    maskEvidenceDriverTask?.cancel()
    maskEvidenceDriverTask = nil
    maskEvidenceMachine.reset()
    pendingSettleWindowID = nil
    launchPreviousActiveWindowID = nil
    minimumQualifyingVideoEpoch = 0
    isTransitionMaskVisible = false
    isWindowTransitionCurtainVisible = false
  }

  public func fetchLauncher() {
    guard isActiveStreamingSession else { return }
    isFetchingLauncher = true
    lastLauncherFetchSentInstant = ContinuousClock.now
    telemetry.markLauncherRequested()
    let hostKey = activeHostKey ?? ""
    let diskCached = iconCache.cachedPaths(for: hostKey)
    let mergedCached = Array(Set(appIcons.keys).union(diskCached))
    sessionLog.notice("Sending fetchLauncher cachedIcons=\(mergedCached.count) (mem=\(self.appIcons.count), disk=\(diskCached.count))")
    sendControl(.fetchLauncher(cachedIcons: mergedCached))
  }

  public func refreshLauncherIfNeeded(maxAge: TimeInterval = 1.5) {
    guard isActiveStreamingSession, lockedUser == nil else { return }
    if isFetchingLauncher {
      let inFlightTimedOut = lastLauncherFetchSentInstant.map {
        ContinuousClock.now - $0 >= Self.launcherFetchInFlightTimeout
      } ?? false
      guard inFlightTimedOut else { return }
    }
    if launcher == nil || launcherUpdatedAt == nil || Date().timeIntervalSince(launcherUpdatedAt!) >= maxAge {
      fetchLauncher()
    }
  }

  /// Controls the lightweight calibration loop while the App Library drawer is visible.
  public func setAppLibraryVisible(_ visible: Bool) {
    guard isAppLibraryVisible != visible else { return }
    isAppLibraryVisible = visible
    reconcileAppLibraryCalibrationLoop()
  }

  /// Suspends or resumes the App Library calibration loop as app foreground state changes.
  public func setAppForegroundActive(_ active: Bool) {
    guard isAppForegroundActive != active else { return }
    isAppForegroundActive = active
    reconcileAppLibraryCalibrationLoop()
  }

  private var shouldRunAppLibraryCalibration: Bool {
    isAppLibraryVisible && isAppForegroundActive && isActiveStreamingSession && lockedUser == nil
  }

  private func stopAppLibraryCalibrationLoop() {
    appLibraryCalibrationGeneration &+= 1
    appLibraryCalibrationTask?.cancel()
    appLibraryCalibrationTask = nil
  }

  private func reconcileAppLibraryCalibrationLoop() {
    guard shouldRunAppLibraryCalibration else {
      stopAppLibraryCalibrationLoop()
      return
    }
    guard appLibraryCalibrationTask == nil else { return }
    appLibraryCalibrationGeneration &+= 1
    let gen = appLibraryCalibrationGeneration
    let epoch = sessionEpoch
    let startedAt = ContinuousClock.now
    let interval = appLibraryCalibrationInterval
    appLibraryCalibrationTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self,
              self.sessionEpoch == epoch,
              self.appLibraryCalibrationGeneration == gen,
              self.shouldRunAppLibraryCalibration
        else { break }
        let lastActivity = [startedAt, self.lastLauncherReceivedInstant, self.lastLauncherFetchSentInstant]
          .compactMap { $0 }
          .max() ?? startedAt
        let elapsed = ContinuousClock.now - lastActivity
        if elapsed < interval {
          try? await Task.sleep(for: interval - elapsed)
          continue
        }
        guard !Task.isCancelled,
              self.sessionEpoch == epoch,
              self.appLibraryCalibrationGeneration == gen,
              self.shouldRunAppLibraryCalibration
        else { break }
        self.fetchLauncher()
        try? await Task.sleep(for: interval)
      }
      if let self, self.appLibraryCalibrationGeneration == gen {
        self.appLibraryCalibrationTask = nil
      }
    }
  }

  public func openApp(path: String, displayName: String? = nil) {
    let resolvedName = Self.resolvedDisplayName(displayName, fallbackPath: path)
    guard isActiveStreamingSession else {
      let msg = "当前未连接到 Mac，无法打开「\(resolvedName)」。"
      launchTimeoutTask?.cancel()
      launchTimeoutTask = nil
      launchState = .failed(targetKey: path, displayName: resolvedName, message: msg)
      lastBannerMessage = msg
      return
    }
    guard controller == .you else {
      let msg = "当前会话没有控制权，请先接管控制权后再打开「\(resolvedName)」。"
      launchTimeoutTask?.cancel()
      launchTimeoutTask = nil
      launchState = .failed(targetKey: path, displayName: resolvedName, message: msg)
      lastBannerMessage = msg
      return
    }
    delayedLaunchCompletionTask?.cancel()
    delayedLaunchCompletionTask = nil
    if let stalePendingID = pendingLaunchWindowID {
      let prior = windowBeforePendingLaunch
      pendingLaunchWindowID = nil
      windowBeforePendingLaunch = nil
      rollbackActiveWindow(fromFailedWindowID: stalePendingID, previousWindow: prior)
    }
    if activeAppPath != path {
      touchBarPID = nil
      touchBarItems = []
      clearStaleMenuBarIfSwitchingAway(targetPath: path, targetPID: nil, targetName: resolvedName)
    }
    pendingLaunchAppPath = path
    pendingLaunchWasOpenApp = true
    launchPreviousActiveWindowID = activeWindow?.id
    minimumQualifyingVideoEpoch = 0
    launchingAppPath = path
    launchStartedAt = .now
    let candidateWinID = launcher?.windows.first(where: { $0.appPath == path && $0.id != activeWindow?.id })?.id
    let candidatePID = launcher?.windows.first(where: { $0.appPath == path })?.pid
    armAppSwitchFence(
      targetAppPath: path,
      targetAppName: resolvedName,
      targetPID: candidatePID,
      targetWindowID: candidateWinID,
      duration: launchTimeout + .seconds(2)
    )
    pendingSettleWindowID = candidateWinID
    isWindowTransitionCurtainVisible = true
    isTransitionMaskVisible = true
    maskEvidenceMachine.beginWindowLaunch(settleWindowID: candidateWinID, hostConfirmed: false, now: .now)
    windowIDsBeforeLaunch = Set(launcher?.windows.map(\.id) ?? [])
    lastBannerMessage = nil
    launchState = .launching(targetKey: path, displayName: resolvedName)
    armLaunchTimeout(targetKey: path, displayName: resolvedName)
    telemetry.recordClick(kind: "openApp", label: (path as NSString).lastPathComponent)
    sendControl(.openApp(path: path))
  }

  public func showWindow(
    id: UInt32,
    pid: Int32,
    appPath: String? = nil,
    displayName: String? = nil
  ) {
    let targetKey = "window:\(id)"
    let resolvedName: String = if let displayName, !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      displayName
    } else if let appPath {
      Self.resolvedDisplayName(nil, fallbackPath: appPath)
    } else {
      "窗口"
    }
    guard isActiveStreamingSession else {
      let msg = "当前未连接到 Mac，无法切换到「\(resolvedName)」。"
      launchTimeoutTask?.cancel()
      launchTimeoutTask = nil
      launchingAppPath = appPath
      launchState = .failed(targetKey: targetKey, displayName: resolvedName, message: msg)
      lastBannerMessage = msg
      return
    }
    guard controller == .you else {
      let msg = "当前会话没有控制权，请先接管控制权后再切换到「\(resolvedName)」。"
      launchTimeoutTask?.cancel()
      launchTimeoutTask = nil
      launchingAppPath = appPath
      launchState = .failed(targetKey: targetKey, displayName: resolvedName, message: msg)
      lastBannerMessage = msg
      return
    }
    delayedLaunchCompletionTask?.cancel()
    delayedLaunchCompletionTask = nil
    if let existingTouchPID = touchBarPID, existingTouchPID != pid {
      touchBarPID = nil
      touchBarItems = []
    }
    clearStaleMenuBarIfSwitchingAway(targetPath: appPath, targetPID: pid > 0 ? pid : nil, targetName: resolvedName)
    let baselineWindow = (pendingLaunchWindowID == nil) ? activeWindow : windowBeforePendingLaunch
    windowBeforePendingLaunch = baselineWindow
    pendingLaunchWindowID = id
    activeWindow = (id, pid)
    pendingLaunchAppPath = appPath
    pendingLaunchWasOpenApp = false
    launchPreviousActiveWindowID = baselineWindow?.id
    minimumQualifyingVideoEpoch = 0
    launchingAppPath = appPath
    launchStartedAt = .now
    pendingSettleWindowID = id
    armAppSwitchFence(
      targetAppPath: appPath,
      targetAppName: resolvedName,
      targetPID: pid > 0 ? pid : nil,
      targetWindowID: id,
      duration: launchTimeout + .seconds(2)
    )
    isWindowTransitionCurtainVisible = true
    isTransitionMaskVisible = true
    maskEvidenceMachine.beginWindowLaunch(settleWindowID: id, hostConfirmed: false, now: .now)
    windowIDsBeforeLaunch = Set(launcher?.windows.map(\.id) ?? [])
    lastBannerMessage = nil
    launchState = .launching(targetKey: targetKey, displayName: resolvedName)
    armLaunchTimeout(targetKey: targetKey, displayName: resolvedName)
    telemetry.recordClick(kind: "showWindow", label: "\(resolvedName)#\(id)")
    sendControl(.showWindow(id: id, pid: pid))
  }

  public func cancelPendingLaunch() {
    launchTimeoutTask?.cancel()
    launchTimeoutTask = nil
    delayedLaunchCompletionTask?.cancel()
    delayedLaunchCompletionTask = nil
    awaitingWindowAppName = nil
    clearAppSwitchFence()
    let canceledWindowID = pendingLaunchWindowID
    let previousWindow = windowBeforePendingLaunch
    pendingLaunchWindowID = nil
    windowBeforePendingLaunch = nil
    pendingLaunchAppPath = nil
    pendingLaunchWasOpenApp = false
    launchingAppPath = nil
    launchStartedAt = nil
    cancelTransitionMaskImmediately()
    windowIDsBeforeLaunch = []
    launchState = .idle
    if let canceledWindowID {
      rollbackActiveWindow(fromFailedWindowID: canceledWindowID, previousWindow: previousWindow)
    }
  }

  public func clearLaunchError() {
    if case .launching = launchState {
      return
    }
    let wasFailed: Bool = {
      if case .failed = launchState { return true }
      return false
    }()
    if wasFailed {
      launchState = .idle
    }
    launchingAppPath = nil
    launchStartedAt = nil
    if wasFailed || !maskEvidenceMachine.isActive {
      cancelTransitionMaskImmediately()
    }
    lastBannerMessage = nil
  }

  public func fetchMenuBarIfSupported() {
    guard isActiveStreamingSession, supportsMenuBar else { return }
    menuError = nil
    sendControl(.fetchMenuBar)
  }

  public func fetchTouchBarIfSupported() {
    guard supportsTouchBar else {
      touchBarPID = nil
      touchBarItems = []
      return
    }
    guard isActiveStreamingSession else { return }
    pendingTouchBarActionInFlight = false
    sendControl(.fetchTouchBar)
  }

  public func ensureMenuBarLoaded(
    forceRefresh: Bool = false,
    timeout: Duration = .milliseconds(1800)
  ) async -> MenuBar? {
    if !forceRefresh, let bar = menuBar, !bar.titles.isEmpty {
      return bar
    }
    guard isActiveStreamingSession, supportsMenuBar else {
      return menuBar
    }
    let waiterID = UUID()
    fetchMenuBarIfSupported()
    let bar = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        menuBarWaiters[waiterID] = continuation
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: timeout)
          guard let self, let pending = self.menuBarWaiters.removeValue(forKey: waiterID) else { return }
          pending.resume(returning: self.menuBar)
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, let pending = self.menuBarWaiters.removeValue(forKey: waiterID) else { return }
        pending.resume(returning: nil)
      }
    }
    #if DEBUG
    if debugMenuFetchDelayMs > 0, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(debugMenuFetchDelayMs))
    }
    #endif
    return Task.isCancelled ? nil : bar
  }

  public func fetchMenu(index: Int) {
    guard isActiveStreamingSession, supportsMenuBar, let pid = menuBar?.pid else { return }
    menuError = nil
    loadingMenuIndices.insert(index)
    sendControl(.fetchMenu(pid: pid, index: index))
  }

  public func loadMenuItems(index: Int, timeout: Duration = .milliseconds(1800)) async -> [MenuItem]? {
    if let cached = fetchedMenus[index] {
      return cached
    }
    guard isActiveStreamingSession, supportsMenuBar, menuBar != nil else { return nil }
    let waiterID = UUID()
    fetchMenu(index: index)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        var bucket = menuItemWaiters[index] ?? [:]
        bucket[waiterID] = continuation
        menuItemWaiters[index] = bucket
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: timeout)
          guard let self, let pending = self.menuItemWaiters[index]?.removeValue(forKey: waiterID) else { return }
          if self.menuItemWaiters[index]?.isEmpty == true {
            self.menuItemWaiters.removeValue(forKey: index)
          }
          pending.resume(returning: self.fetchedMenus[index])
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, let pending = self.menuItemWaiters[index]?.removeValue(forKey: waiterID) else { return }
        if self.menuItemWaiters[index]?.isEmpty == true {
          self.menuItemWaiters.removeValue(forKey: index)
        }
        pending.resume(returning: nil)
      }
    }
  }

  public func pressMenuItem(path: [Int]) {
    guard isActiveStreamingSession, supportsMenuBar, let pid = menuBar?.pid else { return }
    beginMenuActionLoadingHUD()
    sendControl(.pressMenuItem(pid: pid, path: path))
  }

  public func pressTouchBarItem(path: [Int]) {
    guard isActiveStreamingSession, let pid = touchBarPID else { return }
    pendingTouchBarActionInFlight = true
    sendControl(.pressTouchBarItem(pid: pid, path: path))
  }

  public func setTouchBarValue(path: [Int], value: Double) {
    guard isActiveStreamingSession, let pid = touchBarPID else { return }
    pendingTouchBarActionInFlight = true
    sendControl(.setTouchBarValue(pid: pid, path: path, value: value))
  }

  public func setAdaptiveDataSaver(_ enabled: Bool) {
    adaptiveDataSaverEnabled = enabled
    adaptiveQualityController.clampToCeiling(dataSaverEnabled: enabled)
    applyEffectiveStreamControl(forceFitsContent: true)
  }

  public func applyHostQualitySettings(_ quality: HostQualitySettings, forceFitsContent: Bool = false) {
    hostQualitySettings = quality
    let resolved = quality.resolved(adaptiveDataSaverEnabled: adaptiveDataSaverEnabled)
    adaptiveQualityController.isEnabled = resolved.usesAdaptiveQuality
    if resolved.usesAdaptiveQuality {
      adaptiveQualityController.reset(dataSaverEnabled: adaptiveDataSaverEnabled)
    }
    applyEffectiveStreamControl(forceFitsContent: forceFitsContent)
  }

  public func setAdaptiveStreamQualityEnabled(_ enabled: Bool) {
    guard adaptiveQualityController.isEnabled != enabled else { return }
    adaptiveQualityController.isEnabled = enabled
    if !enabled {
      adaptiveQualityController.reset(dataSaverEnabled: adaptiveDataSaverEnabled)
    }
    applyEffectiveStreamControl(forceFitsContent: true)
  }

  public func setPictureInPicturePowerSave(_ enabled: Bool) {
    guard isPictureInPicturePowerSaveActive != enabled else { return }
    isPictureInPicturePowerSaveActive = enabled
    adaptiveQualityController.setPiPPowerSaving(enabled)
    applyEffectiveStreamControl()
    if !enabled, isActiveStreamingSession {
      requestKeyframe()
    }
  }

  public func setRemoteCameraEnabled(_ enabled: Bool) {
    remoteCameraService.setEnabled(enabled)
  }

  public func setRemoteCameraPosition(_ position: RemoteCameraPosition) {
    remoteCameraService.setPreferredPosition(position)
  }

  private func applyEffectiveStreamControl(forceFitsContent: Bool = false) {
    let resolved = hostQualitySettings.resolved(adaptiveDataSaverEnabled: adaptiveDataSaverEnabled)
    let targetBitrate: Int
    let targetFPS: Int
    let targetScale: Double
    let isDegraded: Bool
    let tierName: String?

    if isPictureInPicturePowerSaveActive {
      targetBitrate = AdaptiveQualityTier.pipPowerSaveBitrateBps
      targetFPS = 1
      targetScale = resolved.usesAdaptiveQuality
        ? adaptiveQualityController.targetEncodingScale(dataSaverEnabled: adaptiveDataSaverEnabled)
        : resolved.encodingScale
      isDegraded = false
      tierName = nil
    } else if resolved.usesAdaptiveQuality {
      targetBitrate = adaptiveQualityController.targetBitrateBps(dataSaverEnabled: adaptiveDataSaverEnabled)
      targetFPS = targetSessionMaxFPS
      targetScale = adaptiveQualityController.targetEncodingScale(dataSaverEnabled: adaptiveDataSaverEnabled)
      isDegraded = adaptiveQualityController.isDegraded(dataSaverEnabled: adaptiveDataSaverEnabled)
      tierName = isDegraded ? adaptiveQualityController.currentTier.shortLabel : nil
    } else {
      targetBitrate = resolved.maxBitrateBps
      targetFPS = resolved.maxFPS
      targetScale = resolved.encodingScale
      isDegraded = false
      tierName = hostQualitySettings.mode.shortTitle
    }

    streamQualityMonitor.collector.recordAdaptiveState(
      tierName: tierName,
      isDegraded: isDegraded,
      appliedMaxBitrateBps: targetBitrate,
      isPiPPowerSaving: isPictureInPicturePowerSaveActive
    )
    guard isActiveStreamingSession else { return }
    if lastSentMaxBitrateBps != targetBitrate {
      lastSentMaxBitrateBps = targetBitrate
      sendControl(.setMaxBitrate(bitrate: targetBitrate))
    }
    if forceFitsContent {
      sendControl(.setFitsContent(fits: true))
    }
    if supportsDynamicStreamControl {
      if lastSentMaxFPS != targetFPS {
        lastSentMaxFPS = targetFPS
        sendControl(.setMaxFPS(fps: targetFPS))
      }
      if lastSentEncodingScale == nil || abs((lastSentEncodingScale ?? 1.0) - targetScale) > 0.0001 {
        lastSentEncodingScale = targetScale
        appliedEncodingScale = targetScale
        sendControl(.setScale(scale: targetScale))
      }
    } else {
      appliedEncodingScale = 1.0
    }
  }

  private nonisolated func enqueueCameraVideoPacket(_ packet: VideoPacket) {
    let payload = packet.encode()
    guard payload.count <= Relay.maxFrameSize else { return }
    let frame = TransportFrame(channel: .video, payload: payload)
    sender.enqueue(frame)
  }

  public func emitToast(_ message: String, systemImage: String = "exclamationmark.circle") {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    lastBannerMessage = trimmed
    latestToastEvent = SessionToastEvent(message: trimmed, systemImage: systemImage)
  }

  private func pruneExpiredPendingWindowCloses(now: ContinuousClock.Instant = .now) {
    let expired = pendingClosingWindows.compactMap { id, rec in
      (now - rec.requestedAt >= Self.pendingWindowCloseTTL) ? id : nil
    }
    guard !expired.isEmpty else { return }
    for id in expired {
      pendingClosingWindows.removeValue(forKey: id)
      cancelCloseVerification(id: id)
      if closingActiveWindowID == id {
        closingActiveWindowID = nil
      }
    }
    let expiredSet = Set(expired)
    pendingCloseOrder.removeAll { expiredSet.contains($0) }
    emitToast("未收到 Mac 的关闭确认，已恢复窗口卡片。", systemImage: "questionmark.circle")
  }

  private func removePendingWindowClose(id: UInt32) {
    pendingClosingWindows.removeValue(forKey: id)
    pendingCloseOrder.removeAll { $0 == id }
    cancelCloseVerification(id: id)
    if closingActiveWindowID == id {
      closingActiveWindowID = nil
    }
  }

  public func closeWindow(_ window: RunningWindowItem, requestedAt: ContinuousClock.Instant = .now) {
    pruneExpiredPendingWindowCloses(now: requestedAt)
    pendingClosingWindows[window.id] = PendingWindowCloseRecord(
      requestedAt: requestedAt,
      pid: window.window.pid
    )
    pendingCloseOrder.removeAll { $0 == window.id }
    pendingCloseOrder.append(window.id)
    closeVerificationFetchIDs.remove(window.id)
    if activeWindow?.id == window.id {
      closingActiveWindowID = window.id
    }
    sendControl(.closeWindow(id: window.id, pid: window.window.pid))
    scheduleCloseVerification(id: window.id)
  }

  /// Re-reads the host's window list shortly after a close request, so a close that the host answered
  /// nothing about (or answered late) still reconciles the drawer's cards and window count instead of
  /// leaving the card dimmed until `pendingWindowCloseTTL` quietly drops the record.
  private func scheduleCloseVerification(id: UInt32) {
    closeVerificationTasks[id]?.cancel()
    let epoch = sessionEpoch
    let startedAt = ContinuousClock.now
    let finalDelay = closeVerificationFinalDelay
    let probes = closeVerificationProbeOffsets.filter { $0 < finalDelay }.sorted()
    closeVerificationTasks[id] = Task { @MainActor [weak self] in
      for offset in probes {
        let elapsed = ContinuousClock.now - startedAt
        if offset > elapsed {
          try? await Task.sleep(for: offset - elapsed)
        }
        guard let self,
              !Task.isCancelled,
              self.sessionEpoch == epoch,
              self.isActiveStreamingSession,
              self.pendingClosingWindows[id] != nil
        else { return }
        self.fetchLauncher()
      }
      let elapsedBeforeFinal = ContinuousClock.now - startedAt
      if finalDelay > elapsedBeforeFinal {
        try? await Task.sleep(for: finalDelay - elapsedBeforeFinal)
      }
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.isActiveStreamingSession,
            self.pendingClosingWindows[id] != nil
      else { return }
      self.closeVerificationTasks[id] = nil
      self.closeVerificationFetchIDs.insert(id)
      self.fetchLauncher()
    }
  }

  private func cancelCloseVerification(id: UInt32) {
    closeVerificationTasks[id]?.cancel()
    closeVerificationTasks[id] = nil
    closeVerificationFetchIDs.remove(id)
  }

  public func closeActiveWindow() {
    guard let target = activeWindow ?? launcher?.windows.first.map({ ($0.id, $0.pid) }) else { return }
    if let existing = launcher?.windows.first(where: { $0.id == target.id }) {
      let item = RunningWindowItem(window: existing, isActiveOnSession: activeWindow?.id == existing.id)
      closeWindow(item)
    } else {
      let fallbackItem = RunningWindowItem(
        window: LauncherWindow(
          id: target.id,
          pid: target.pid,
          title: "",
          appName: "",
          appPath: activeAppPath,
          width: 0,
          height: 0
        ),
        isActiveOnSession: true
      )
      closeWindow(fallbackItem)
    }
  }

  public func fetchDockMenu(path: String, timeout: Duration = .seconds(2)) {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    dockMenuTimeoutTask?.cancel()
    dockMenuRequestGeneration &+= 1
    let gen = dockMenuRequestGeneration
    pendingDockMenuRequest = (generation: gen, path: trimmed)
    loadingDockMenuPath = trimmed
    activeDockMenuPath = nil
    activeDockMenuItems = nil
    sendControl(.fetchDockMenu(path: trimmed))

    dockMenuTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: timeout)
      guard let self,
            !Task.isCancelled,
            let pending = self.pendingDockMenuRequest,
            pending.generation == gen,
            self.dockMenuRequestGeneration == gen,
            self.loadingDockMenuPath == trimmed
      else { return }
      self.dockMenuRequestGeneration &+= 1
      self.pendingDockMenuRequest = nil
      self.loadingDockMenuPath = nil
      self.activeDockMenuPath = nil
      self.activeDockMenuItems = nil
      self.emitToast(Self.noDockMenuToastText, systemImage: "menubar.dock.rectangle")
    }
  }

  public func loadDockMenuItems(path: String, timeout: Duration = .seconds(2)) async -> [MenuItem]? {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    dockMenuTimeoutTask?.cancel()
    dockMenuTimeoutTask = nil
    dockMenuRequestGeneration &+= 1
    let gen = dockMenuRequestGeneration
    pendingDockMenuRequest = (generation: gen, path: trimmed)
    loadingDockMenuPath = trimmed
    activeDockMenuPath = nil
    activeDockMenuItems = nil
    let waiterID = UUID()
    sendControl(.fetchDockMenu(path: trimmed))

    let items = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        dockMenuWaiters[waiterID] = (generation: gen, path: trimmed, continuation: continuation)
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: timeout)
          guard let self, let expired = self.dockMenuWaiters.removeValue(forKey: waiterID) else { return }
          if self.pendingDockMenuRequest?.generation == gen {
            self.dockMenuRequestGeneration &+= 1
            self.pendingDockMenuRequest = nil
            self.loadingDockMenuPath = nil
          }
          expired.continuation.resume(returning: nil)
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, let cancelled = self.dockMenuWaiters.removeValue(forKey: waiterID) else { return }
        if self.pendingDockMenuRequest?.generation == gen {
          self.dockMenuRequestGeneration &+= 1
          self.pendingDockMenuRequest = nil
          self.loadingDockMenuPath = nil
        }
        cancelled.continuation.resume(returning: nil)
      }
    }
    #if DEBUG
    if debugMenuFetchDelayMs > 0, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(debugMenuFetchDelayMs))
    }
    #endif
    return Task.isCancelled ? nil : items
  }

  public func dismissDockMenu() {
    dockMenuTimeoutTask?.cancel()
    dockMenuTimeoutTask = nil
    dockMenuRequestGeneration &+= 1
    pendingDockMenuRequest = nil
    loadingDockMenuPath = nil
    activeDockMenuPath = nil
    activeDockMenuItems = nil
    let waiters = dockMenuWaiters
    dockMenuWaiters.removeAll()
    for (_, w) in waiters {
      w.continuation.resume(returning: nil)
    }
  }

  public static func isQuitLikeDockMenuItemTitle(_ title: String?) -> Bool {
    guard let raw = title?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return false
    }
    let normalized = raw
      .replacingOccurrences(of: "…", with: "")
      .replacingOccurrences(of: "...", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard !normalized.isEmpty else { return false }
    let exactMatches: Set<String> = [
      "退出",
      "强制退出",
      "結束",
      "強制結束",
      "quit",
      "force quit",
      "終了",
      "強制終了",
      "종료",
      "강제 종료",
    ]
    if exactMatches.contains(normalized) {
      return true
    }
    let prefixMatches = [
      "退出 ",
      "强制退出 ",
      "結束 ",
      "強制結束 ",
      "quit ",
      "force quit ",
      "終了 ",
      "強制終了 ",
    ]
    return prefixMatches.contains { normalized.hasPrefix($0) }
  }

  private static func resolveMenuItemTitle(at indexPath: [Int], in items: [MenuItem]?) -> String? {
    guard let items, !indexPath.isEmpty else { return nil }
    var currentItems = items
    var lastTitle: String?
    for (depth, index) in indexPath.enumerated() {
      guard index >= 0, index < currentItems.count else { return nil }
      let entry = currentItems[index]
      lastTitle = entry.title
      if depth < indexPath.count - 1 {
        guard let submenu = entry.submenu else { return nil }
        currentItems = submenu
      }
    }
    return lastTitle
  }

  public func pressDockMenuItem(path: String, item: [Int], itemTitle: String? = nil) {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !item.isEmpty else { return }
    let resolvedTitle = itemTitle ?? (activeDockMenuPath == trimmed ? Self.resolveMenuItemTitle(at: item, in: activeDockMenuItems) : nil)
    let isQuitAction = Self.isQuitLikeDockMenuItemTitle(resolvedTitle)
    let canonicalTargetPath = Self.canonicalAppPath(trimmed)
    let baselineWindowIDs = Set(
      (launcher?.windows ?? []).compactMap { win -> UInt32? in
        guard let winPath = win.appPath, !winPath.isEmpty else { return nil }
        return Self.canonicalAppPath(winPath) == canonicalTargetPath ? win.id : nil
      }
    )
    let wasRunningInDock = launcher?.dock.contains {
      Self.canonicalAppPath($0.path) == canonicalTargetPath && $0.isRunning
    } ?? false
    if isQuitAction {
      cancelMenuActionLoadingHUD()
    } else {
      beginMenuActionLoadingHUD()
    }
    sendControl(.pressDockMenuItem(path: trimmed, item: item))
    dismissDockMenu()
    fetchLauncher()
    scheduleDockActionReconciliation(
      canonicalAppPath: canonicalTargetPath,
      baselineWindowIDs: baselineWindowIDs,
      wasAppRunningOrHadWindows: wasRunningInDock || !baselineWindowIDs.isEmpty,
      isQuitAction: isQuitAction
    )
  }

  private func scheduleDockActionReconciliation(
    canonicalAppPath: String,
    baselineWindowIDs: Set<UInt32>,
    wasAppRunningOrHadWindows: Bool,
    isQuitAction: Bool
  ) {
    cancelDockActionReconciliation()
    guard isActiveStreamingSession, lockedUser == nil else { return }
    let offsets = dockActionReconcileOffsets.sorted()
    guard !offsets.isEmpty else { return }
    dockActionReconcileGeneration &+= 1
    let gen = dockActionReconcileGeneration
    let epoch = sessionEpoch
    let startedAt = ContinuousClock.now
    pendingDockActionReconciliation = PendingDockActionReconciliation(
      generation: gen,
      epoch: epoch,
      canonicalAppPath: canonicalAppPath,
      baselineWindowIDs: baselineWindowIDs,
      wasAppRunningOrHadWindows: wasAppRunningOrHadWindows,
      isQuitAction: isQuitAction
    )
    dockActionReconcileTask = Task { @MainActor [weak self] in
      for offset in offsets {
        let elapsed = ContinuousClock.now - startedAt
        if offset > elapsed {
          try? await Task.sleep(for: offset - elapsed)
        }
        guard let self,
              !Task.isCancelled,
              self.sessionEpoch == epoch,
              self.isActiveStreamingSession,
              self.lockedUser == nil,
              self.pendingDockActionReconciliation?.generation == gen
        else { return }
        self.fetchLauncher()
      }
      if let self, self.pendingDockActionReconciliation?.generation == gen {
        self.pendingDockActionReconciliation = nil
        self.dockActionReconcileTask = nil
      }
    }
  }

  private func cancelDockActionReconciliation() {
    dockActionReconcileGeneration &+= 1
    dockActionReconcileTask?.cancel()
    dockActionReconcileTask = nil
    pendingDockActionReconciliation = nil
  }

  private func evaluatePendingDockActionReconciliation(against contents: LauncherContents) {
    guard let pending = pendingDockActionReconciliation, pending.epoch == sessionEpoch else { return }
    let currentAllWindowIDs = Set(contents.windows.map(\.id))
    let currentTargetWindowIDs = Set(
      contents.windows.compactMap { win -> UInt32? in
        guard let path = win.appPath, !path.isEmpty else { return nil }
        return Self.canonicalAppPath(path) == pending.canonicalAppPath ? win.id : nil
      }
    )
    let stillRunningInDock = contents.dock.contains {
      Self.canonicalAppPath($0.path) == pending.canonicalAppPath && $0.isRunning
    }
    let targetDisappeared = currentTargetWindowIDs.isEmpty
      && !stillRunningInDock
      && pending.baselineWindowIDs.isDisjoint(with: currentAllWindowIDs)
    if (pending.isQuitAction || pending.wasAppRunningOrHadWindows) && targetDisappeared {
      cancelDockActionReconciliation()
    } else if !pending.isQuitAction && pending.wasAppRunningOrHadWindows
                && !currentTargetWindowIDs.subtracting(pending.baselineWindowIDs).isEmpty
    {
      cancelDockActionReconciliation()
    } else if !pending.isQuitAction && !pending.wasAppRunningOrHadWindows
                && (!currentTargetWindowIDs.isEmpty || stillRunningInDock)
    {
      cancelDockActionReconciliation()
    }
  }

  private func currentMenuActionWindowSignature() -> [String] {
    (launcher?.windows ?? []).map { "\($0.id):\($0.pid):\($0.width)x\($0.height):\($0.title)" }
  }

  public func beginMenuActionLoadingHUD(
    minDuration: Duration = .milliseconds(300),
    slowCaptionThreshold: Duration = .milliseconds(1500),
    timeout: Duration = .seconds(3)
  ) {
    cancelMenuActionTasksOnly()
    menuActionGeneration &+= 1
    let gen = menuActionGeneration
    menuActionStartedAt = .now
    menuActionBaselineWindowSignature = currentMenuActionWindowSignature()
    menuActionBaselineDisplay = displaySize
    menuActionBaselineShowsWindow = showsWindow
    menuActionLoadingPhase = .spinnerOnly

    menuActionSlowCaptionTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: slowCaptionThreshold)
      guard let self, !Task.isCancelled, self.menuActionGeneration == gen, self.menuActionLoadingPhase == .spinnerOnly else { return }
      self.menuActionLoadingPhase = .slowCaption(Self.menuActionSlowCaptionText)
    }

    menuActionTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: timeout)
      guard let self, !Task.isCancelled, self.menuActionGeneration == gen, self.menuActionLoadingPhase != .hidden else { return }
      self.cancelMenuActionTasksOnly()
      self.menuActionLoadingPhase = .hidden
      self.emitToast(Self.menuActionTimeoutToastText, systemImage: "exclamationmark.circle")
    }

    menuActionPollTask = Task { @MainActor [weak self] in
      let delays: [Int] = [320, 530, 750, 750]
      for ms in delays {
        try? await Task.sleep(for: .milliseconds(ms))
        guard let self, !Task.isCancelled, self.menuActionGeneration == gen, self.menuActionLoadingPhase != .hidden else { return }
        if self.isActiveStreamingSession {
          self.fetchLauncher()
        }
      }
    }
  }

  public func cancelMenuActionLoadingHUD() {
    cancelMenuActionTasksOnly()
    menuActionGeneration &+= 1
    menuActionStartedAt = nil
    menuActionLoadingPhase = .hidden
  }

  private func cancelMenuActionTasksOnly() {
    menuActionSlowCaptionTask?.cancel()
    menuActionSlowCaptionTask = nil
    menuActionTimeoutTask?.cancel()
    menuActionTimeoutTask = nil
    menuActionMinDurationDismissTask?.cancel()
    menuActionMinDurationDismissTask = nil
    menuActionPollTask?.cancel()
    menuActionPollTask = nil
  }

  internal func noteMenuActionHostWindowResponded(force: Bool = false, minDuration: Duration = .milliseconds(300)) {
    guard menuActionLoadingPhase != .hidden, menuActionMinDurationDismissTask == nil else { return }
    let hasChanged = force
      || currentMenuActionWindowSignature() != menuActionBaselineWindowSignature
      || displaySize != menuActionBaselineDisplay
      || showsWindow != menuActionBaselineShowsWindow
    guard hasChanged else { return }

    menuActionSlowCaptionTask?.cancel()
    menuActionSlowCaptionTask = nil
    menuActionTimeoutTask?.cancel()
    menuActionTimeoutTask = nil
    menuActionPollTask?.cancel()
    menuActionPollTask = nil

    let gen = menuActionGeneration
    let elapsed = menuActionStartedAt.map { ContinuousClock.now - $0 } ?? minDuration
    if elapsed >= minDuration {
      menuActionStartedAt = nil
      menuActionLoadingPhase = .hidden
    } else {
      let remaining = minDuration - elapsed
      menuActionMinDurationDismissTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: remaining)
        guard let self, !Task.isCancelled, self.menuActionGeneration == gen else { return }
        self.menuActionMinDurationDismissTask = nil
        self.menuActionStartedAt = nil
        self.menuActionLoadingPhase = .hidden
      }
    }
  }

  public enum ClipboardFetchResult: Equatable, Sendable {
    case received(String?)
    case timedOut
    case unavailable
  }

  public func subscribeClipboard() {
    guard isActiveStreamingSession, isClipboardSyncEnabled, !hasSubscribedClipboard else { return }
    hasSubscribedClipboard = true
    clipboardLog.notice("[clipboard] dir=local->remote event=subscribe")
    sendControl(.subscribeClipboard)
  }

  public func setClipboardSyncEnabled(_ enabled: Bool) {
    isClipboardSyncEnabled = enabled
    clipboardMonitor.setEnabled(enabled)
    clipboardLog.notice("[clipboard] dir=local->remote event=sync_toggle enabled=\(enabled)")
    if enabled && isActiveStreamingSession {
      subscribeClipboard()
    }
  }

  public func fetchClipboardResult(timeout: Duration = .seconds(3)) async -> ClipboardFetchResult {
    guard isActiveStreamingSession else { return .unavailable }
    let id = UUID()
    let epoch = sessionEpoch
    clipboardLog.notice("[clipboard] dir=local->remote event=fetch_request")
    return await withCheckedContinuation { continuation in
      clipboardFetchWaiters[id] = continuation
      sendControl(.fetchClipboard)

      Task { @MainActor [weak self] in
        try? await Task.sleep(for: timeout)
        guard let self, self.sessionEpoch == epoch else { return }
        if let pending = self.clipboardFetchWaiters.removeValue(forKey: id) {
          clipboardLog.notice("[clipboard] dir=local->remote event=fetch_timeout")
          pending.resume(returning: .timedOut)
        }
      }
    }
  }

  @discardableResult
  public func fetchClipboard(timeout: Duration = .seconds(3)) async -> String? {
    switch await fetchClipboardResult(timeout: timeout) {
    case .received(let text):
      return text
    case .timedOut, .unavailable:
      return nil
    }
  }

  public func setClipboard(text: String) {
    guard isActiveStreamingSession else { return }
    let byteCount = text.utf8.count
    guard !text.isEmpty, byteCount <= ClipboardSyncMonitor.maxClipboardUTF8Bytes else {
      clipboardLog.notice("[clipboard] dir=local->remote event=skip_invalid_manual_set len=\(byteCount)")
      return
    }
    clipboardMonitor.noteSentText(text)
    clipboardLog.notice("[clipboard] dir=local->remote event=manual_set len=\(byteCount)")
    sendControl(.setClipboard(text: text))
  }

  private func sendLocalClipboardFromMonitor(_ text: String) {
    guard isActiveStreamingSession, isClipboardSyncEnabled else { return }
    let byteCount = text.utf8.count
    guard !text.isEmpty, byteCount <= ClipboardSyncMonitor.maxClipboardUTF8Bytes else { return }
    clipboardLog.notice("[clipboard] dir=local->remote event=auto_set len=\(byteCount)")
    sendControl(.setClipboard(text: text))
  }

  // MARK: - Rich Clipboard Image & Chunked File Transfer (Batch A Opt-in)

  public enum ClipboardImageFetchResult: Equatable, Sendable {
    case received(RemoteClipboardImage?)
    case unsupported
    case timedOut
    case unavailable
  }

  public func setClipboardImageAutoSyncEnabled(_ enabled: Bool) {
    isClipboardImageAutoSyncEnabled = enabled
    UserDefaults.standard.set(enabled, forKey: Self.clipboardImageAutoSyncEnabledDefaultsKey)
  }

  public func subscribeClipboardImage() {
    guard isActiveStreamingSession, supportsRichClipboard, !hasSubscribedClipboardImage else { return }
    hasSubscribedClipboardImage = true
    clipboardLog.notice("[clipboard-image] dir=local->remote event=subscribe")
    sendControl(.subscribeClipboardImage)
  }

  public func fetchClipboardImageResult(timeout: Duration = .seconds(5)) async -> ClipboardImageFetchResult {
    guard isActiveStreamingSession else { return .unavailable }
    guard supportsRichClipboard else { return .unsupported }
    let id = UUID()
    let epoch = sessionEpoch
    clipboardLog.notice("[clipboard-image] dir=local->remote event=fetch_request")
    return await withCheckedContinuation { continuation in
      clipboardImageFetchWaiters[id] = continuation
      sendControl(.fetchClipboardImage)

      Task { @MainActor [weak self] in
        try? await Task.sleep(for: timeout)
        guard let self, self.sessionEpoch == epoch else { return }
        if let pending = self.clipboardImageFetchWaiters.removeValue(forKey: id) {
          clipboardLog.notice("[clipboard-image] dir=local->remote event=fetch_timeout")
          pending.resume(returning: .timedOut)
        }
      }
    }
  }

  @discardableResult
  public func sendClipboardImage(data: Data, info: ClipboardImageInfo) async -> Bool {
    guard isActiveStreamingSession,
          supportsRichClipboard,
          TransferID.isValid(info.id),
          !data.isEmpty,
          data.count <= Relay.clientBlobLimit,
          Int(info.size) == data.count,
          Self.hasValidImageMagic(data, mime: info.mime),
          let controlPayload = try? RelayFrame.controlPayload(ControlRequest.setClipboardImage(image: info))
    else { return false }

    lastSentClipboardImageSHA256 = Self.sha256Hex(data)
    let blob = Blob.clipboardImage(id: info.id, data: data)
    onControlRequestSentForTesting?(.setClipboardImage(image: info))
    onBlobSentForTesting?(blob)

    let frames = [
      TransportFrame(channel: .control, payload: controlPayload),
      TransportFrame(channel: .blob, payload: blob.encode()),
    ]
    sender.enqueueBatch(frames)
    clipboardLog.notice("[clipboard-image] dir=local->remote event=send id=\(info.id, privacy: .public) bytes=\(data.count)")
    return true
  }

  public func setClipboardImage(
    _ image: UIImage,
    originalData: Data? = nil
  ) async -> Result<ClipboardImageInfo, Error> {
    guard isActiveStreamingSession else {
      return .failure(FileTransferError.sessionDisconnected)
    }
    guard supportsRichClipboard else {
      return .failure(FileTransferError.transferFailed("需升级 Mac 端 Veil/PinnaceHost 以开启双向图片剪贴板传输。"))
    }
    let payload = await Task.detached(priority: .userInitiated) {
      Self.prepareClipboardImagePayload(from: image, preferredData: originalData)
    }.value
    guard let payload else {
      return .failure(FileTransferError.unreadableImage)
    }
    let sent = await sendClipboardImage(data: payload.data, info: payload.info)
    guard sent else {
      return .failure(FileTransferError.sessionDisconnected)
    }
    return .success(payload.info)
  }

  public nonisolated static func prepareClipboardImagePayload(
    from image: UIImage,
    preferredData: Data? = nil,
    maxBytes: Int = Relay.clientBlobLimit
  ) -> (info: ClipboardImageInfo, data: Data, sha256: String)? {
    let limit = min(maxBytes, Relay.clientBlobLimit)
    let transferID = "cimg-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())"

    if let preferredData,
       !preferredData.isEmpty,
       preferredData.count <= limit,
       image.imageOrientation == .up,
       let detectedMime = detectedClipboardImageMime(preferredData),
       let source = CGImageSourceCreateWithData(preferredData as CFData, nil),
       let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
    {
      let info = ClipboardImageInfo(
        id: transferID,
        mime: detectedMime,
        size: UInt32(preferredData.count),
        width: UInt32(cgImage.width),
        height: UInt32(cgImage.height)
      )
      return (info, preferredData, sha256Hex(preferredData))
    }

    let upright = normalizedUprightImage(image)
    let pixelDims: (width: UInt32?, height: UInt32?) = if let cg = upright.cgImage {
      (UInt32(cg.width), UInt32(cg.height))
    } else {
      (
        UInt32(max(1, Int((upright.size.width * upright.scale).rounded()))),
        UInt32(max(1, Int((upright.size.height * upright.scale).rounded())))
      )
    }

    if let pngData = upright.pngData(),
       !pngData.isEmpty,
       pngData.count <= limit,
       hasValidImageMagic(pngData, mime: "image/png")
    {
      let info = ClipboardImageInfo(
        id: transferID,
        mime: "image/png",
        size: UInt32(pngData.count),
        width: pixelDims.width,
        height: pixelDims.height
      )
      return (info, pngData, sha256Hex(pngData))
    }

    for quality in [0.90, 0.80, 0.70, 0.55, 0.40] {
      if let jpeg = upright.jpegData(compressionQuality: quality),
         !jpeg.isEmpty,
         jpeg.count <= limit,
         hasValidImageMagic(jpeg, mime: "image/jpeg")
      {
        let info = ClipboardImageInfo(
          id: transferID,
          mime: "image/jpeg",
          size: UInt32(jpeg.count),
          width: pixelDims.width,
          height: pixelDims.height
        )
        return (info, jpeg, sha256Hex(jpeg))
      }
    }

    let baseSize = CGSize(
      width: max(2, upright.size.width * upright.scale),
      height: max(2, upright.size.height * upright.scale)
    )
    for factor in [0.75, 0.50, 0.35, 0.25] {
      let scaledSize = CGSize(
        width: max(2, (baseSize.width * factor).rounded()),
        height: max(2, (baseSize.height * factor).rounded())
      )
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1.0
      let renderer = UIGraphicsImageRenderer(size: scaledSize, format: format)
      let scaled = renderer.image { _ in
        upright.draw(in: CGRect(origin: .zero, size: scaledSize))
      }
      if let jpeg = scaled.jpegData(compressionQuality: 0.80),
         !jpeg.isEmpty,
         jpeg.count <= limit,
         hasValidImageMagic(jpeg, mime: "image/jpeg")
      {
        let info = ClipboardImageInfo(
          id: transferID,
          mime: "image/jpeg",
          size: UInt32(jpeg.count),
          width: UInt32(scaledSize.width),
          height: UInt32(scaledSize.height)
        )
        return (info, jpeg, sha256Hex(jpeg))
      }
    }

    return nil
  }

  public func subscribeHostFiles() {
    guard isActiveStreamingSession, supportsFileTransfer, !hasSubscribedHostFiles else { return }
    hasSubscribedHostFiles = true
    sendControl(.subscribeHostFiles)
  }

  public func fetchHostFiles() {
    guard isActiveStreamingSession, supportsFileTransfer else { return }
    fileTransferService.markHostFilesRefreshStarted()
    sendControl(.fetchHostFiles)
  }

  public func requestHostFile(id: String) {
    guard isActiveStreamingSession, supportsFileTransfer, TransferID.isValid(id) else { return }
    sendControl(.requestHostFile(id: id))
  }

  public func sendFileTransferStart(file: FileTransferInfo) {
    guard isActiveStreamingSession, supportsFileTransfer, TransferID.isValid(file.id) else { return }
    sendControl(.fileTransferStart(file: file))
  }

  public func sendFileChunkWithBackpressure(transferID: String, chunkIndex: UInt32, data: Data) async throws {
    guard isActiveStreamingSession, supportsFileTransfer else {
      throw FileTransferError.sessionDisconnected
    }
    guard TransferID.isValid(transferID), data.count <= Relay.maxFileChunkSize else {
      throw FileTransferError.transferFailed("分片参数不符合协议要求")
    }
    let blob = Blob.fileChunk(transferID: transferID, chunkIndex: chunkIndex, data: data)
    onBlobSentForTesting?(blob)
    let frame = TransportFrame(channel: .blob, payload: blob.encode())
    if connection != nil {
      try await sender.sendAndAwait(frame)
    } else if onBlobSentForTesting != nil || onControlRequestSentForTesting != nil {
      return
    } else {
      throw FileTransferError.sessionDisconnected
    }
  }

  public func sendFileTransferFinishWithOrdering(id: String, sha256: String?) async throws {
    guard isActiveStreamingSession, supportsFileTransfer else {
      throw FileTransferError.sessionDisconnected
    }
    let request = ControlRequest.fileTransferFinish(id: id, sha256: sha256)
    onControlRequestSentForTesting?(request)
    guard let payload = try? RelayFrame.controlPayload(request) else {
      throw FileTransferError.transferFailed("控制消息编码失败")
    }
    if connection != nil {
      try await sender.sendAndAwait(TransportFrame(channel: .control, payload: payload))
    } else if onBlobSentForTesting != nil || onControlRequestSentForTesting != nil {
      return
    } else {
      throw FileTransferError.sessionDisconnected
    }
  }

  public func cancelFileTransfer(id: String) {
    guard isActiveStreamingSession, supportsFileTransfer, TransferID.isValid(id) else { return }
    sendControl(.fileTransferCancel(id: id))
  }

  // MARK: - Host Batch B Extensions (Cursor Shape, Auth Approval, Process Recovery)

  public func subscribeCursorShape() {
    guard isActiveStreamingSession, supportsCursorShape, !hasSubscribedCursorShape else { return }
    hasSubscribedCursorShape = true
    sendControl(.subscribeCursorShape)
  }

  // MARK: - Item 100 & Item 102 (Full Desktop Mode & High-Fidelity Audio)

  @discardableResult
  public func setDesktopMode(_ mode: DesktopMode, display: DisplaySize? = nil) -> Bool {
    guard isActiveStreamingSession, supportsFullDesktop else { return false }
    let evenDisplay = display.map(ViewportInputCoordinateMapper.evenPixelSize)
    lastRequestedDesktopMode = mode
    lastRequestedDesktopModeDisplay = evenDisplay
    sessionLog.notice(
      "[ext] sending setDesktopMode mode=\(mode.rawValue) display=\(evenDisplay.map { "\($0.width)x\($0.height)" } ?? "nil", privacy: .public)"
    )
    sendControl(.setDesktopMode(mode: mode, display: evenDisplay))
    return true
  }

  /// Sets the user's preferred desktop presentation mode for the built-in screen.
  /// While an external display is actively outputting, the preference is persisted and deferred until unplug.
  @discardableResult
  public func setBuiltInDesktopMode(
    _ mode: DesktopMode,
    targetDisplaySize: DisplaySize? = nil,
    isOutputtingToExternalDisplay: Bool
  ) -> Bool {
    preferredBuiltInDesktopMode = mode
    guard !isOutputtingToExternalDisplay else { return false }
    guard isActiveStreamingSession, supportsFullDesktop else { return false }
    return setDesktopMode(mode, display: targetDisplaySize)
  }

  /// Idempotently synchronizes host desktop presentation mode with external display routing and
  /// built-in preference across all plug/connect/reconnect sequences (TLC-verified SM1).
  @discardableResult
  public func syncDesktopModeForExternalDisplay(
    isOutputtingToExternalDisplay: Bool,
    targetDisplaySize: DisplaySize? = nil,
    builtInPreferredMode: DesktopMode? = nil
  ) -> Bool {
    guard isActiveStreamingSession, supportsFullDesktop else { return false }
    let evenDisplay = targetDisplaySize.map(ViewportInputCoordinateMapper.evenPixelSize)
    let desiredMode: DesktopMode = isOutputtingToExternalDisplay
      ? .fullDesktop
      : (builtInPreferredMode ?? preferredBuiltInDesktopMode)
    if desiredMode == .fullDesktop {
      let needsSend = (lastRequestedDesktopMode != .fullDesktop)
        || (evenDisplay != nil && lastRequestedDesktopModeDisplay != evenDisplay)
      guard needsSend else { return false }
      return setDesktopMode(.fullDesktop, display: evenDisplay)
    } else {
      let needsRestore = (lastRequestedDesktopMode == .fullDesktop)
        || (lastRequestedDesktopMode == nil && activeDesktopMode == .fullDesktop)
      guard needsRestore else { return false }
      return setDesktopMode(.singleApp, display: evenDisplay)
    }
  }

  public func setPreferredAudioProfile(_ profile: AudioProfile) {
    preferredAudioProfile = profile
  }

  public func setPreferredAudioDeliveryMode(_ mode: AudioDeliveryMode) {
    preferredAudioDeliveryMode = mode
  }

  public func setPreferredMuteHostAudio(_ muted: Bool) {
    preferredMuteHostAudio = muted
  }

  @discardableResult
  public func setAudioConfig(
    profile: AudioProfile? = nil,
    bitrate: Int? = nil,
    deliveryMode: AudioDeliveryMode? = nil,
    muteHostAudio: Bool? = nil
  ) -> Bool {
    let resolvedProfile = profile ?? preferredAudioProfile
    let resolvedDeliveryMode = deliveryMode ?? preferredAudioDeliveryMode
    let resolvedMuteHostAudio = muteHostAudio ?? preferredMuteHostAudio
    preferredAudioProfile = resolvedProfile
    preferredAudioDeliveryMode = resolvedDeliveryMode
    preferredMuteHostAudio = resolvedMuteHostAudio
    guard isActiveStreamingSession, supportsHighFidelityAudio else { return false }
    hasNegotiatedHighFidelityAudio = true
    sessionLog.notice(
      "[ext] sending setAudioConfig profile=\(resolvedProfile.rawValue) bitrate=\(bitrate ?? -1) mode=\(resolvedDeliveryMode.rawValue) muteMac=\(resolvedMuteHostAudio)"
    )
    sendControl(.setAudioConfig(
      profile: resolvedProfile,
      bitrate: bitrate,
      deliveryMode: resolvedDeliveryMode,
      muteHostAudio: resolvedMuteHostAudio
    ))
    return true
  }

  public func subscribeAuthPrompts() {
    guard isActiveStreamingSession, supportsAuthApproval, !hasSubscribedAuthPrompts else { return }
    hasSubscribedAuthPrompts = true
    sendControl(.subscribeAuthPrompts)
  }

  @discardableResult
  public func respondToAuthPrompt(id: String, approved: Bool, password: String?) -> Bool {
    guard isActiveStreamingSession, supportsAuthApproval, !id.isEmpty else { return false }
    guard controller == .you else {
      emitToast("当前为观察模式，请先接管控制权后再批准", systemImage: "hand.raised")
      return false
    }
    guard !isRespondingToAuthPrompt else { return false }
    isRespondingToAuthPrompt = true
    pendingAuthPromptAction = (id: id, approved: approved)

    let epoch = sessionEpoch
    authPromptRespondTimeoutTask?.cancel()
    authPromptRespondTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(10))
      guard let self, !Task.isCancelled, self.sessionEpoch == epoch else { return }
      if self.isRespondingToAuthPrompt && self.pendingAuthPromptAction?.id == id {
        self.isRespondingToAuthPrompt = false
        self.pendingAuthPromptAction = nil
        self.authPromptRespondTimeoutTask = nil
        self.latestAuthPromptOutcome = AuthPromptOutcomeEvent(
          promptID: id,
          ok: false,
          reason: "Timed out waiting for host authPromptResult.",
          localizedReason: "等待 Mac 端返回审批结果超时，请在 Mac 上查看弹窗状态。",
          wasApproval: approved
        )
      }
    }

    sessionLog.notice("[ext] sending authPromptRespond id=\(id, privacy: .public) approved=\(approved) hasPassword=\(password != nil)")
    sendControl(.authPromptRespond(id: id, approved: approved, password: password))
    return true
  }

  @discardableResult
  public func restartManagedService(_ service: ManagedServiceKind) -> Bool {
    guard isActiveStreamingSession, supportsProcessRecovery else { return false }
    guard controller == .you else {
      emitToast("当前为观察模式，请先接管控制权", systemImage: "hand.raised")
      return false
    }
    guard restartingManagedService == nil else { return false }
    restartingManagedService = service

    let epoch = sessionEpoch
    managedServiceRestartTimeoutTask?.cancel()
    managedServiceRestartTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(12))
      guard let self, !Task.isCancelled, self.sessionEpoch == epoch else { return }
      if self.restartingManagedService == service {
        self.restartingManagedService = nil
        self.managedServiceRestartTimeoutTask = nil
        let msg = service == .orca ? "重启 Mac 上 Orca 超时，请检查状态。" : "重启 Mac 宿主响应超时。"
        self.latestManagedServiceRestartEvent = ManagedServiceRestartEvent(
          service: service,
          ok: false,
          message: nil,
          localizedMessage: msg
        )
        self.emitToast(msg, systemImage: "exclamationmark.triangle")
      }
    }

    sessionLog.notice("[ext] sending restartManagedService service=\(service.rawValue)")
    sendControl(.restartManagedService(service: service))
    return true
  }

  private nonisolated static func normalizedUprightImage(_ image: UIImage) -> UIImage {
    guard image.imageOrientation != .up else { return image }
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
    return renderer.image { _ in
      image.draw(in: CGRect(origin: .zero, size: image.size))
    }
  }

  private nonisolated static func detectedClipboardImageMime(_ data: Data) -> String? {
    if hasValidImageMagic(data, mime: "image/png") { return "image/png" }
    if hasValidImageMagic(data, mime: "image/jpeg") { return "image/jpeg" }
    return nil
  }

  private nonisolated static func hasValidImageMagic(_ data: Data, mime: String) -> Bool {
    let bytes = [UInt8](data.prefix(8))
    switch mime {
    case "image/png":
      return bytes == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    case "image/jpeg":
      return bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF
    default:
      return false
    }
  }

  private nonisolated static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  public func takeControl() {
    sendControl(.takeControl)
  }

  public func fetchPreview() {
    sendControl(.fetchPreview)
  }

  /// Interrupts any in-flight dial, pairing, or active streaming session immediately and resets to `.idle`.
  public func cancel() {
    disconnect()
  }

  public func disconnect() {
    sessionLog.notice("disconnect requested route=\(self.routeSource?.rawValue ?? "none", privacy: .public) hadConnection=\(self.connection != nil) epoch=\(self.sessionEpoch)")
    telemetry.writeJSONSnapshot()
    stopNetworkPathMonitor()
    autoReconnect = false
    isAutoReconnecting = false
    awaitingHostSelfRestartReconnect = false
    hostSelfRestartFallbackTask?.cancel()
    hostSelfRestartFallbackTask = nil
    reconnectDialTarget = nil
    recoveryState.finish()
    sessionEpoch &+= 1
    dialGeneration &+= 1
    currentUserConnectionEpoch = 0
    hasRenderedFirstSampleInCurrentConnection = false
    connectTask?.cancel()
    connectTask = nil
    reconnectTask?.cancel()
    reconnectTask = nil
    tearDownConnectionOnly(preservingReconnectBridge: false)
    hostQualitySettings = .default
    adaptiveQualityController.isEnabled = true
    resetSessionRuntimeState()
    state = .idle
  }

  // MARK: - Connection & Receive Loop

  private func collectDirectCandidates(
    passed endpoints: [HostEndpoint],
    expectedHostKey: String?
  ) -> [HostEndpoint] {
    var gathered = endpoints
    if let expectedHostKey, !expectedHostKey.isEmpty {
      if let bonjourMatches = bonjourBrowser?.hosts.filter({ $0.hostKey == expectedHostKey }) {
        for match in bonjourMatches {
          gathered.append(HostEndpoint(host: match.hostAddress, port: match.port))
        }
      }
      if let saved = trustedStore.host(forKey: expectedHostKey) {
        gathered.append(contentsOf: saved.addresses)
      }
      if let cfAddresses = cloudflareService?.addresses(forKey: expectedHostKey) {
        gathered.append(contentsOf: cfAddresses)
      }
    }
    let savedHostName = expectedHostKey.flatMap { trustedStore.host(forKey: $0)?.name }
    if let matchingTailnetIP = tailnetService?.matchingPeerIP(
      for: gathered,
      hostName: pendingCustomName ?? savedHostName
    ) {
      gathered.append(HostEndpoint(host: matchingTailnetIP, port: Relay.defaultPort))
    }
    if let cachedPeerIP = tailnetService?.cachedPeerIP(forHostKey: expectedHostKey) {
      gathered.append(HostEndpoint(host: cachedPeerIP, port: Relay.defaultPort))
    }
    return ConnectionAddressClassifier.deduplicateEndpoints(gathered)
  }

  private func dialEndpoints(
    _ endpoints: [HostEndpoint],
    expectedHostKey: String?,
    epoch: UInt64,
    dialGeneration dialGen: UInt64
  ) async {
    await tailnetService?.waitUntilInitialized()
    tailnetService?.refreshSystemStatus()
    if Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration { return }

    let dialClockStart = ContinuousClock.now
    let dialWallStart = Date()
    let trimmedExpectedKey = expectedHostKey?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedExpectedKey = (trimmedExpectedKey?.isEmpty == false) ? trimmedExpectedKey : nil

    let directCandidates = collectDirectCandidates(passed: endpoints, expectedHostKey: resolvedExpectedKey)
    let systemTunnelSummary = tailnetService?.systemTunnelSummary ?? .empty
    let systemTailscaleActive = tailnetService?.isSystemTailscaleActive == true
    let embeddedTailnet = tailnetService?.activeEmbeddedTailnet
    let embeddedPreferredDerpID = tailnetService?.embeddedPreferredDerpID
    let hasEmbeddedTailnet = embeddedTailnet != nil
    let hasCloudflare = (cloudflareService?.isSignedIn == true) && resolvedExpectedKey != nil
    let hasStage2Fallback = hasEmbeddedTailnet || hasCloudflare

    let savedHostName = resolvedExpectedKey.flatMap { trustedStore.host(forKey: $0)?.name }
    let matchingTailnetIP = tailnetService?.matchingPeerIP(
      for: directCandidates,
      hostName: pendingCustomName ?? savedHostName
    )
    let cachedEmbeddedIP = tailnetService?.cachedPeerIP(forHostKey: resolvedExpectedKey)

    let transportRef = transport
    let identityRef = identity
    var stage1Candidates: [ConnectionRaceCandidate] = []

    // Always include configured 100.x / fd7a: / *.ts.net endpoints as system direct candidates regardless of
    // whether embedded Tailnet is on/off or whether getifaddrs detects 100.x (e.g. Surge uses 198.18.0.0/15 TUN).
    for endpoint in directCandidates {
      let category = ConnectionAddressClassifier.classify(endpoint.host)
      let origin: ConnectionDialOrigin = (category == .tailscale) ? .systemTailscale : .direct
      stage1Candidates.append(
        ConnectionRaceCandidate(
          endpoint: endpoint,
          origin: origin,
          category: category
        ) {
          try await transportRef.connect(
            identity: identityRef,
            host: endpoint.host,
            port: endpoint.port,
            hostKey: resolvedExpectedKey
          )
        }
      )
    }

    // When the embedded Tailnet node is running, also add one embedded P2P direct (`allowDerp: false`) candidate
    // delayed behind the 150ms system-Tailscale head start so Surge / system Tailscale wins whenever available.
    if let node = embeddedTailnet, let hostKey = resolvedExpectedKey {
      let preferredEmbeddedIP = cachedEmbeddedIP ?? matchingTailnetIP
      let targetEndpoint = HostEndpoint(host: preferredEmbeddedIP ?? "内置 Tailnet", port: Relay.defaultPort)
      stage1Candidates.append(
        ConnectionRaceCandidate(
          endpoint: targetEndpoint,
          origin: .embeddedTailnet,
          category: .tailscale
        ) {
          guard let conn = try await node.dial(
            identity: identityRef,
            hostKey: hostKey,
            ip: preferredEmbeddedIP,
            allowDerp: false
          ) else {
            throw TransportError.unreachable
          }
          return conn
        }
      )
    }

    var allRaceAttempts: [ConnectionRaceAttemptRecord] = []
    var lastError: Error?
    let hasLAN = stage1Candidates.contains { $0.isLAN }
    let hasTS = stage1Candidates.contains { $0.category == .tailscale }
    let hasSystemTS = stage1Candidates.contains { $0.origin == .systemTailscale }
    let candidateSummary = stage1Candidates
      .map { "\($0.endpoint.displayString)[\($0.origin.rawValue)]" }
      .joined(separator: ",")
    sessionLog.notice(
      "dialEndpoints start candidates=\(candidateSummary, privacy: .public) lanHeadStartMs=\(hasLAN ? 50 : 0) sysTSHeadStartMs=\(hasSystemTS ? 150 : 0) tunnel=\(systemTunnelSummary.mode.rawValue, privacy: .public) embeddedTS=\(hasEmbeddedTailnet) preferredDerp=\(embeddedPreferredDerpID ?? 0) cf=\(hasCloudflare)"
    )

    // Stage 1: Parallel trusted-handshake racing across all direct candidates (50ms LAN + 150ms system-TS head starts).
    if !stage1Candidates.isEmpty {
      let perAttemptTimeout: Duration? = hasStage2Fallback
        ? .seconds(4.0)
        : (stage1Candidates.count > 1 ? .seconds(5.0) : nil)

      if stage1Candidates.count > 1 {
        dialPhase = .racingDirect(
          candidateCount: stage1Candidates.count,
          hasLAN: hasLAN,
          hasTailscale: hasTS
        )
        currentDialingEndpoint = stage1Candidates.first(where: \.isLAN)?.endpoint
          ?? stage1Candidates.first(where: { $0.origin == .systemTailscale })?.endpoint
          ?? stage1Candidates.first?.endpoint
        updateDialingState(target: "正在并行连接（\(stage1Candidates.count) 路）…")
      } else {
        let single = stage1Candidates[0]
        dialPhase = .dialingSingleDirect(endpoint: single.endpoint)
        currentDialingEndpoint = single.endpoint
        updateDialingState(target: single.endpoint.displayString)
      }

      let stage1Recorder = ConnectionRaceRecorder(stage: "Stage 1")
      do {
        let winner = try await ConnectionRacer.race(
          candidates: stage1Candidates,
          expectedHostKey: resolvedExpectedKey,
          lanHeadStart: ConnectionRacer.lanHeadStartDuration,
          systemTailscaleHeadStart: ConnectionRacer.systemTailscaleHeadStartDuration,
          perAttemptTimeout: perAttemptTimeout,
          greetingTimeout: .seconds(4.0),
          recorder: stage1Recorder
        )
        allRaceAttempts.append(contentsOf: stage1Recorder.snapshot())
        if Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration {
          winner.connection.close()
          return
        }
        let winnerID = allRaceAttempts.first(where: {
          if case .won = $0.outcome { return true }
          return false
        })?.id
        lastConnectionRaceReport = ConnectionRaceReport(
          startedAt: dialWallStart,
          totalElapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - dialClockStart),
          winnerID: winnerID,
          attempts: allRaceAttempts,
          systemTunnelMode: systemTunnelSummary.mode,
          embeddedPreferredDerpID: embeddedPreferredDerpID
        )
        let resolvedEndpoint = Self.resolveEndpointAfterHandshake(
          candidateEndpoint: winner.endpoint,
          connection: winner.connection,
          fallbackHostLabel: "Tailscale"
        )
        attachConnection(
          winner.connection,
          endpoint: resolvedEndpoint,
          origin: winner.origin,
          epoch: epoch,
          dialGeneration: dialGen,
          initialGreeting: winner.initialGreeting,
          initialBottle: winner.bottleMessage,
          handshakeDurationMs: winner.elapsedMs
        )
        return
      } catch {
        allRaceAttempts.append(contentsOf: stage1Recorder.snapshot())
        if error is CancellationError || Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration {
          return
        }
        if case TrustedHandshakeError.authenticationFailed(let reason, let matchedExpected) = error,
           matchedExpected || !hasStage2Fallback
        {
          lastConnectionRaceReport = ConnectionRaceReport(
            startedAt: dialWallStart,
            totalElapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - dialClockStart),
            winnerID: nil,
            attempts: allRaceAttempts,
            systemTunnelMode: systemTunnelSummary.mode,
            embeddedPreferredDerpID: embeddedPreferredDerpID
          )
          autoReconnect = false
          isAutoReconnecting = false
          reconnectDialTarget = nil
          dialPhase = .idle
          state = .failed(message: describeAuthFailure(reason))
          return
        }
        lastError = error
        sessionLog.notice("Stage1 race failed error=\(error.localizedDescription, privacy: .public)")
      }
    }

    if Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration { return }

    // Stage 2a: Embedded Tailnet DERP relay + parallel Disco upgrade.
    if let node = embeddedTailnet, let hostKey = resolvedExpectedKey {
      let preferredEmbeddedIP = cachedEmbeddedIP ?? matchingTailnetIP
      let targetEndpoint = preferredEmbeddedIP.map { HostEndpoint(host: $0, port: Relay.defaultPort) }
      let stage2aEndpointLabel = (targetEndpoint ?? HostEndpoint(host: "Tailscale DERP", port: Relay.defaultPort)).displayString
      let stage2aAttemptID = UUID()
      let stage2aStartedAt = ContinuousClock.now
      dialPhase = .dialingTailnetRelay
      currentDialingEndpoint = targetEndpoint
      updateDialingState(target: "Tailscale 中继")
      sessionLog.notice("Stage2a embeddedDERP dial target=\(preferredEmbeddedIP ?? "byHostKey", privacy: .public)")
      do {
        if let conn = try await node.dial(
          identity: identity,
          hostKey: hostKey,
          ip: preferredEmbeddedIP,
          allowDerp: true
        ) {
          if Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration {
            conn.close()
            return
          }
          let handshake = try await ConnectionRacer.completeTrustedHandshake(
            connection: conn,
            endpoint: targetEndpoint ?? HostEndpoint(host: "Tailscale DERP", port: Relay.defaultPort),
            origin: .embeddedTailnet,
            expectedHostKey: resolvedExpectedKey,
            timeout: .seconds(8.0),
            startedAt: stage2aStartedAt
          )
          if Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration {
            handshake.connection.close()
            return
          }
          allRaceAttempts.append(
            ConnectionRaceAttemptRecord(
              id: stage2aAttemptID,
              stage: "Stage 2a",
              endpoint: stage2aEndpointLabel,
              origin: .embeddedTailnet,
              category: .tailscale,
              outcome: .won(
                carrier: handshake.connection.carrier(),
                pathKind: handshake.connection.pathKind(),
                peerIP: handshake.connection.peerIp()
              ),
              elapsedMs: handshake.elapsedMs,
              headStartDelayMs: 0
            )
          )
          lastConnectionRaceReport = ConnectionRaceReport(
            startedAt: dialWallStart,
            totalElapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - dialClockStart),
            winnerID: stage2aAttemptID,
            attempts: allRaceAttempts,
            systemTunnelMode: systemTunnelSummary.mode,
            embeddedPreferredDerpID: embeddedPreferredDerpID
          )
          let resolvedEndpoint = Self.resolveEndpointAfterHandshake(
            candidateEndpoint: handshake.endpoint,
            connection: handshake.connection,
            fallbackHostLabel: "Tailscale DERP"
          )
          attachConnection(
            handshake.connection,
            endpoint: resolvedEndpoint,
            origin: .embeddedTailnet,
            epoch: epoch,
            dialGeneration: dialGen,
            initialGreeting: handshake.initialGreeting,
            initialBottle: handshake.bottleMessage,
            handshakeDurationMs: handshake.elapsedMs
          )
          return
        } else {
          allRaceAttempts.append(
            ConnectionRaceAttemptRecord(
              id: stage2aAttemptID,
              stage: "Stage 2a",
              endpoint: stage2aEndpointLabel,
              origin: .embeddedTailnet,
              category: .tailscale,
              outcome: .failed(reason: TransportError.unreachable.localizedDescription),
              elapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - stage2aStartedAt),
              headStartDelayMs: 0
            )
          )
        }
      } catch {
        if error is CancellationError || Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration {
          return
        }
        allRaceAttempts.append(
          ConnectionRaceAttemptRecord(
            id: stage2aAttemptID,
            stage: "Stage 2a",
            endpoint: stage2aEndpointLabel,
            origin: .embeddedTailnet,
            category: .tailscale,
            outcome: .failed(reason: error.localizedDescription),
            elapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - stage2aStartedAt),
            headStartDelayMs: 0
          )
        )
        lastError = error
        sessionLog.notice("Stage2a embeddedDERP failed error=\(error.localizedDescription, privacy: .public)")
      }
    }

    if Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration { return }

    // Stage 2b: Cloudflare D1 mailbox + ICE P2P hole-punching / Realtime TURN over TLS relay.
    if hasCloudflare, let hostKey = resolvedExpectedKey {
      let cfPlaceholder = HostEndpoint(host: "Cloudflare", port: Relay.defaultPort)
      let stage2bAttemptID = UUID()
      let stage2bStartedAt = ContinuousClock.now
      dialPhase = .dialingCloudflare
      currentDialingEndpoint = cfPlaceholder
      updateDialingState(target: "Cloudflare 中继")
      sessionLog.notice("Stage2b cloudflare dial hostPrefix=\(String(hostKey.prefix(8)), privacy: .public)")
      do {
        if let conn = try await cloudflareService?.dial(identity: identity, hostKey: hostKey) {
          if Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration {
            conn.close()
            return
          }
          let handshake = try await ConnectionRacer.completeTrustedHandshake(
            connection: conn,
            endpoint: cfPlaceholder,
            origin: .cloudflare,
            expectedHostKey: resolvedExpectedKey,
            timeout: .seconds(8.0),
            startedAt: stage2bStartedAt
          )
          if Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration {
            handshake.connection.close()
            return
          }
          allRaceAttempts.append(
            ConnectionRaceAttemptRecord(
              id: stage2bAttemptID,
              stage: "Stage 2b",
              endpoint: cfPlaceholder.displayString,
              origin: .cloudflare,
              category: .internet,
              outcome: .won(
                carrier: handshake.connection.carrier(),
                pathKind: handshake.connection.pathKind(),
                peerIP: handshake.connection.peerIp()
              ),
              elapsedMs: handshake.elapsedMs,
              headStartDelayMs: 0
            )
          )
          lastConnectionRaceReport = ConnectionRaceReport(
            startedAt: dialWallStart,
            totalElapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - dialClockStart),
            winnerID: stage2bAttemptID,
            attempts: allRaceAttempts,
            systemTunnelMode: systemTunnelSummary.mode,
            embeddedPreferredDerpID: embeddedPreferredDerpID
          )
          let resolvedEndpoint = Self.resolveEndpointAfterHandshake(
            candidateEndpoint: cfPlaceholder,
            connection: handshake.connection,
            fallbackHostLabel: "Cloudflare"
          )
          attachConnection(
            handshake.connection,
            endpoint: resolvedEndpoint,
            origin: .cloudflare,
            epoch: epoch,
            dialGeneration: dialGen,
            initialGreeting: handshake.initialGreeting,
            initialBottle: handshake.bottleMessage,
            handshakeDurationMs: handshake.elapsedMs
          )
          return
        } else {
          allRaceAttempts.append(
            ConnectionRaceAttemptRecord(
              id: stage2bAttemptID,
              stage: "Stage 2b",
              endpoint: cfPlaceholder.displayString,
              origin: .cloudflare,
              category: .internet,
              outcome: .failed(reason: TransportError.unreachable.localizedDescription),
              elapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - stage2bStartedAt),
              headStartDelayMs: 0
            )
          )
        }
      } catch {
        if error is CancellationError || Task.isCancelled || epoch != sessionEpoch || dialGen != dialGeneration {
          return
        }
        allRaceAttempts.append(
          ConnectionRaceAttemptRecord(
            id: stage2bAttemptID,
            stage: "Stage 2b",
            endpoint: cfPlaceholder.displayString,
            origin: .cloudflare,
            category: .internet,
            outcome: .failed(reason: error.localizedDescription),
            elapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - stage2bStartedAt),
            headStartDelayMs: 0
          )
        )
        lastError = error
        sessionLog.notice("Stage2b cloudflare failed error=\(error.localizedDescription, privacy: .public)")
      }
    }

    guard !Task.isCancelled, epoch == sessionEpoch, dialGen == dialGeneration else { return }
    lastConnectionRaceReport = ConnectionRaceReport(
      startedAt: dialWallStart,
      totalElapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - dialClockStart),
      winnerID: nil,
      attempts: allRaceAttempts,
      systemTunnelMode: systemTunnelSummary.mode,
      embeddedPreferredDerpID: embeddedPreferredDerpID
    )
    if let handshakeError = lastError as? TrustedHandshakeError,
       case .authenticationFailed(let reason, _) = handshakeError
    {
      autoReconnect = false
      isAutoReconnecting = false
      reconnectDialTarget = nil
      dialPhase = .idle
      state = .failed(message: describeAuthFailure(reason))
      return
    }
    var detail = describeConnectionError(lastError)
    if !stage1Candidates.isEmpty,
       stage1Candidates.allSatisfy({ $0.origin == .systemTailscale }),
       !hasStage2Fallback,
       !systemTailscaleActive,
       Self.isTailscaleReachabilityFailure(lastError)
    {
      detail = "无法通过系统网络直连 Tailscale（\(detail)）。请确认系统 Tailscale 或 Surge 等代理 VPN 已开启，或在「设置 → 互联」登录内置 Tailscale。"
    }
    if wasAdmitted && autoReconnect {
      scheduleReconnect(reason: detail, epoch: epoch)
    } else {
      isAutoReconnecting = false
      reconnectDialTarget = nil
      dialPhase = .idle
      state = .failed(message: detail)
    }
  }

  private static func isTailscaleReachabilityFailure(_ error: Error?) -> Bool {
    guard let error else { return true }
    if error is TrustedHandshakeError {
      if case .timedOut = error as? TrustedHandshakeError { return true }
      return false
    }
    if let transport = error as? TransportError {
      switch transport {
      case .dead, .unreachable, .network: return true
      case .protocolViolation, .closed, .identity: return false
      }
    }
    return true
  }

  private static func resolveEndpointAfterHandshake(
    candidateEndpoint: HostEndpoint,
    connection: any PinnaceConnectionProtocol,
    fallbackHostLabel: String
  ) -> HostEndpoint {
    guard ConnectionAddressClassifier.isPlaceholderHost(candidateEndpoint.host) else {
      return candidateEndpoint
    }
    let resolvedPeer = ConnectionAddressClassifier.normalizeHost(connection.peerIp())
    if !resolvedPeer.isEmpty && !ConnectionAddressClassifier.isPlaceholderHost(resolvedPeer) {
      return HostEndpoint(host: resolvedPeer, port: Relay.defaultPort)
    }
    return HostEndpoint(host: fallbackHostLabel, port: Relay.defaultPort)
  }

  private static func resolveRouteSource(
    origin: ConnectionDialOrigin,
    pathKind: TransportPathKind,
    peerIP: String?,
    endpointHost: String?
  ) -> ActiveRouteSource {
    switch origin {
    case .systemTailscale:
      return .systemTailscale
    case .embeddedTailnet:
      return pathKind.isRelay ? .embeddedTailnetRelay : .embeddedTailnetDirect
    case .cloudflare:
      return pathKind.isRelay ? .cloudflareRelay : .cloudflareP2P
    case .direct:
      let candidate = [peerIP, endpointHost]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first(where: { !$0.isEmpty && !ConnectionAddressClassifier.isPlaceholderHost($0) }) ?? ""
      switch ConnectionAddressClassifier.classify(candidate) {
      case .lan: return .lan
      case .tailscale: return .systemTailscale
      case .internet: return pathKind == .lan ? .lan : .internet
      }
    }
  }

  private func attachConnection(
    _ conn: any PinnaceConnectionProtocol,
    endpoint: HostEndpoint,
    origin: ConnectionDialOrigin,
    epoch: UInt64,
    dialGeneration dialGen: UInt64,
    initialGreeting: ControlResponse? = nil,
    initialBottle: String? = nil,
    handshakeDurationMs: Int? = nil
  ) {
    guard !Task.isCancelled, epoch == sessionEpoch, dialGen == dialGeneration else {
      conn.close()
      return
    }
    if connection != nil || receiveTask != nil {
      tearDownConnectionOnly(preservingReconnectBridge: isAutoReconnecting)
    }
    transportEpoch &+= 1
    let txEpoch = transportEpoch

    let attached = sender.attach(connection: conn, epoch: txEpoch) { [weak self] sendError in
      Task { @MainActor [weak self] in
        self?.handleTransportEnded(error: sendError, epoch: epoch, transportEpoch: txEpoch)
      }
    }
    guard attached,
          !Task.isCancelled,
          epoch == sessionEpoch,
          dialGen == dialGeneration,
          txEpoch == transportEpoch
    else {
      if attached {
        sender.detach(maxEpoch: txEpoch)
      }
      conn.close()
      return
    }

    connection = conn
    currentDialOrigin = origin
    activeEndpoint = endpoint
    currentDialingEndpoint = endpoint
    let resolvedPeer = conn.peerIp().trimmingCharacters(in: .whitespacesAndNewlines)
    activePeerIP = resolvedPeer.isEmpty ? nil : resolvedPeer
    activeHostKey = conn.peerKey()
    hydrateCachedLauncherIfAvailable(for: activeHostKey)
    lastHandshakeDurationMs = handshakeDurationMs
    if let initialBottle {
      bottleMessage = initialBottle
    }
    let currentCarrier = conn.carrier()
    let currentCarrierLabel = currentCarrier.displayName
    let currentRtt = conn.rttMs()
    let currentPathKind = conn.pathKind()
    let sameUser = conn.isSameTailnetUser()
    carrier = currentCarrier
    rttMs = currentRtt
    streamQualityMonitor.seedInitialRTTIfNeeded(currentRtt)
    pathKind = currentPathKind
    isSameTailnetUser = sameUser
    let resolvedRoute = Self.resolveRouteSource(
      origin: origin,
      pathKind: currentPathKind,
      peerIP: activePeerIP,
      endpointHost: endpoint.host
    )
    routeSource = resolvedRoute
    dialPhase = .connected(routeSource: resolvedRoute, address: resolvedCompactWinningAddressDisplay)
    telemetry.markTransportConnected(carrier: currentCarrierLabel, rttMs: currentRtt)
    sessionLog.notice(
      "Transport connected carrier=\(currentCarrierLabel, privacy: .public) pathKind=\(currentPathKind.rawValue, privacy: .public) origin=\(origin.rawValue, privacy: .public) route=\(resolvedRoute.rawValue, privacy: .public) endpoint=\(endpoint.displayString, privacy: .public) peerIP=\(self.activePeerIP ?? "", privacy: .public) rttMs=\(currentRtt) handshakeMs=\(handshakeDurationMs ?? -1)"
    )
    metrics.reset()

    inboundContinuation?.finish()
    controlTask?.cancel()
    let (inboundStream, inboundContinuation) = AsyncStream.makeStream(of: InboundSessionEvent.self)
    self.inboundContinuation = inboundContinuation
    self.controlTask = Task { @MainActor [weak self] in
      for await event in inboundStream {
        if Task.isCancelled { break }
        guard let self,
              self.sessionEpoch == epoch,
              self.transportEpoch == txEpoch
        else { break }
        switch event {
        case .control(let response):
          self.handleControlResponse(response, epoch: epoch)
        case .bottle(let text):
          self.handleBottleMessage(text, epoch: epoch)
        case .clipboardImageBlob(let id, let data):
          self.handleInboundBlob(.clipboardImage(id: id, data: data), epoch: epoch)
        case .fileChunkBlob(let transferID, let chunkIndex, let data):
          self.handleInboundBlob(.fileChunk(transferID: transferID, chunkIndex: chunkIndex, data: data), epoch: epoch)
        }
      }
    }
    if let initialGreeting {
      if case .hello = initialGreeting {
        telemetry.markHelloReceived()
      }
      inboundContinuation.yield(.control(initialGreeting))
    }

    let sinkBox = videoSinkBox
    let audioBox = audioSinkBox
    let videoClockRef = videoClockBox
    let metricsRef = metrics
    let telemetryRef = telemetry
    let qualityCollector = streamQualityMonitor.collector
    let iconCacheRef = iconCache
    let trustedStoreRef = trustedStore
    let iconBatcherRef = iconRelayBatcher
    let hostKeySnapshot = conn.peerKey()

    receiveTask = Task.detached(priority: .high) { [weak self] in
      var currentCodec: VideoCodec = .hevc
      var localPacketCounter = 0
      var initialKeyframeDecodeAttempts = 0

      while !Task.isCancelled {
        do {
          let frame = try await conn.recv()
          guard !Task.isCancelled else { break }
          switch frame.channel {
          case .video:
            if let packet = try? VideoPacket(frame.payload) {
              let currentRtt = conn.rttMs()
              let packetArrivalUs = ReceiverMetrics.monotonicNowUs()
              videoClockRef.updateVideo(
                sentAtUs: packet.sentAt,
                arrivalLocalUs: packetArrivalUs,
                pipelineWaitUs: 12_000,
                rttMs: currentRtt
              )
              metricsRef.recordVideoPacket(
                sentAtUs: packet.sentAt,
                payloadByteCount: frame.payload.count,
                tookUs: frame.tookUs,
                nowUs: packetArrivalUs
              )
              telemetryRef.recordPacketReceived(bytes: frame.payload.count, rttMs: currentRtt)
              qualityCollector.recordPacketArrival(
                bytes: frame.payload.count,
                sentAtUs: packet.sentAt,
                rttMs: currentRtt
              )
              if localPacketCounter == 0 {
                sessionLog.notice("First video packet arrived: seq=\(packet.sequence) keyframe=\(packet.keyframe) bytes=\(frame.payload.count) hasSink=\(sinkBox.getSink() != nil)")
              }
              sinkBox.deliver(packet, codec: currentCodec)
              if packet.keyframe, initialKeyframeDecodeAttempts < 8 {
                initialKeyframeDecodeAttempts += 1
                let codecSnapshot = currentCodec
                let packetBytes = frame.payload.count
                Task.detached(priority: .userInitiated) { [weak self] in
                  let alreadyHasWindowFrame = await MainActor.run { [weak self] in
                    self?.decodedWindowFrameReady ?? true
                  }
                  guard !alreadyHasWindowFrame,
                        let decoded = VideoKeyframeImageDecoder.decodeUIImage(packet: packet, codec: codecSnapshot)
                  else {
                    return
                  }
                  await MainActor.run { [weak self] in
                    guard let self, self.sessionEpoch == epoch, self.transportEpoch == txEpoch else { return }
                    self.initialVideoFrameImage = decoded
                    // Empty wallpaperless virtual display keyframes are ~1.5 KB; a real window keyframe is > 4 KB (or showsWindow is already true).
                    if self.showsWindow || packetBytes > 4_000 {
                      self.decodedWindowFrameReady = true
                    }
                  }
                }
              }
              localPacketCounter += 1
              if localPacketCounter == 1 || localPacketCounter % 15 == 0 {
                let countSnapshot = localPacketCounter
                Task { @MainActor [weak self] in
                  guard let self, self.sessionEpoch == epoch, self.transportEpoch == txEpoch else { return }
                  self.receivedVideoFrames = countSnapshot
                  self.rttMs = currentRtt
                  if countSnapshot == 1 {
                    self.scheduleDeferredLauncherFetch(epoch: epoch)
                  }
                }
              }
            }

          case .control:
            let response = try ControlResponse.decode(frame.payload)
            switch response {
            case .hello:
              telemetryRef.markHelloReceived()
            case .sessionReady(_, let negotiatedCodec, _):
              currentCodec = negotiatedCodec
              telemetryRef.markSessionReady(
                codec: negotiatedCodec == .hevc ? "hevc" : "h264",
                carrier: currentCarrierLabel
              )
            case .controller:
              telemetryRef.markControllerReceived()
            case .quality:
              telemetryRef.markQualityReceived()
            default:
              break
            }
            inboundContinuation.yield(.control(response))

          case .blob:
            if let blob = try? Blob(frame.payload) {
              switch blob {
              case .appIcon(let path, let png):
                iconCacheRef.storePNG(png, forPath: path, hostKey: hostKeySnapshot)
                switch iconBatcherRef.enqueue(path: path, png: png) {
                case .flushNow:
                  Task { @MainActor [weak self] in
                    self?.flushPendingIcons(epoch: epoch)
                  }
                case .scheduleTrailing:
                  Task.detached(priority: .utility) { [weak self] in
                    try? await Task.sleep(for: .milliseconds(120))
                    await MainActor.run { [weak self] in
                      self?.flushPendingIcons(epoch: epoch)
                    }
                  }
                case .none:
                  break
                }
              case .windowThumbnail(let id, let jpeg):
                iconCacheRef.storeWindowThumbnail(jpeg, for: id, hostKey: hostKeySnapshot) { [weak self] in
                  Task { @MainActor [weak self] in
                    self?.scheduleThumbnailRevisionBump(epoch: epoch)
                  }
                }
                Task { @MainActor [weak self] in
                  guard let self, self.sessionEpoch == epoch, self.transportEpoch == txEpoch else { return }
                  if let currentWindows = self.launcher?.windows,
                     !currentWindows.contains(where: { $0.id == id })
                  {
                    return
                  }
                  self.windowThumbnails[id] = jpeg
                }
              case .preview(let jpeg):
                if !hostKeySnapshot.isEmpty {
                  Task.detached(priority: .utility) {
                    trustedStoreRef.savePreview(jpeg, for: hostKeySnapshot)
                  }
                }
              case .touchBarPreview:
                break
              case .clipboardImage(let id, let data):
                inboundContinuation.yield(.clipboardImageBlob(id: id, data: data))
              case .fileChunk(let transferID, let chunkIndex, let data):
                inboundContinuation.yield(.fileChunkBlob(transferID: transferID, chunkIndex: chunkIndex, data: data))
              }
            }

          case .bottle:
            let text = String(data: frame.payload, encoding: .utf8)
            inboundContinuation.yield(.bottle(text))

          case .audio:
            guard !Task.isCancelled else { break }
            audioBox.deliver(frame.payload)

          case .pong, .ping, .input, .report, .videoPart:
            break
          }
        } catch {
          inboundContinuation.finish()
          await MainActor.run { [weak self] in
            self?.handleTransportEnded(error: error, epoch: epoch, transportEpoch: txEpoch)
          }
          break
        }
      }
    }
  }

  private func handleControlResponse(_ response: ControlResponse, epoch: UInt64) {
    guard epoch == sessionEpoch else { return }

    switch response {
    case .pairingRequired:
      let peer = activeHostKey ?? ""
      let name = pendingCustomName ?? activeEndpoint?.host ?? "Mac"
      state = .verifyingCode(hostKey: peer, hostName: name)
      let client = ClientInfo(name: clientDeviceName, kind: clientDeviceKind)
      sendControl(.requestCode(client: client))

    case .enterCode:
      let peer = activeHostKey ?? ""
      let name = pendingCustomName ?? activeEndpoint?.host ?? "Mac"
      state = .awaitingCodeEntry(hostKey: peer, hostName: name, error: nil)

    case .passkeyCommit, .passkeyReveal:
      handlePasskeyStep(response)

    case .codeRejected(let reason):
      handlePasskeyStep(response)
      if passkeyExchange == nil, case .verifyingCode(let key, let name) = state {
        state = .awaitingCodeEntry(hostKey: key, hostName: name, error: describeCodeRejection(reason))
      }

    case .passwordRequired(let user):
      passkeyExchange = nil
      pendingPasswordUser = user
      let peer = activeHostKey ?? ""
      state = .awaitingPassword(user: user, hostKey: peer, hostName: user.computerName, error: nil)

    case .passwordRejected:
      pendingAuthPassword = nil
      pendingSaveAuthPassword = false
      if let user = pendingPasswordUser {
        let peer = activeHostKey ?? ""
        state = .awaitingPassword(
          user: user,
          hostKey: peer,
          hostName: user.computerName,
          error: "登录密码不正确，请重试。"
        )
      }

    case .authenticationFailed(let reason):
      pendingAuthPassword = nil
      pendingSaveAuthPassword = false
      passkeyExchange = nil
      autoReconnect = false
      isAutoReconnecting = false
      reconnectDialTarget = nil
      recoveryState.finish()
      let msg = describeAuthFailure(reason)
      tearDownConnectionOnly(preservingReconnectBridge: wasAdmitted)
      state = .failed(message: msg)

    case .hello(let info):
      wasAdmitted = true
      reconnectAttempt = 0
      hostInfo = info
      hostFeatures = Set(info.features)
      hasReceivedHostFeaturesExtension = false
      lockedUser = info.locked
      if let pwd = pendingAuthPassword,
         !pwd.isEmpty,
         let hostKey = activeHostKey,
         !hostKey.isEmpty
      {
        passwordStore.setBiometricUnlockEnabled(pendingSaveAuthPassword, for: hostKey)
        if pendingSaveAuthPassword {
          do {
            let backend = try passwordStore.savePassword(pwd, for: hostKey)
            sessionLog.notice("Saved pairing password for biometric unlock backend=\(backend.displayName, privacy: .public)")
          } catch {
            sessionLog.error("Failed to save pairing password: \(error.localizedDescription, privacy: .public)")
          }
        }
      }
      pendingAuthPassword = nil
      pendingSaveAuthPassword = false
      if cachedIconsHostKey != activeHostKey {
        appIcons = [:]
        windowThumbnails = [:]
        iconCache.clearWindowThumbnails()
        cachedIconsHostKey = activeHostKey
      }
      telemetry.markHelloReceived()
      sessionLog.notice("hello received host=\(info.computerName, privacy: .public) locked=\(info.locked != nil)")
      persistTrustedHost(info)
      sendExtensionCapabilityProbe()
      beginSession(info: info)

    case .sessionReady(let display, let negotiatedVideo, _):
      connection?.enterSession()
      lastRequestedDesktopMode = nil
      lastRequestedDesktopModeDisplay = nil
      hasNegotiatedHighFidelityAudio = false
      let evenDisplay = ViewportInputCoordinateMapper.evenPixelSize(display)
      displaySize = evenDisplay
      committedDisplaySize = evenDisplay
      videoCodec = negotiatedVideo
      let codecLabel = negotiatedVideo == .hevc ? "hevc" : "h264"
      let carrierLabel = carrier?.displayName ?? "unknown"
      sessionLog.notice("sessionReady display=\(display.width)x\(display.height) codec=\(codecLabel, privacy: .public) carrier=\(carrierLabel, privacy: .public)")
      telemetry.markSessionReady(codec: codecLabel, carrier: carrierLabel)
      if optsInWindowSettled, !hasSubscribedWindowSettled {
        hasSubscribedWindowSettled = true
        windowSettledSubscribeCount += 1
        sendControl(.subscribeWindowSettled)
        sessionLog.notice("[settle] sent subscribeWindowSettled")
      }
      let wasRecovering = isAutoReconnecting || recoveryState.isActive
      isAutoReconnecting = false
      awaitingHostSelfRestartReconnect = false
      hostSelfRestartFallbackTask?.cancel()
      hostSelfRestartFallbackTask = nil
      reconnectDialTarget = nil
      recoveryState.finish()
      state = .streaming
      if wasRecovering {
        reconnectRecoveryEpoch &+= 1
        if lockedUser == nil {
          emitToast("已自动恢复连接", systemImage: "checkmark.circle")
        }
      }
      if isClipboardSyncEnabled {
        subscribeClipboard()
      }
      clipboardMonitor.setSessionReady(true)
      subscribeExtensionCapabilitiesIfNeeded()
      if lockedUser == nil {
        if (wasRecovering || launcherUpdatedAt == nil) && !isFetchingLauncher {
          fetchLauncher()
        }
        if supportsMenuBar, (wasRecovering || menuBar == nil) {
          sendControl(.fetchMenuBar)
        }
        if supportsTouchBar, (wasRecovering || touchBarItems.isEmpty) {
          sendControl(.fetchTouchBar)
        }
      }
      startReportLoop(epoch: epoch)
      scheduleInitialKeyframeFallback(epoch: epoch)
      let resolvedQuality = hostQualitySettings.resolved(adaptiveDataSaverEnabled: adaptiveDataSaverEnabled)
      adaptiveQualityController.reset(dataSaverEnabled: adaptiveDataSaverEnabled)
      adaptiveQualityController.isEnabled = resolvedQuality.usesAdaptiveQuality
      isPictureInPicturePowerSaveActive = false
      appliedEncodingScale = 1.0
      if resolvedQuality.usesAdaptiveQuality {
        lastSentMaxFPS = targetSessionMaxFPS
        lastSentEncodingScale = 1.0
        lastSentMaxBitrateBps = adaptiveDataSaverEnabled
          ? AdaptiveQualityTier.dataSaverCeilingBps
          : AdaptiveQualityTier.standardCeilingBps
        streamQualityMonitor.collector.recordAdaptiveState(
          tierName: nil,
          isDegraded: false,
          appliedMaxBitrateBps: lastSentMaxBitrateBps,
          isPiPPowerSaving: false
        )
      } else {
        lastSentMaxBitrateBps = nil
        lastSentMaxFPS = nil
        lastSentEncodingScale = nil
        applyEffectiveStreamControl()
      }

    case .sessionFailed(let message):
      autoReconnect = false
      isAutoReconnecting = false
      reconnectDialTarget = nil
      recoveryState.finish()
      tearDownConnectionOnly(preservingReconnectBridge: wasAdmitted)
      state = .failed(message: message)

    case .controller(let controller, let showsWindow):
      self.controller = controller
      self.showsWindow = showsWindow
      if showsWindow {
        self.hasNoDisplayableWindowAfterClose = false
      }
      telemetry.markControllerReceived()
      sessionLog.notice("controller received showsWindow=\(showsWindow)")
      noteMenuActionHostWindowResponded()

    case .display(let display):
      self.displaySize = display
      if self.committedDisplaySize == nil {
        self.committedDisplaySize = display
      }
      if maskEvidenceMachine.isActive {
        maskEvidenceMachine.noteDisplayEvent(display, now: .now)
        scheduleMaskEvidenceEvaluation()
      }
      noteMenuActionHostWindowResponded()

    case .quality(let quality):
      self.streamQuality = quality
      telemetry.markQualityReceived()
      telemetry.recordHostQuality(fps: quality.fps, bitrateBps: quality.bitrate)
      streamQualityMonitor.collector.recordHostQuality(quality)
      sessionLog.notice("quality received fps=\(quality.fps) bitrate=\(quality.bitrate)")
      onStreamQualityChanged?(quality)

    case .launcher(let rawContents):
      pruneExpiredPendingWindowCloses()
      self.isFetchingLauncher = false
      let contents = Self.deduplicateLauncherContents(rawContents, iconCache: iconCache, hostKey: activeHostKey)
      self.launcher = contents
      self.launcherUpdatedAt = .now
      self.launcherRevision &+= 1
      self.launcherAppliedGeneration &+= 1
      self.lastLauncherReceivedInstant = .now
      let activeWindowIDs = Set(contents.windows.map(\.id))
      if !windowThumbnails.isEmpty {
        windowThumbnails = windowThumbnails.filter { activeWindowIDs.contains($0.key) }
      }
      if let hostKey = activeHostKey, !hostKey.isEmpty {
        iconCache.storeLauncherContents(contents, for: hostKey)
        iconCache.pruneDiskWindowThumbnails(keeping: activeWindowIDs, for: hostKey)
        iconCache.pruneMemoryWindowThumbnails(keeping: activeWindowIDs)
      }
      evaluatePendingDockActionReconciliation(against: contents)
      if !pendingClosingWindows.isEmpty {
        let windowsByID = Dictionary(contents.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var confirmedClosedAny = false
        for (pendingID, record) in Array(pendingClosingWindows) {
          if let stillPresent = windowsByID[pendingID] {
            // Host reused the same window ID for a different PID -> clear stale pending record without false close haptic
            if record.pid > 0, stillPresent.pid != record.pid {
              removePendingWindowClose(id: pendingID)
            } else if closeVerificationFetchIDs.remove(pendingID) != nil {
              // The host's authoritative list still carries the window after the close was asked for:
              // stop pretending it is closing and tell the user, instead of waiting for the TTL to drop it.
              removePendingWindowClose(id: pendingID)
              emitToast(
                "「\(stillPresent.appName)」没有关闭，可能正在等你确认是否存储。",
                systemImage: "exclamationmark.triangle"
              )
            }
          } else {
            // Secondary confirmation: window actually disappeared from host's authoritative running windows list
            removePendingWindowClose(id: pendingID)
            confirmedClosedAny = true
          }
        }
        if confirmedClosedAny {
          HapticFeedback.shared.impact(.light)
        }
      }
      if case .launching = launchState,
         showsWindow,
         let targetPath = pendingLaunchAppPath,
         let newWin = contents.windows.first(where: {
           $0.appPath == targetPath && !windowIDsBeforeLaunch.contains($0.id) && $0.id != launchPreviousActiveWindowID
         })
      {
        pendingSettleWindowID = newWin.id
        maskEvidenceMachine.updatePendingSettleWindowID(newWin.id)
        updatePendingAppSwitchFenceMatch(windowID: newWin.id, pid: newWin.pid, appPath: newWin.appPath)
      } else if var fence = activePendingAppSwitchFence() {
        // Keep activeWindow / activeAppPath locked on the switch target while in-flight stale
        // launcher responses arrive, only updating from a window that matches the fence.
        if let matched = contents.windows.first(where: { win in
          doesAppMatchSwitchFence(
            fence: fence,
            pid: win.pid,
            appName: win.appName,
            appPath: win.appPath,
            windowID: win.id
          )
        }) {
          activeWindow = (matched.id, matched.pid)
          if let path = matched.appPath, !path.isEmpty {
            activeAppPath = path
          }
          fence.targetWindowID = matched.id
          if matched.pid > 0 {
            fence.targetPID = matched.pid
          }
          pendingAppSwitchFence = fence
          if fence.hostLaunchConfirmed && !supportsMenuBar {
            clearAppSwitchFence()
          }
        } else if let tPath = fence.targetAppPath, !tPath.isEmpty {
          activeAppPath = tPath
        }
      } else if case .launching = launchState {
        // Keep pending launch target intact while awaiting host confirmation.
      } else if let current = activeWindow {
        if let matching = contents.windows.first(where: { $0.id == current.id }) {
          if activeAppPath == nil {
            activeAppPath = matching.appPath
          }
        } else if activeDesktopMode != .fullDesktop {
          activeWindow = nil
          showsWindow = false
          activeAppPath = nil
          hasNoDisplayableWindowAfterClose = true
          if pendingSettleWindowID == current.id {
            pendingSettleWindowID = nil
          }
          if menuBar?.pid == current.pid {
            menuBar = nil
            fetchedMenus = [:]
            loadingMenuIndices = []
          }
          if touchBarPID == current.pid {
            touchBarPID = nil
            touchBarItems = []
          }
        }
      } else if showsWindow, let appPath = activeAppPath,
                let match = contents.windows.first(where: { $0.appPath == appPath })
      {
        activeWindow = (match.id, match.pid)
      } else if showsWindow, let first = contents.windows.first {
        activeWindow = (first.id, first.pid)
        activeAppPath = first.appPath
      } else if !showsWindow {
        activeWindow = nil
        if let currentPath = activeAppPath {
          let canonicalCurrent = Self.canonicalAppPath(currentPath)
          let hasWindow = contents.windows.contains {
            guard let path = $0.appPath, !path.isEmpty else { return false }
            return Self.canonicalAppPath(path) == canonicalCurrent
          }
          let isRunningInDock = contents.dock.contains {
            Self.canonicalAppPath($0.path) == canonicalCurrent && $0.isRunning
          }
          if !hasWindow && !isRunningInDock {
            activeAppPath = nil
          }
        }
      }
      if showsWindow {
        hasNoDisplayableWindowAfterClose = false
      }
      if maskEvidenceMachine.isActive, pendingSettleWindowID == nil {
        if maskEvidenceMachine.isLaunchMode {
          let targetPath = pendingLaunchAppPath ?? launchingAppPath ?? activeAppPath
          if let targetPath,
             let resolvedID = contents.windows.first(where: {
               $0.appPath == targetPath && $0.id != launchPreviousActiveWindowID
             })?.id
          {
            pendingSettleWindowID = resolvedID
            maskEvidenceMachine.updatePendingSettleWindowID(resolvedID)
          }
        } else if let resolvedID = activeWindow?.id ?? contents.windows.first?.id {
          pendingSettleWindowID = resolvedID
          maskEvidenceMachine.updatePendingSettleWindowID(resolvedID)
        }
      }
      noteMenuActionHostWindowResponded()

    case .launched:
      #if DEBUG
      if holdForDebugLaunchDelayIfNeeded(epoch: epoch) {
        return
      }
      #endif
      completePendingLaunch()
      noteMenuActionHostWindowResponded(force: true)

    case .launchFailed(let message):
      launchTimeoutTask?.cancel()
      launchTimeoutTask = nil
      delayedLaunchCompletionTask?.cancel()
      delayedLaunchCompletionTask = nil
      self.awaitingWindowAppName = nil
      self.launchStartedAt = nil
      clearAppSwitchFence()
      cancelTransitionMaskImmediately()
      let (targetKey, appName): (String?, String) = switch launchState {
      case .launching(let key, let name): (key, name)
      case .failed(let key, let name, _): (key, name)
      case .idle:
        (
          pendingLaunchAppPath,
          Self.resolvedDisplayName(nil, fallbackPath: pendingLaunchAppPath ?? "应用")
        )
      }
      let failedWindowID = pendingLaunchWindowID ?? Self.windowIDFromLaunchTargetKey(targetKey)
      let previousWindow = windowBeforePendingLaunch
      pendingLaunchAppPath = nil
      pendingLaunchWasOpenApp = false
      pendingLaunchWindowID = nil
      windowBeforePendingLaunch = nil
      windowIDsBeforeLaunch = []
      if let failedWindowID {
        if Self.shouldPruneFailedWindow(message: message) {
          pruneClosedOrMissingWindow(id: failedWindowID)
        }
        rollbackActiveWindow(fromFailedWindowID: failedWindowID, previousWindow: previousWindow)
      }
      if isActiveStreamingSession {
        fetchLauncher()
      }
      let formatted = LaunchFailureFormatter.chineseMessage(rawMessage: message, appName: appName)
      self.launchState = .failed(targetKey: targetKey, displayName: appName, message: formatted)
      self.lastBannerMessage = formatted

    case .awaitingWindow(let appName):
      self.awaitingWindowAppName = appName
      if self.launchStartedAt == nil {
        self.launchStartedAt = .now
      }
      let candidateID = launcher?.windows.first(where: {
        $0.appName == appName && $0.id != launchPreviousActiveWindowID
      })?.id ?? pendingSettleWindowID
      if let candidateID {
        pendingSettleWindowID = candidateID
      }
      if !maskEvidenceMachine.isActive {
        isWindowTransitionCurtainVisible = true
        isTransitionMaskVisible = true
        maskEvidenceMachine.beginWindowLaunch(settleWindowID: candidateID, hostConfirmed: false, now: .now)
      }

    case .noWindowOpened:
      launchTimeoutTask?.cancel()
      launchTimeoutTask = nil
      delayedLaunchCompletionTask?.cancel()
      delayedLaunchCompletionTask = nil
      self.awaitingWindowAppName = nil
      self.launchStartedAt = nil
      clearAppSwitchFence()
      cancelTransitionMaskImmediately()
      let failedWindowID = pendingLaunchWindowID
      let previousWindow = windowBeforePendingLaunch
      pendingLaunchWindowID = nil
      windowBeforePendingLaunch = nil
      if let failedWindowID {
        rollbackActiveWindow(fromFailedWindowID: failedWindowID, previousWindow: previousWindow)
      }
      if case .launching(let key, let name) = launchState {
        let msg = "「\(name)」未打开可用窗口，请确认应用状态后重试。"
        self.launchState = .failed(targetKey: key, displayName: name, message: msg)
        self.lastBannerMessage = msg
        pendingLaunchAppPath = nil
        pendingLaunchWasOpenApp = false
        windowIDsBeforeLaunch = []
      }

    case .windowClosed:
      let closedPID = activeWindow?.pid
      if let closedID = closingActiveWindowID ?? activeWindow?.id ?? (pendingCloseOrder.count == 1 ? pendingCloseOrder.first : nil) {
        removePendingWindowClose(id: closedID)
      }
      clearAppSwitchFence()
      self.showsWindow = false
      self.activeWindow = nil
      self.activeAppPath = nil
      self.awaitingWindowAppName = nil
      cancelTransitionMaskImmediately()
      self.hasNoDisplayableWindowAfterClose = true
      if let closedPID, self.menuBar?.pid == closedPID {
        self.menuBar = nil
        self.fetchedMenus = [:]
        self.loadingMenuIndices = []
      }
      self.touchBarPID = nil
      self.touchBarItems = []
      videoSinkBox.reset()
      onPrepareWindowSwitch?()
      noteMenuActionHostWindowResponded(force: true)
      fetchLauncher()

    case .closeFailed(let message):
      pruneExpiredPendingWindowCloses()
      if let failedID = pendingCloseOrder.first {
        removePendingWindowClose(id: failedID)
      }
      emitToast(message, systemImage: "exclamationmark.triangle")
      // The failure may describe a window the host no longer lists (or a stale pid): re-read the
      // authoritative list so the cards and the running-window count never stay on the old numbers.
      fetchLauncher()

    case .screenLocked(let user):
      self.unlockTimeoutTask?.cancel()
      self.unlockTimeoutTask = nil
      self.unlockRequestGeneration &+= 1
      self.isUnlocking = false
      self.pendingUnlockPassword = nil
      self.pendingUnlockSource = nil
      self.lockedUser = user
      self.unlockError = nil
      cancelDockActionReconciliation()
      reconcileAppLibraryCalibrationLoop()
      clearAppSwitchFence()
      self.menuBar = nil
      self.fetchedMenus = [:]
      self.loadingMenuIndices = []
      self.touchBarPID = nil
      self.touchBarItems = []

    case .screenUnlocked:
      sessionLog.notice("[Timing] T4 screenUnlocked received")
      self.unlockTimeoutTask?.cancel()
      self.unlockTimeoutTask = nil
      self.unlockRequestGeneration &+= 1
      self.isUnlocking = false
      if self.pendingUnlockSource == .manual,
         let pwd = self.pendingUnlockPassword,
         !pwd.isEmpty,
         let hostKey = self.activeHostKey,
         !hostKey.isEmpty,
         self.passwordStore.isBiometricUnlockEnabled(for: hostKey)
      {
        do {
          let backend = try self.passwordStore.savePassword(pwd, for: hostKey)
          sessionLog.notice("Saved unlock password for biometric unlock backend=\(backend.displayName, privacy: .public)")
        } catch {
          sessionLog.error("Failed to save unlock password: \(error.localizedDescription, privacy: .public)")
        }
      }
      self.pendingUnlockPassword = nil
      self.pendingUnlockSource = nil
      self.lockedUser = nil
      self.unlockError = nil
      reconcileAppLibraryCalibrationLoop()
      if self.isActiveStreamingSession {
        if self.launcherUpdatedAt == nil && !self.isFetchingLauncher {
          self.fetchLauncher()
        }
        if self.supportsMenuBar, self.menuBar == nil {
          self.sendControl(.fetchMenuBar)
        }
        if self.supportsTouchBar, self.touchBarItems.isEmpty {
          self.sendControl(.fetchTouchBar)
        }
      }

    case .unlockFailed(let reason):
      self.unlockTimeoutTask?.cancel()
      self.unlockTimeoutTask = nil
      self.unlockRequestGeneration &+= 1
      self.isUnlocking = false
      let failedSource = self.pendingUnlockSource
      self.pendingUnlockPassword = nil
      self.pendingUnlockSource = nil
      if failedSource == .savedBiometric, reason == .wrongPassword {
        if let hostKey = self.activeHostKey, !hostKey.isEmpty {
          self.passwordStore.deletePassword(for: hostKey)
        }
        self.savedCredentialInvalidatedSequence &+= 1
        self.unlockError = "已保存的密码已失效，请重新输入 Mac 登录密码。"
      } else {
        self.unlockError = reason == .wrongPassword ? "解锁密码错误，请重试。" : "尝试次数过多，请稍候再试。"
      }

    case .textInputFocus(let inputState):
      self.textInputState = inputState
      self.lastTextInputEventKind = .focus
      self.textInputEventSequence &+= 1

    case .textInputMoved(let inputState):
      self.textInputState = inputState
      self.lastTextInputEventKind = .moved
      self.textInputEventSequence &+= 1

    case .menuBar(let bar):
      let resolvedPath = resolveAppPath(pid: bar.pid, appName: bar.appName)
      if let fence = activePendingAppSwitchFence() {
        if doesAppMatchSwitchFence(
          fence: fence,
          pid: bar.pid,
          appName: bar.appName,
          appPath: resolvedPath,
          windowID: nil
        ) {
          clearAppSwitchFence()
        } else {
          // Discard stale in-flight menuBar responses belonging to the previous foreground app
          // while an explicit app/window switch is launching or settling on the host.
          break
        }
      }
      let changedPID = self.menuBar?.pid != bar.pid
      let changedMenuIdentity = changedPID || self.menuBar?.titles != bar.titles
      self.menuBar = bar
      if changedMenuIdentity {
        self.fetchedMenus = [:]
        self.loadingMenuIndices = []
      }
      if changedPID {
        if let existingTouchPID = self.touchBarPID, existingTouchPID != bar.pid {
          self.touchBarPID = nil
          self.touchBarItems = []
        }
        if isActiveStreamingSession, supportsTouchBar {
          sendControl(.fetchTouchBar)
        }
        noteMenuActionHostWindowResponded(force: true)
      }
      self.menuError = nil
      if showsWindow, let resolved = resolvedPath {
        self.activeAppPath = resolved
      }
      let barWaiters = self.menuBarWaiters
      self.menuBarWaiters.removeAll()
      for (_, cont) in barWaiters {
        cont.resume(returning: bar)
      }

    case .menu(let pid, let index, let items):
      if self.menuBar?.pid == pid {
        self.fetchedMenus[index] = items
        self.loadingMenuIndices.remove(index)
        self.menuError = nil
        if let waiters = self.menuItemWaiters.removeValue(forKey: index) {
          for (_, cont) in waiters {
            cont.resume(returning: items)
          }
        }
      }

    case .menuFailed(let message):
      if pendingDockMenuRequest != nil || loadingDockMenuPath != nil || !dockMenuWaiters.isEmpty {
        dockMenuTimeoutTask?.cancel()
        dockMenuTimeoutTask = nil
        dockMenuRequestGeneration &+= 1
        pendingDockMenuRequest = nil
        loadingDockMenuPath = nil
        activeDockMenuPath = nil
        activeDockMenuItems = nil
        let hadAsyncWaiters = !dockMenuWaiters.isEmpty
        let waiters = dockMenuWaiters
        dockMenuWaiters.removeAll()
        for (_, w) in waiters {
          w.continuation.resume(returning: nil)
        }
        if !hadAsyncWaiters {
          emitToast(Self.noDockMenuToastText, systemImage: "menubar.dock.rectangle")
        }
        sessionLog.notice("dock menuFailed: \(message, privacy: .public)")
        break
      }
      if menuActionLoadingPhase != .hidden, menuBarWaiters.isEmpty, menuItemWaiters.isEmpty {
        cancelMenuActionLoadingHUD()
        emitToast(message, systemImage: "exclamationmark.triangle")
      }
      self.loadingMenuIndices.removeAll()
      self.menuError = message
      let barWaiters = self.menuBarWaiters
      if !barWaiters.isEmpty {
        self.menuBar = nil
        self.fetchedMenus = [:]
      }
      self.menuBarWaiters.removeAll()
      for (_, cont) in barWaiters {
        cont.resume(returning: nil)
      }
      let allItemWaiters = self.menuItemWaiters
      self.menuItemWaiters.removeAll()
      for (_, bucket) in allItemWaiters {
        for (_, cont) in bucket {
          cont.resume(returning: nil)
        }
      }
      sessionLog.notice("menuFailed: \(message, privacy: .public)")

    case .touchBar(let pid, let items):
      pendingTouchBarActionInFlight = false
      if let fence = activePendingAppSwitchFence(),
         let targetPID = fence.targetPID,
         targetPID > 0,
         pid != targetPID
      {
        break
      }
      if let activeMenuPID = self.menuBar?.pid, activeMenuPID != pid {
        break
      }
      self.touchBarPID = items.isEmpty ? nil : pid
      self.touchBarItems = items

    case .touchBarFailed(let message):
      let wasItemActionError = pendingTouchBarActionInFlight && !self.touchBarItems.isEmpty
      pendingTouchBarActionInFlight = false
      if !wasItemActionError {
        self.touchBarPID = nil
        self.touchBarItems = []
      }
      sessionLog.notice("touchBarFailed: \(message, privacy: .public)")

    case .dockMenu(let path, let items):
      guard let pending = pendingDockMenuRequest,
            pending.generation == dockMenuRequestGeneration,
            pending.path == path,
            loadingDockMenuPath == path
      else {
        break
      }
      dockMenuTimeoutTask?.cancel()
      dockMenuTimeoutTask = nil
      pendingDockMenuRequest = nil
      loadingDockMenuPath = nil
      let hasSelectableOrReadableItem = items.contains { !$0.isSeparator }
      let matchedWaiterIDs = dockMenuWaiters.compactMap { id, entry in
        (entry.generation == pending.generation && entry.path == path) ? id : nil
      }
      if !matchedWaiterIDs.isEmpty {
        let resolvedItems: [MenuItem]? = (!items.isEmpty && hasSelectableOrReadableItem) ? items : []
        for id in matchedWaiterIDs {
          if let waiter = dockMenuWaiters.removeValue(forKey: id) {
            waiter.continuation.resume(returning: resolvedItems)
          }
        }
        activeDockMenuPath = (!items.isEmpty && hasSelectableOrReadableItem) ? path : nil
        activeDockMenuItems = (!items.isEmpty && hasSelectableOrReadableItem) ? items : nil
      } else if items.isEmpty || !hasSelectableOrReadableItem {
        activeDockMenuPath = nil
        activeDockMenuItems = nil
        emitToast(Self.noDockMenuToastText, systemImage: "menubar.dock.rectangle")
      } else {
        activeDockMenuPath = path
        activeDockMenuItems = items
      }

    case .windowSettled(let id, let width, let height):
      guard optsInWindowSettled, hasSubscribedWindowSettled else {
        unsubscribedWindowSettledIgnoredCount += 1
        sessionLog.warning("[settle] ignored unexpected windowSettled id=\(id) on unsubscribed session")
        break
      }
      onWindowSettled(id: id, width: width, height: height)

    case .clipboard(let text):
      guard isActiveStreamingSession else {
        clipboardLog.notice("[clipboard] dir=remote->local event=skip_inactive")
        break
      }
      remoteClipboardText = text
      let byteCount = text?.utf8.count ?? 0
      if !clipboardFetchWaiters.isEmpty {
        let waiters = clipboardFetchWaiters
        clipboardFetchWaiters.removeAll()
        for (_, cont) in waiters {
          cont.resume(returning: .received(text))
        }
        clipboardLog.notice("[clipboard] dir=remote->local event=fetch_response len=\(byteCount)")
        clipboardMonitor.applyRemoteClipboardText(text, isPush: false)
      } else {
        clipboardLog.notice("[clipboard] dir=remote->local event=push_received len=\(byteCount)")
        if clipboardMonitor.applyRemoteClipboardText(text, isPush: true) {
          emitToast("已同步 Mac 剪贴板", systemImage: "doc.on.clipboard")
        }
      }

    case .clipboardImage(let imageInfo):
      guard isActiveStreamingSession else {
        pendingRemoteClipboardImageInfo = nil
        break
      }
      if let imageInfo {
        pendingRemoteClipboardImageInfo = imageInfo
      } else {
        pendingRemoteClipboardImageInfo = nil
        remoteClipboardImage = nil
        if !clipboardImageFetchWaiters.isEmpty {
          let waiters = clipboardImageFetchWaiters
          clipboardImageFetchWaiters.removeAll()
          for (_, cont) in waiters {
            cont.resume(returning: .received(nil))
          }
        }
      }

    case .fileTransferAck(let id, let accepted, let reason):
      fileTransferService.handleFileTransferAck(id: id, accepted: accepted, reason: reason)

    case .fileTransferProgress(let id, let bytesTransferred):
      fileTransferService.handleFileTransferProgress(id: id, bytesTransferred: bytesTransferred)

    case .fileTransferCompleted(let id, let savedPath, let sha256):
      fileTransferService.handleFileTransferCompleted(id: id, savedPath: savedPath, sha256: sha256)

    case .fileTransferFailed(let id, let reason):
      fileTransferService.handleFileTransferFailed(id: id, reason: reason)

    case .hostFiles(let files):
      fileTransferService.handleHostFiles(files)

    case .fileTransferStart(let file):
      fileTransferService.handleFileTransferStart(file)

    case .hostFeatures(let features):
      hostFeatures = Set(features)
      hasReceivedHostFeaturesExtension = true
      sessionLog.notice("[ext] hostFeatures received count=\(features.count) dynamic=\(self.supportsDynamicStreamControl) richClip=\(self.supportsRichClipboard) fileXfer=\(self.supportsFileTransfer) stylus=\(self.supportsStylusPressure) auth=\(self.supportsAuthApproval) recovery=\(self.supportsProcessRecovery) cursor=\(self.supportsCursorShape) fullDesktop=\(self.supportsFullDesktop) hiFiAudio=\(self.supportsHighFidelityAudio)")
      if isActiveStreamingSession {
        subscribeExtensionCapabilitiesIfNeeded()
        applyEffectiveStreamControl()
      }

    case .authPromptDetected(let prompt):
      guard isActiveStreamingSession else { return }
      authPromptRespondTimeoutTask?.cancel()
      authPromptRespondTimeoutTask = nil
      isRespondingToAuthPrompt = false
      pendingAuthPromptAction = nil
      if latestAuthPromptOutcome?.promptID != prompt.id {
        latestAuthPromptOutcome = nil
      }
      activeAuthPrompt = prompt
      sessionLog.notice("[ext] authPromptDetected id=\(prompt.id, privacy: .public) kind=\(prompt.kind.rawValue) app=\(prompt.appName, privacy: .public)")

    case .authPromptDismissed(let id):
      if activeAuthPrompt?.id == id {
        authPromptRespondTimeoutTask?.cancel()
        authPromptRespondTimeoutTask = nil
        activeAuthPrompt = nil
        isRespondingToAuthPrompt = false
        pendingAuthPromptAction = nil
      }
      sessionLog.notice("[ext] authPromptDismissed id=\(id, privacy: .public)")

    case .authPromptResult(let id, let ok, let reason):
      authPromptRespondTimeoutTask?.cancel()
      authPromptRespondTimeoutTask = nil
      isRespondingToAuthPrompt = false
      let wasApproval = (pendingAuthPromptAction?.id == id) ? (pendingAuthPromptAction?.approved ?? true) : true
      pendingAuthPromptAction = nil
      let localized = ok ? nil : AuthPromptResultFormatter.localizeFailureReason(reason)
      latestAuthPromptOutcome = AuthPromptOutcomeEvent(
        promptID: id,
        ok: ok,
        reason: reason,
        localizedReason: localized,
        wasApproval: wasApproval
      )
      if ok {
        if activeAuthPrompt?.id == id {
          activeAuthPrompt = nil
        }
        emitToast(
          wasApproval ? "已批准 Mac 认证请求" : "已取消 Mac 认证弹窗",
          systemImage: wasApproval ? "checkmark.shield.fill" : "xmark.circle"
        )
      }
      sessionLog.notice("[ext] authPromptResult id=\(id, privacy: .public) ok=\(ok)")

    case .managedServiceRestarted(let service, let ok, let message):
      managedServiceRestartTimeoutTask?.cancel()
      managedServiceRestartTimeoutTask = nil
      if restartingManagedService == service {
        restartingManagedService = nil
      }
      let localized = ManagedServiceRestartFormatter.localizeResult(
        service: service,
        ok: ok,
        rawMessage: message
      )
      latestManagedServiceRestartEvent = ManagedServiceRestartEvent(
        service: service,
        ok: ok,
        message: message,
        localizedMessage: localized
      )
      let toastIcon = ok
        ? (service == .pinnaceHostSelf ? "arrow.clockwise.circle" : "checkmark.circle")
        : "exclamationmark.triangle"
      emitToast(localized, systemImage: toastIcon)
      sessionLog.notice("[ext] managedServiceRestarted service=\(service.rawValue) ok=\(ok)")
      if service == .pinnaceHostSelf && ok {
        awaitingHostSelfRestartReconnect = true
        autoReconnect = true
        reconnectAttempt = 0
        hostSelfRestartFallbackTask?.cancel()
        hostSelfRestartFallbackTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(1_800))
          guard let self,
                !Task.isCancelled,
                self.sessionEpoch == epoch,
                self.awaitingHostSelfRestartReconnect,
                !self.isAutoReconnecting,
                self.isActiveStreamingSession
          else { return }
          self.hostSelfRestartFallbackTask = nil
          if self.wasAdmitted && (!self.pendingEndpoints.isEmpty || self.canRemoteDial(expectedHostKey: self.activeHostKey)) {
            self.tearDownConnectionOnly(preservingReconnectBridge: true)
            self.scheduleReconnect(reason: "Mac 宿主正在重启，正在自动重连…", epoch: epoch, immediate: false)
          }
        }
      }

    case .cursorShape(let shape):
      guard isActiveStreamingSession else { return }
      if remoteCursorShape != shape {
        remoteCursorShape = shape
      }

    case .desktopMode(let mode, let display):
      guard isActiveStreamingSession else { return }
      let evenDisplay = ViewportInputCoordinateMapper.evenPixelSize(display)
      let didChange = (activeDesktopMode != mode) || (committedDisplaySize != evenDisplay)
      activeDesktopMode = mode
      displaySize = evenDisplay
      committedDisplaySize = evenDisplay
      if maskEvidenceMachine.isActive {
        maskEvidenceMachine.noteDisplayEvent(evenDisplay, now: .now)
        scheduleMaskEvidenceEvaluation()
      }
      sessionLog.notice("[ext] desktopMode confirmed mode=\(mode.rawValue) display=\(evenDisplay.width)x\(evenDisplay.height)")
      if didChange {
        onDesktopModeDisplayChanged?(mode, evenDisplay)
      }

    case .audioConfigApplied(let config):
      guard isActiveStreamingSession else { return }
      activeAudioConfig = config
      let modeDesc = config.deliveryMode.map { String($0.rawValue) } ?? "legacy"
      let muteDesc = config.muteHostAudio.map { $0 ? "1" : "0" } ?? "n/a"
      let srcRateDesc = config.captureSourceRate.map { String($0) } ?? "n/a"
      let pathDesc = config.capturePath ?? "n/a"
      sessionLog.notice(
        "[ext] audioConfigApplied profile=\(config.profile.rawValue) codec=\(config.codec.rawValue) rate=\(config.sampleRate) frameMs=\(config.frameDurationMs) bitrate=\(config.bitrate) priming=\(config.primingFrames) gen=\(config.generation) mode=\(modeDesc, privacy: .public) muteMac=\(muteDesc, privacy: .public) srcRate=\(srcRateDesc, privacy: .public) path=\(pathDesc, privacy: .public)"
      )
      onAudioConfigApplied?(config)

    case .captureWanted(let want):
      self.activeCameraWant = want
      self.remoteCameraService.handleCaptureWanted(want)

    case .requestCameraKeyframe:
      self.remoteCameraService.requestKeyframe()
    }
  }

  private func sendExtensionCapabilityProbe() {
    onBottleFrameSentForTesting?(Relay.extensionProbeText)
    sendFrame(TransportFrame(channel: .bottle, payload: Data(Relay.extensionProbeText.utf8)))
  }

  private func subscribeExtensionCapabilitiesIfNeeded() {
    guard isActiveStreamingSession else { return }
    if supportsRichClipboard && !hasSubscribedClipboardImage {
      subscribeClipboardImage()
    }
    if supportsFileTransfer && !hasSubscribedHostFiles {
      subscribeHostFiles()
    }
    if supportsCursorShape && !hasSubscribedCursorShape {
      subscribeCursorShape()
    }
    if supportsAuthApproval && !hasSubscribedAuthPrompts {
      subscribeAuthPrompts()
    }
    if supportsHighFidelityAudio && !hasNegotiatedHighFidelityAudio && !audioMuted {
      hasNegotiatedHighFidelityAudio = true
      sendControl(.setAudioConfig(
        profile: preferredAudioProfile,
        bitrate: nil,
        deliveryMode: preferredAudioDeliveryMode,
        muteHostAudio: preferredMuteHostAudio
      ))
    }
  }

  private func handleBottleMessage(_ text: String?, epoch: UInt64) {
    guard epoch == sessionEpoch else { return }
    if let text, let extended = HostFeature.decodeExtensionBottle(text) {
      hostFeatures.formUnion(extended)
      hasReceivedHostFeaturesExtension = true
      sessionLog.notice("[ext] bottle probe decoded features=\(extended.map(\.rawValue))")
      if isActiveStreamingSession {
        subscribeExtensionCapabilitiesIfNeeded()
        applyEffectiveStreamControl()
      }
      return
    }
    bottleMessage = text
  }

  private func handleInboundBlob(_ blob: Blob, epoch: UInt64) {
    guard epoch == sessionEpoch else { return }
    switch blob {
    case .clipboardImage(let id, let data):
      guard isActiveStreamingSession,
            let pending = pendingRemoteClipboardImageInfo,
            pending.id == id
      else { return }
      pendingRemoteClipboardImageInfo = nil

      guard data.count == Int(pending.size),
            data.count <= Relay.clientBlobLimit,
            Self.hasValidImageMagic(data, mime: pending.mime)
      else {
        resumeClipboardImageWaiters(with: .received(nil))
        return
      }
      let remote = RemoteClipboardImage(info: pending, data: data, receivedAt: .now)
      guard remote.uiImage != nil else {
        resumeClipboardImageWaiters(with: .received(nil))
        return
      }
      remoteClipboardImage = remote

      if !clipboardImageFetchWaiters.isEmpty {
        resumeClipboardImageWaiters(with: .received(remote))
      } else if isClipboardImageAutoSyncEnabled {
        let sha = Self.sha256Hex(data)
        if sha != lastSentClipboardImageSHA256 && id != lastAppliedRemoteClipboardImageID {
          let utTypeID = pending.mime == "image/png" ? UTType.png.identifier : UTType.jpeg.identifier
          UIPasteboard.general.setItems([[utTypeID: data]], options: [:])
          clipboardMonitor.noteLocalPasteboardUpdated()
          lastAppliedRemoteClipboardImageID = id
          emitToast("已同步 Mac 剪贴板图片", systemImage: "photo.on.rectangle")
        }
      }

    case .fileChunk(let transferID, let chunkIndex, let data):
      guard isActiveStreamingSession else { return }
      fileTransferService.handleFileChunk(transferID: transferID, chunkIndex: chunkIndex, data: data)

    case .appIcon, .windowThumbnail, .preview, .touchBarPreview:
      break
    }
  }

  private func resumeClipboardImageWaiters(with result: ClipboardImageFetchResult) {
    guard !clipboardImageFetchWaiters.isEmpty else { return }
    let waiters = clipboardImageFetchWaiters
    clipboardImageFetchWaiters.removeAll()
    for (_, cont) in waiters {
      cont.resume(returning: result)
    }
  }

  private func handlePasskeyStep(_ response: ControlResponse) {
    guard var exchange = passkeyExchange else { return }
    let peer = activeHostKey ?? ""
    let hostName = pendingCustomName ?? activeEndpoint?.host ?? "Mac"
    do {
      let step = try exchange.handle(response)
      passkeyExchange = exchange
      switch step {
      case .send(let req):
        sendControl(req)
      case .passed:
        passkeyExchange = nil
      case .codeRejected(let reason):
        passkeyExchange = nil
        state = .awaitingCodeEntry(hostKey: peer, hostName: hostName, error: describeCodeRejection(reason))
      case .authenticationFailed(let reason):
        passkeyExchange = nil
        autoReconnect = false
        tearDownConnectionOnly(preservingReconnectBridge: false)
        state = .failed(message: describeAuthFailure(reason))
      }
    } catch {
      passkeyExchange = nil
      state = .awaitingCodeEntry(hostKey: peer, hostName: hostName, error: error.localizedDescription)
    }
  }

  private func flushPendingIcons(epoch: UInt64) {
    let batch = iconRelayBatcher.drain()
    guard !batch.isEmpty, epoch == sessionEpoch else { return }
    for (path, png) in batch {
      appIcons[path] = png
    }
  }

  private func completePendingLaunch(
    explicitWindow: (id: UInt32, pid: Int32)? = nil,
    appPath: String? = nil
  ) {
    launchTimeoutTask?.cancel()
    launchTimeoutTask = nil
    delayedLaunchCompletionTask?.cancel()
    delayedLaunchCompletionTask = nil
    showsWindow = true
    awaitingWindowAppName = nil
    if let explicitWindow {
      activeWindow = explicitWindow
    } else if pendingLaunchWasOpenApp {
      activeWindow = nil
    }
    pendingLaunchWasOpenApp = false
    pendingLaunchWindowID = nil
    windowBeforePendingLaunch = nil
    if let resolvedPath = appPath ?? pendingLaunchAppPath {
      activeAppPath = resolvedPath
    }
    let resolvedName = Self.resolvedDisplayName(
      nil,
      fallbackPath: appPath ?? pendingLaunchAppPath ?? ""
    )
    promoteAppSwitchFenceAfterHostLaunch(
      explicitWindow: explicitWindow,
      appPath: appPath ?? pendingLaunchAppPath,
      fallbackName: resolvedName
    )
    pendingLaunchAppPath = nil
    launchingAppPath = nil
    launchStartedAt = nil
    windowIDsBeforeLaunch = []
    launcherUpdatedAt = nil
    launchState = .idle
    lastBannerMessage = nil
    launchSuccessCount += 1

    let resolvedSettleID = explicitWindow?.id ?? activeWindow?.id ?? pendingSettleWindowID
    if let resolvedSettleID {
      pendingSettleWindowID = resolvedSettleID
    }
    if let flushWithEpoch = onFlushForWindowSwitch {
      minimumQualifyingVideoEpoch = flushWithEpoch()
    } else {
      onPrepareWindowSwitch?()
    }
    if isActiveStreamingSession {
      requestKeyframe()
    }
    // M5-13 Item 5: Keep transition mask visible until first new post-flush decoded frame + 160ms stability window
    // (or matching hostSettled + 60ms paint delay / 2.5s post-confirm watchdog).
    if maskEvidenceMachine.isActive {
      isTransitionMaskVisible = true
      isWindowTransitionCurtainVisible = true
      maskEvidenceMachine.markHostLaunchConfirmed(settleWindowID: resolvedSettleID, now: .now)
      scheduleMaskEvidenceEvaluation()
    } else {
      isWindowTransitionCurtainVisible = false
    }
    if isActiveStreamingSession {
      if !isFetchingLauncher {
        fetchLauncher()
      }
      if supportsMenuBar {
        fetchMenuBarIfSupported()
      }
      if supportsTouchBar {
        sendControl(.fetchTouchBar)
      }
    }
  }

  private func armLaunchTimeout(targetKey: String, displayName: String) {
    launchTimeoutTask?.cancel()
    let epoch = sessionEpoch
    let timeout = launchTimeout
    launchTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: timeout)
      guard let self, !Task.isCancelled, self.sessionEpoch == epoch else { return }
      if case .launching(let activeKey, let activeName) = self.launchState, activeKey == targetKey {
        let msg = "打开「\(activeName)」超时，Mac 端未返回窗口响应。"
        self.launchState = .failed(targetKey: activeKey, displayName: activeName, message: msg)
        self.lastBannerMessage = msg
        self.awaitingWindowAppName = nil
        self.launchStartedAt = nil
        self.clearAppSwitchFence()
        self.cancelTransitionMaskImmediately()
        let failedWindowID = self.pendingLaunchWindowID
        let previousWindow = self.windowBeforePendingLaunch
        self.pendingLaunchAppPath = nil
        self.pendingLaunchWasOpenApp = false
        self.pendingLaunchWindowID = nil
        self.windowBeforePendingLaunch = nil
        self.windowIDsBeforeLaunch = []
        if let failedWindowID {
          self.rollbackActiveWindow(fromFailedWindowID: failedWindowID, previousWindow: previousWindow)
        }
      }
    }
  }

  private static func windowIDFromLaunchTargetKey(_ targetKey: String?) -> UInt32? {
    guard let targetKey, targetKey.hasPrefix("window:") else { return nil }
    return UInt32(targetKey.dropFirst("window:".count))
  }

  private static func shouldPruneFailedWindow(message: String) -> Bool {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = trimmed.lowercased()
    let closedOrMissingMarkers = [
      "窗口已关闭",
      "已关闭",
      "不存在",
      "找不到",
      "window not found",
      "closed",
      "not found",
      "missing",
      "no window",
      "invalid window",
      "no such",
    ]
    if closedOrMissingMarkers.contains(where: { lower.contains($0) || trimmed.contains($0) }) {
      return true
    }
    let nonMissingHostErrors = [
      "permission",
      "accessibility",
      "not trusted",
      "辅助功能",
      "权限",
      "cannot move",
    ]
    if nonMissingHostErrors.contains(where: { lower.contains($0) || trimmed.contains($0) }) {
      return false
    }
    return true
  }

  private func pruneClosedOrMissingWindow(id failedWindowID: UInt32) {
    removePendingWindowClose(id: failedWindowID)
    windowThumbnails.removeValue(forKey: failedWindowID)
    iconCache.removeWindowThumbnail(for: failedWindowID)
    if var currentLauncher = launcher {
      let beforeCount = currentLauncher.windows.count
      currentLauncher.windows.removeAll { $0.id == failedWindowID }
      if currentLauncher.windows.count != beforeCount {
        launcher = currentLauncher
      }
    }
  }

  private func rollbackActiveWindow(
    fromFailedWindowID failedWindowID: UInt32,
    previousWindow: (id: UInt32, pid: Int32)?
  ) {
    guard activeWindow?.id == failedWindowID || activeWindow == nil else {
      return
    }
    let failedWasPreviouslyActive = (previousWindow?.id == failedWindowID)
    if let previous = previousWindow,
       previous.id != failedWindowID,
       launcher?.windows.contains(where: { $0.id == previous.id }) ?? true
    {
      activeWindow = previous
      if let match = launcher?.windows.first(where: { $0.id == previous.id }),
         let path = match.appPath, !path.isEmpty
      {
        activeAppPath = path
      }
    } else if showsWindow,
              let fallback = launcher?.windows.first(where: { $0.id != failedWindowID })
    {
      activeWindow = (fallback.id, fallback.pid)
      if let path = fallback.appPath, !path.isEmpty {
        activeAppPath = path
      }
    } else {
      activeWindow = nil
      if failedWasPreviouslyActive,
         let currentPath = activeAppPath,
         !(launcher?.windows.contains(where: { $0.appPath == currentPath }) ?? false)
      {
        activeAppPath = nil
      }
    }
    if let existingTouchPID = touchBarPID, existingTouchPID != activeWindow?.pid {
      touchBarPID = nil
      touchBarItems = []
    }
    if isActiveStreamingSession, supportsTouchBar, activeWindow != nil {
      sendControl(.fetchTouchBar)
    }
  }

  private static func resolvedDisplayName(_ displayName: String?, fallbackPath: String) -> String {
    if let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
      return trimmed
    }
    let last = (fallbackPath as NSString).lastPathComponent
    if last.hasSuffix(".app") {
      return String(last.dropLast(4))
    }
    return last.isEmpty ? "应用" : last
  }

  private func beginSession(info: HostInfo) {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    state = .startingSession(host: info)
    telemetry.markBeginSessionSent()
    sessionLog.notice("Sending beginSession requestedDisplay=\(self.pendingViewportSize.width)x\(self.pendingViewportSize.height)")
    let resolvedQuality = hostQualitySettings.resolved(adaptiveDataSaverEnabled: adaptiveDataSaverEnabled)
    let options = SessionOptions(
      display: pendingViewportSize,
      maxBitrate: resolvedQuality.maxBitrateBps,
      fullChroma: false,
      hdr: false,
      maxFPS: resolvedQuality.maxFPS,
      fitsContent: true,
      videoCodecs: [.hevc, .h264],
      audioCodecs: [.aacELD, .opus],
      audio: !audioMuted
    )
    sendControl(.beginSession(options: options, role: .control))
  }

  private func persistTrustedHost(_ info: HostInfo) {
    guard let hostKey = activeHostKey, !hostKey.isEmpty else { return }
    var endpoints: [HostEndpoint]
    if !pendingEndpoints.isEmpty {
      endpoints = pendingEndpoints
    } else if let cfAddresses = cloudflareService?.addresses(forKey: hostKey), !cfAddresses.isEmpty {
      endpoints = cfAddresses
    } else {
      endpoints = []
    }
    if let activeEndpoint,
       !ConnectionAddressClassifier.isPlaceholderHost(activeEndpoint.host)
    {
      endpoints.append(activeEndpoint)
    }
    endpoints = ConnectionAddressClassifier.deduplicateEndpoints(endpoints)
    let host = TrustedHost(
      hostKey: hostKey,
      name: info.computerName,
      customName: pendingCustomName,
      addresses: endpoints,
      platform: platformIndex(info.platform),
      lastConnectedAt: .now
    )
    _ = try? trustedStore.upsert(host)
  }

  private func startReportLoop(epoch: UInt64) {
    reportTask?.cancel()
    reportTask = Task { [weak self] in
      var ticks = 0
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
        guard let self, self.sessionEpoch == epoch, self.isActiveStreamingSession else { return }
        if let report = self.metrics.drainReport() {
          self.sendFrame(TransportFrame(channel: .report, payload: report.encode()))
        }
        ticks += 1
        if ticks % 2 == 0 {
          let liveRtt = self.connection?.rttMs() ?? self.rttMs
          if liveRtt > 0, self.rttMs != liveRtt {
            self.rttMs = liveRtt
          }
          let snap = self.telemetry.snapshot()
          let qualitySnap = self.streamQualityMonitor.refresh(
            carrier: self.carrier,
            fallbackRttMs: liveRtt,
            displayLinkFPS: snap.rolling1sDisplayLinkFPS
          )
          if self.adaptiveQualityController.evaluate(
            snapshot: qualitySnap,
            dataSaverEnabled: self.adaptiveDataSaverEnabled
          ) {
            self.applyEffectiveStreamControl()
          }
        }
        if ticks % 4 == 0 {
          if let conn = self.connection {
            let livePathKind = conn.pathKind()
            let liveRtt = conn.rttMs()
            self.rttMs = liveRtt
            self.videoClockBox.updateRtt(liveRtt)
            if livePathKind != self.pathKind {
              self.pathKind = livePathKind
              let updatedRoute = Self.resolveRouteSource(
                origin: self.currentDialOrigin,
                pathKind: livePathKind,
                peerIP: self.activePeerIP,
                endpointHost: self.activeEndpoint?.host
              )
              self.routeSource = updatedRoute
              self.dialPhase = .connected(routeSource: updatedRoute, address: self.resolvedCompactWinningAddressDisplay)
            }
          }
          let snap = self.telemetry.snapshot()
          self.liveDecodeFPS = snap.rolling1sDecodeFPS
          self.liveDisplayFPS = snap.rolling1sDisplayLinkFPS
          self.liveBitrateKbps = snap.rolling1sBitrateKbps
          self.liveAudioJitterStats = self.audioJitterStatsProvider?()
          self.ttffMs = snap.ttffFromBeginSessionMs ?? snap.ttffFromSessionReadyMs
          if !self.loggedFirstSampleMilestones, snap.firstSampleEnqueuedMs != nil {
            self.loggedFirstSampleMilestones = true
            sessionLog.notice(
              "TTFF breakdown (ms): connect->transport=\(snap.connectToTransportMs ?? -1) transport->hello=\(snap.transportToHelloMs ?? -1) begin->ready=\(snap.beginSessionToSessionReadyMs ?? -1) ready->ctrl=\(snap.sessionReadyToControllerMs ?? -1) ready->quality=\(snap.sessionReadyToQualityMs ?? -1) ready->sink=\(snap.sessionReadyToSinkAttachedMs ?? -1) ready->pkt=\(snap.sessionReadyToFirstPacketMs ?? -1) pkt->sample=\(snap.firstPacketToFirstSampleMs ?? -1) ready->sample=\(snap.ttffFromSessionReadyMs ?? -1) begin->sample=\(snap.ttffFromBeginSessionMs ?? -1)"
            )
          }
          self.telemetry.writeJSONSnapshot()
        }
      }
    }
  }

  private func handleTransportEnded(error: Error, epoch: UInt64, transportEpoch txEpoch: UInt64) {
    guard epoch == sessionEpoch, txEpoch == transportEpoch else { return }
    let willAutoReconnect = autoReconnect && wasAdmitted && (!pendingEndpoints.isEmpty || canRemoteDial(expectedHostKey: activeHostKey))
    tearDownConnectionOnly(preservingReconnectBridge: willAutoReconnect || wasAdmitted)

    let reason = awaitingHostSelfRestartReconnect
      ? "Mac 宿主正在重启，正在自动重连…"
      : describeConnectionError(error)
    if willAutoReconnect {
      scheduleReconnect(reason: reason, epoch: epoch, immediate: false)
    } else {
      isAutoReconnecting = false
      awaitingHostSelfRestartReconnect = false
      reconnectDialTarget = nil
      state = .failed(message: reason)
    }
  }

  private func startNetworkPathMonitor(epoch: UInt64) {
    stopNetworkPathMonitor()
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      let signature = NetworkPathSignature(path: path)
      Task { @MainActor [weak self] in
        self?.handleObservedNetworkPathChange(signature, epoch: epoch)
      }
    }
    networkPathMonitor = monitor
    monitor.start(queue: networkPathQueue)
  }

  private func stopNetworkPathMonitor() {
    networkPathDebounceTask?.cancel()
    networkPathDebounceTask = nil
    networkPathMonitor?.cancel()
    networkPathMonitor = nil
    boundNetworkPathSignature = nil
    lastObservedNetworkPathSignature = nil
  }

  internal func setBaselineNetworkPathForTesting(_ signature: NetworkPathSignature) {
    networkPathDebounceTask?.cancel()
    networkPathDebounceTask = nil
    networkPathMonitor?.cancel()
    networkPathMonitor = nil
    boundNetworkPathSignature = signature
    lastObservedNetworkPathSignature = signature
  }

  internal func handleObservedNetworkPathChangeForTesting(
    _ signature: NetworkPathSignature,
    immediate: Bool = true
  ) {
    let epoch = sessionEpoch
    guard epoch > 0 else { return }
    if immediate {
      if boundNetworkPathSignature == nil {
        boundNetworkPathSignature = signature
        lastObservedNetworkPathSignature = signature
        return
      }
      lastObservedNetworkPathSignature = signature
      networkPathDebounceTask?.cancel()
      networkPathDebounceTask = nil
      handleDebouncedNetworkPathChange(signature, epoch: epoch)
    } else {
      handleObservedNetworkPathChange(signature, epoch: epoch)
    }
  }

  private func handleObservedNetworkPathChange(_ signature: NetworkPathSignature, epoch: UInt64) {
    guard epoch == sessionEpoch, sessionEpoch > 0 else { return }
    if boundNetworkPathSignature == nil {
      boundNetworkPathSignature = signature
      lastObservedNetworkPathSignature = signature
      return
    }
    lastObservedNetworkPathSignature = signature
    networkPathDebounceTask?.cancel()
    networkPathDebounceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.lastObservedNetworkPathSignature == signature
      else { return }
      self.networkPathDebounceTask = nil
      self.handleDebouncedNetworkPathChange(signature, epoch: epoch)
    }
  }

  private func handleDebouncedNetworkPathChange(_ signature: NetworkPathSignature, epoch: UInt64) {
    guard epoch == sessionEpoch, signature != boundNetworkPathSignature else { return }
    boundNetworkPathSignature = signature
    sessionLog.notice(
      "[net] path changed satisfied=\(signature.isSatisfied) ifaces=\(signature.interfaceTypes.joined(separator: ","), privacy: .public)"
    )

    guard wasAdmitted,
          autoReconnect,
          !pendingEndpoints.isEmpty || canRemoteDial(expectedHostKey: activeHostKey)
    else { return }

    switch state {
    case .reconnecting:
      if signature.isSatisfied {
        reconnectAttempt = 0
        triggerImmediateRecoveryProbe()
      }
    case .streaming, .reconfiguring, .startingSession:
      tearDownConnectionOnly(preservingReconnectBridge: true)
      reconnectAttempt = 0
      if signature.isSatisfied {
        scheduleReconnect(reason: "网络已切换，正在重新连接…", epoch: epoch, immediate: true)
      } else {
        scheduleReconnect(reason: "网络已断开，正在等待恢复…", epoch: epoch, immediate: false)
      }
    case .idle, .connecting, .awaitingCodeEntry, .verifyingCode, .awaitingPassword, .verifyingPassword, .failed:
      if isAutoReconnecting && signature.isSatisfied {
        reconnectAttempt = 0
        triggerImmediateRecoveryProbe()
      }
    }
  }

  private func scheduleReconnect(reason: String, epoch: UInt64, immediate: Bool = false) {
    hostSelfRestartFallbackTask?.cancel()
    hostSelfRestartFallbackTask = nil
    let rebootWindowEnabled = activeTrustedHost?.isAutoReconnectAfterRebootEnabled ?? true
    let maxWindow = rebootWindowEnabled
      ? RebootRecoveryPolicy.rebootRecoveryWindowSeconds
      : RebootRecoveryPolicy.standardReconnectWindowSeconds

    if !recoveryState.isActive {
      recoveryState.begin(reason: reason, maxWindowSeconds: maxWindow)
    }

    if recoveryState.hasExpired() {
      autoReconnect = false
      isAutoReconnecting = false
      awaitingHostSelfRestartReconnect = false
      reconnectDialTarget = nil
      recoveryState.finish()
      dialPhase = .idle
      state = .failed(message: "等待 Mac 恢复已超时，请确认 Mac 已开机并运行 VeilHost 后重试。")
      return
    }

    reconnectAttempt += 1
    let attempt = reconnectAttempt
    let delaySeconds: TimeInterval = immediate
      ? 0
      : (awaitingHostSelfRestartReconnect
        ? RebootRecoveryPolicy.hostSelfRestartDelaySeconds(forAttempt: attempt)
        : RebootRecoveryPolicy.delaySeconds(forAttempt: attempt))
    recoveryState.recordAttempt(attempt, reason: reason, nextDelaySeconds: delaySeconds)
    isAutoReconnecting = true
    reconnectDialTarget = nil
    state = .reconnecting(attempt: attempt, reason: reason)
    let endpoints = pendingEndpoints
    let pinnedKey = activeHostKey

    reconnectTask?.cancel()
    dialGeneration &+= 1
    let dialGen = dialGeneration
    reconnectTask = Task { [weak self] in
      if delaySeconds > 0 {
        try? await Task.sleep(for: .seconds(delaySeconds))
      }
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.dialGeneration == dialGen,
            self.autoReconnect
      else { return }
      self.recoveryState.markProbingNow()
      await self.dialEndpoints(
        endpoints,
        expectedHostKey: pinnedKey,
        epoch: epoch,
        dialGeneration: dialGen
      )
    }
  }

  /// Cancels any pending backoff sleep during auto-reconnect and immediately probes the host again.
  public func triggerImmediateRecoveryProbe() {
    let isRecovering: Bool = if case .reconnecting = state {
      true
    } else {
      isAutoReconnecting
    }
    guard isRecovering, !pendingEndpoints.isEmpty || canRemoteDial(expectedHostKey: activeHostKey) else { return }
    let epoch = sessionEpoch
    let endpoints = pendingEndpoints
    let pinnedKey = activeHostKey
    reconnectTask?.cancel()
    dialGeneration &+= 1
    let dialGen = dialGeneration
    recoveryState.markProbingNow()
    reconnectTask = Task { [weak self] in
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.dialGeneration == dialGen,
            self.autoReconnect
      else { return }
      await self.dialEndpoints(
        endpoints,
        expectedHostKey: pinnedKey,
        epoch: epoch,
        dialGeneration: dialGen
      )
    }
  }

  /// Sends a Wake-on-LAN magic packet for the currently active/reconnecting host and schedules an immediate probe if reconnecting.
  @discardableResult
  public func sendWakeOnLANForActiveHost() async -> Result<WakeOnLANResult, WakeOnLANError> {
    guard let host = activeTrustedHost else {
      return .failure(.invalidMACAddress)
    }
    let result = await HostRecoveryService.sendWakeOnLAN(for: host, store: trustedStore)
    if case .success(let info) = result {
      recoveryState.lastWakeSentAt = info.sentAt
      if isAutoReconnecting {
        let epoch = sessionEpoch
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(1_500))
          guard let self, !Task.isCancelled, self.sessionEpoch == epoch, self.isAutoReconnecting else { return }
          self.triggerImmediateRecoveryProbe()
        }
      }
    }
    return result
  }

  private func updateDialingState(target: String) {
    if isAutoReconnecting {
      reconnectDialTarget = target
      if case .reconnecting = state {
        return
      }
      let reasonText = target.hasPrefix("正在") ? target : "正在尝试连接 \(target)"
      state = .reconnecting(attempt: max(1, reconnectAttempt), reason: reasonText)
    } else {
      state = .connecting(target: target)
    }
  }

  private func armAppSwitchFence(
    targetAppPath: String?,
    targetAppName: String,
    targetPID: Int32?,
    targetWindowID: UInt32?,
    duration: Duration
  ) {
    appSwitchFenceTimeoutTask?.cancel()
    appSwitchGeneration &+= 1
    let generation = appSwitchGeneration
    pendingAppSwitchFence = PendingAppSwitchFence(
      generation: generation,
      targetAppPath: targetAppPath,
      targetAppName: targetAppName,
      targetPID: targetPID,
      targetWindowID: targetWindowID,
      hostLaunchConfirmed: false,
      expiresAt: ContinuousClock.now + duration
    )
    scheduleAppSwitchFenceTimeout(generation: generation, after: duration)
  }

  private func promoteAppSwitchFenceAfterHostLaunch(
    explicitWindow: (id: UInt32, pid: Int32)?,
    appPath: String?,
    fallbackName: String
  ) {
    let settleWindow = explicitWindow ?? activeWindow
    let postConfirmWindow: Duration = .milliseconds(1600)
    appSwitchFenceTimeoutTask?.cancel()
    if var fence = pendingAppSwitchFence {
      fence.hostLaunchConfirmed = true
      if let win = settleWindow {
        fence.targetWindowID = win.id
        if win.pid > 0 {
          fence.targetPID = win.pid
        }
      }
      fence.expiresAt = ContinuousClock.now + postConfirmWindow
      pendingAppSwitchFence = fence
      clearStaleMenuBarIfSwitchingAway(
        targetPath: fence.targetAppPath ?? appPath,
        targetPID: fence.targetPID,
        targetName: fence.targetAppName
      )
      scheduleAppSwitchFenceTimeout(generation: fence.generation, after: postConfirmWindow)
    } else if appPath != nil || settleWindow != nil {
      appSwitchGeneration &+= 1
      let generation = appSwitchGeneration
      pendingAppSwitchFence = PendingAppSwitchFence(
        generation: generation,
        targetAppPath: appPath,
        targetAppName: fallbackName,
        targetPID: settleWindow?.pid,
        targetWindowID: settleWindow?.id,
        hostLaunchConfirmed: true,
        expiresAt: ContinuousClock.now + postConfirmWindow
      )
      clearStaleMenuBarIfSwitchingAway(
        targetPath: appPath,
        targetPID: settleWindow?.pid,
        targetName: fallbackName
      )
      scheduleAppSwitchFenceTimeout(generation: generation, after: postConfirmWindow)
    }
  }

  private func clearStaleMenuBarIfSwitchingAway(
    targetPath: String?,
    targetPID: Int32?,
    targetName: String
  ) {
    guard let bar = menuBar else { return }
    let resolvedBarPath = resolveAppPath(pid: bar.pid, appName: bar.appName)
    let probeFence = PendingAppSwitchFence(
      generation: appSwitchGeneration,
      targetAppPath: targetPath,
      targetAppName: targetName,
      targetPID: targetPID,
      targetWindowID: nil,
      hostLaunchConfirmed: false,
      expiresAt: ContinuousClock.now + .seconds(1)
    )
    if !doesAppMatchSwitchFence(
      fence: probeFence,
      pid: bar.pid,
      appName: bar.appName,
      appPath: resolvedBarPath,
      windowID: nil
    ) {
      menuBar = nil
      fetchedMenus = [:]
      loadingMenuIndices = []
    }
  }

  private func updatePendingAppSwitchFenceMatch(windowID: UInt32, pid: Int32, appPath: String?) {
    guard var fence = pendingAppSwitchFence else { return }
    if fence.targetAppPath == nil || appPath == fence.targetAppPath {
      fence.targetWindowID = windowID
      if pid > 0 {
        fence.targetPID = pid
      }
      pendingAppSwitchFence = fence
    }
  }

  private func activePendingAppSwitchFence() -> PendingAppSwitchFence? {
    guard let fence = pendingAppSwitchFence else { return nil }
    if ContinuousClock.now >= fence.expiresAt {
      pendingAppSwitchFence = nil
      appSwitchFenceTimeoutTask?.cancel()
      appSwitchFenceTimeoutTask = nil
      return nil
    }
    return fence
  }

  private func doesAppMatchSwitchFence(
    fence: PendingAppSwitchFence,
    pid: Int32?,
    appName: String?,
    appPath: String?,
    windowID: UInt32?
  ) -> Bool {
    if let targetWindowID = fence.targetWindowID, let windowID, windowID == targetWindowID {
      return true
    }
    if let targetPID = fence.targetPID, targetPID > 0, let pid, pid > 0 {
      if pid == targetPID {
        return true
      }
      if let tPath = fence.targetAppPath?.trimmingCharacters(in: .whitespacesAndNewlines),
         !tPath.isEmpty,
         let cPath = appPath?.trimmingCharacters(in: .whitespacesAndNewlines),
         !cPath.isEmpty,
         cPath.caseInsensitiveCompare(tPath) == .orderedSame
      {
        return true
      }
      return false
    }
    if let tPath = fence.targetAppPath?.trimmingCharacters(in: .whitespacesAndNewlines), !tPath.isEmpty,
       let cPath = appPath?.trimmingCharacters(in: .whitespacesAndNewlines), !cPath.isEmpty
    {
      if cPath.caseInsensitiveCompare(tPath) == .orderedSame {
        return true
      }
      let tLast = (tPath as NSString).lastPathComponent
      let cLast = (cPath as NSString).lastPathComponent
      if !tLast.isEmpty, tLast.caseInsensitiveCompare(cLast) == .orderedSame {
        return true
      }
    }
    let tName = fence.targetAppName.trimmingCharacters(in: .whitespacesAndNewlines)
    let cName = appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !tName.isEmpty && !cName.isEmpty && tName.caseInsensitiveCompare(cName) == .orderedSame {
      return true
    }
    return false
  }

  private func scheduleAppSwitchFenceTimeout(generation: UInt64, after duration: Duration) {
    let epoch = sessionEpoch
    appSwitchFenceTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: duration)
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.pendingAppSwitchFence?.generation == generation
      else { return }
      self.pendingAppSwitchFence = nil
      self.appSwitchFenceTimeoutTask = nil
      if self.isActiveStreamingSession && self.supportsMenuBar && self.menuBar == nil {
        self.fetchMenuBarIfSupported()
      }
    }
  }

  private func clearAppSwitchFence() {
    appSwitchFenceTimeoutTask?.cancel()
    appSwitchFenceTimeoutTask = nil
    pendingAppSwitchFence = nil
  }

  private func sendControl(_ request: ControlRequest) {
    onControlRequestSentForTesting?(request)
    guard let payload = try? RelayFrame.controlPayload(request) else { return }
    sendFrame(TransportFrame(channel: .control, payload: payload))
  }

  private func sendInput(_ event: InputEvent) {
    onInputEventSentForTesting?(event)
    sendFrame(TransportFrame(channel: .input, payload: event.encode()))
  }

  private func sendFrame(_ frame: TransportFrame) {
    sender.enqueue(frame)
  }

  private func scheduleDeferredLauncherFetch(epoch: UInt64) {
    guard launcherUpdatedAt == nil, deferredLauncherTask == nil, lockedUser == nil else { return }
    deferredLauncherTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(200))
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.isActiveStreamingSession,
            self.lockedUser == nil
      else { return }
      self.deferredLauncherTask = nil
      if self.launcherUpdatedAt == nil && !self.isFetchingLauncher {
        self.fetchLauncher()
      }
      if self.supportsMenuBar {
        self.sendControl(.fetchMenuBar)
      }
      if self.supportsTouchBar {
        self.sendControl(.fetchTouchBar)
      }
    }
  }

  private func scheduleInitialKeyframeFallback(epoch: UInt64) {
    initialKeyframeTask?.cancel()
    initialKeyframeTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(800))
      guard let self,
            !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.isActiveStreamingSession
      else { return }
      if self.receivedVideoFrames == 0 || !self.hasRenderedFirstSampleInCurrentConnection {
        sessionLog.notice("Watchdog stage 1 (800ms): requesting keyframe")
        self.requestKeyframe()
      }

      try? await Task.sleep(for: .milliseconds(1_400))
      guard !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.isActiveStreamingSession
      else { return }
      if !self.hasRenderedFirstSampleInCurrentConnection {
        sessionLog.notice("Watchdog stage 2 (2200ms): recovering video pipeline and requesting keyframe")
        self.onRecoverVideoPipeline?()
        self.requestKeyframe()
      }

      try? await Task.sleep(for: .milliseconds(2_600))
      guard !Task.isCancelled,
            self.sessionEpoch == epoch,
            self.isActiveStreamingSession
      else { return }
      self.initialKeyframeTask = nil
      if !self.hasRenderedFirstSampleInCurrentConnection,
         self.receivedVideoFrames == 0,
         self.isAppForegroundActive,
         self.autoReconnect,
         (!self.pendingEndpoints.isEmpty || self.canRemoteDial(expectedHostKey: self.activeHostKey))
      {
        sessionLog.notice("Watchdog stage 3 (4800ms): stalled stream with zero packets; forcing proactive reconnect")
        self.tearDownConnectionOnly(preservingReconnectBridge: true)
        self.scheduleReconnect(reason: "媒体流无响应，正在重新连接…", epoch: epoch, immediate: true)
      }
    }
  }

  private func tearDownConnectionOnly(preservingReconnectBridge: Bool = true) {
    receiveTask?.cancel()
    receiveTask = nil
    inboundContinuation?.finish()
    inboundContinuation = nil
    controlTask?.cancel()
    controlTask = nil
    reportTask?.cancel()
    reportTask = nil
    deferredLauncherTask?.cancel()
    deferredLauncherTask = nil
    initialKeyframeTask?.cancel()
    initialKeyframeTask = nil
    launchTimeoutTask?.cancel()
    launchTimeoutTask = nil
    unlockTimeoutTask?.cancel()
    unlockTimeoutTask = nil
    unlockRequestGeneration &+= 1
    isUnlocking = false
    pendingUnlockPassword = nil
    pendingUnlockSource = nil
    pendingAuthPassword = nil
    pendingSaveAuthPassword = false
    for task in closeVerificationTasks.values {
      task.cancel()
    }
    closeVerificationTasks.removeAll()
    closeVerificationFetchIDs.removeAll()
    delayedLaunchCompletionTask?.cancel()
    delayedLaunchCompletionTask = nil
    reconfigureCoalesceTask?.cancel()
    reconfigureCoalesceTask = nil
    reconfigureGateTimeoutTask?.cancel()
    reconfigureGateTimeoutTask = nil
    dockMenuTimeoutTask?.cancel()
    dockMenuTimeoutTask = nil
    cancelDockActionReconciliation()
    stopAppLibraryCalibrationLoop()
    isFetchingLauncher = false
    lastLauncherReceivedInstant = nil
    lastLauncherFetchSentInstant = nil
    launcherAppliedGeneration &+= 1
    maskEvidenceDriverTask?.cancel()
    maskEvidenceDriverTask = nil
    thumbnailRevisionCoalesceTask?.cancel()
    thumbnailRevisionCoalesceTask = nil
    maskDebugBadgeAutoHideTask?.cancel()
    maskDebugBadgeAutoHideTask = nil
    clearAppSwitchFence()
    cancelMenuActionTasksOnly()
    pendingCoalescedDisplaySize = nil
    awaitingFirstFrameDisplaySize = nil
    let dockWaiters = dockMenuWaiters
    dockMenuWaiters.removeAll()
    for (_, w) in dockWaiters {
      w.continuation.resume(returning: nil)
    }
    let barWaiters = menuBarWaiters
    menuBarWaiters.removeAll()
    for (_, cont) in barWaiters {
      cont.resume(returning: nil)
    }
    let itemWaiters = menuItemWaiters
    menuItemWaiters.removeAll()
    for (_, bucket) in itemWaiters {
      for (_, cont) in bucket {
        cont.resume(returning: nil)
      }
    }
    let clipWaiters = clipboardFetchWaiters
    clipboardFetchWaiters.removeAll()
    for (_, cont) in clipWaiters {
      cont.resume(returning: .unavailable)
    }
    let clipImageWaiters = clipboardImageFetchWaiters
    clipboardImageFetchWaiters.removeAll()
    for (_, cont) in clipImageWaiters {
      cont.resume(returning: .unavailable)
    }
    pendingRemoteClipboardImageInfo = nil
    hasSubscribedWindowSettled = false
    hasSubscribedClipboard = false
    hasSubscribedClipboardImage = false
    hasSubscribedHostFiles = false
    hasSubscribedCursorShape = false
    remoteCursorShape = nil
    activeDesktopMode = .singleApp
    lastRequestedDesktopMode = nil
    lastRequestedDesktopModeDisplay = nil
    activeAudioConfig = nil
    hasNegotiatedHighFidelityAudio = false
    hasSubscribedAuthPrompts = false
    activeAuthPrompt = nil
    isRespondingToAuthPrompt = false
    pendingAuthPromptAction = nil
    authPromptRespondTimeoutTask?.cancel()
    authPromptRespondTimeoutTask = nil
    restartingManagedService = nil
    managedServiceRestartTimeoutTask?.cancel()
    managedServiceRestartTimeoutTask = nil
    hasReceivedHostFeaturesExtension = false
    clipboardMonitor.setSessionReady(false)
    fileTransferService.handleSessionDisconnected()
    remoteCameraService.stopForSessionEnd()
    activeCameraWant = nil
    isPictureInPicturePowerSaveActive = false
    appliedEncodingScale = 1.0
    lastSentMaxBitrateBps = nil
    lastSentMaxFPS = nil
    lastSentEncodingScale = nil
    receivedVideoFrames = 0
    hasRenderedFirstSampleInCurrentConnection = false
    decodedWindowFrameReady = false
    if preservingReconnectBridge {
      if let nextEpoch = onPrepareReconnect?(), nextEpoch > 0 {
        minimumQualifyingVideoEpoch = max(minimumQualifyingVideoEpoch, nextEpoch)
      }
    } else {
      minimumQualifyingVideoEpoch = 0
      initialVideoFrameImage = nil
    }
    iconRelayBatcher.reset()
    videoSinkBox.reset()
    videoClockBox.reset()
    let prevTransportEpoch = transportEpoch
    transportEpoch &+= 1
    let conn = connection
    connection = nil
    sender.detach(maxEpoch: prevTransportEpoch)
    conn?.close()
  }

  private func resetSessionRuntimeState() {
    hostInfo = nil
    hostFeatures = []
    hasReceivedHostFeaturesExtension = false
    activeEndpoint = nil
    currentDialingEndpoint = nil
    activePeerIP = nil
    carrier = nil
    rttMs = 0
    pathKind = .unknown
    routeSource = nil
    dialPhase = .idle
    lastHandshakeDurationMs = nil
    isSameTailnetUser = false
    lastConnectionRaceReport = nil
    currentDialOrigin = .direct
    displaySize = nil
    committedDisplaySize = nil
    reconfigurationCommitCount = 0
    reconfigurationTimeoutCount = 0
    reconfigurationSuppressedCount = 0
    recentReconfigCommitInstants.removeAll()
    reconfigurationTimeoutCount = 0
    pendingCoalescedDisplaySize = nil
    awaitingFirstFrameDisplaySize = nil
    streamQuality = nil
    controller = .nobody
    showsWindow = false
    activeWindow = nil
    activeAppPath = nil
    pendingClosingWindows.removeAll()
    pendingCloseOrder.removeAll()
    closingActiveWindowID = nil
    for task in closeVerificationTasks.values {
      task.cancel()
    }
    closeVerificationTasks.removeAll()
    closeVerificationFetchIDs.removeAll()
    hasNoDisplayableWindowAfterClose = false
    latestToastEvent = nil
    loadingDockMenuPath = nil
    activeDockMenuPath = nil
    activeDockMenuItems = nil
    pendingDockMenuRequest = nil
    dockMenuRequestGeneration &+= 1
    cancelMenuActionLoadingHUD()
    cancelTransitionMaskImmediately()
    latestDecodedFrameSize = nil
    isMaskDebugBadgeVisible = false
    hasSubscribedWindowSettled = false
    hasSubscribedClipboard = false
    hasSubscribedClipboardImage = false
    hasSubscribedHostFiles = false
    hasSubscribedCursorShape = false
    remoteCursorShape = nil
    activeDesktopMode = .singleApp
    preferredBuiltInDesktopMode = .singleApp
    lastRequestedDesktopMode = nil
    lastRequestedDesktopModeDisplay = nil
    activeAudioConfig = nil
    hasNegotiatedHighFidelityAudio = false
    hasSubscribedAuthPrompts = false
    activeAuthPrompt = nil
    isRespondingToAuthPrompt = false
    pendingAuthPromptAction = nil
    latestAuthPromptOutcome = nil
    authPromptRespondTimeoutTask?.cancel()
    authPromptRespondTimeoutTask = nil
    restartingManagedService = nil
    latestManagedServiceRestartEvent = nil
    managedServiceRestartTimeoutTask?.cancel()
    managedServiceRestartTimeoutTask = nil
    awaitingHostSelfRestartReconnect = false
    hostSelfRestartFallbackTask?.cancel()
    hostSelfRestartFallbackTask = nil
    remoteClipboardText = nil
    remoteClipboardImage = nil
    pendingRemoteClipboardImageInfo = nil
    lastSentClipboardImageSHA256 = nil
    lastAppliedRemoteClipboardImageID = nil
    clipboardMonitor.setSessionReady(false)
    fileTransferService.handleSessionDisconnected()
    lockedUser = nil
    unlockError = nil
    unlockTimeoutTask?.cancel()
    unlockTimeoutTask = nil
    unlockRequestGeneration &+= 1
    isUnlocking = false
    pendingUnlockPassword = nil
    pendingUnlockSource = nil
    pendingAuthPassword = nil
    pendingSaveAuthPassword = false
    launcher = nil
    launcherUpdatedAt = nil
    launcherRevision = 0
    isFetchingLauncher = false
    lastLauncherReceivedInstant = nil
    lastLauncherFetchSentInstant = nil
    launcherAppliedGeneration &+= 1
    cancelDockActionReconciliation()
    stopAppLibraryCalibrationLoop()
    if cachedIconsHostKey != activeHostKey {
      appIcons = [:]
      windowThumbnails = [:]
      iconCache.clearWindowThumbnails()
      if let activeHostKey, !activeHostKey.isEmpty {
        cachedIconsHostKey = activeHostKey
      }
    }
    awaitingWindowAppName = nil
    launchingAppPath = nil
    launchStartedAt = nil
    isWindowTransitionCurtainVisible = false
    launchState = .idle
    pendingLaunchAppPath = nil
    pendingLaunchWasOpenApp = false
    launchPreviousActiveWindowID = nil
    minimumQualifyingVideoEpoch = 0
    pendingLaunchWindowID = nil
    windowBeforePendingLaunch = nil
    windowIDsBeforeLaunch = []
    clearAppSwitchFence()
    appSwitchGeneration &+= 1
    isAutoReconnecting = false
    reconnectDialTarget = nil
    recoveryState.finish()
    menuBar = nil
    fetchedMenus = [:]
    loadingMenuIndices = []
    menuError = nil
    touchBarPID = nil
    touchBarItems = []
    textInputState = nil
    textInputEventSequence = 0
    lastTextInputEventKind = .none
    bottleMessage = nil
    receivedVideoFrames = 0
    initialVideoFrameImage = nil
    decodedWindowFrameReady = false
    lastBannerMessage = nil
    liveDecodeFPS = 0
    liveDisplayFPS = 0
    liveBitrateKbps = 0
    liveAudioJitterStats = nil
    ttffMs = nil
    loggedFirstSampleMilestones = false
    passkeyExchange = nil
    pendingPasswordUser = nil
    metrics.reset()
    streamQualityMonitor.reset()
    adaptiveQualityController.reset(dataSaverEnabled: adaptiveDataSaverEnabled)
    isPictureInPicturePowerSaveActive = false
    appliedEncodingScale = 1.0
    activeCameraWant = nil
    lastSentMaxBitrateBps = nil
    lastSentMaxFPS = nil
    lastSentEncodingScale = nil
    videoSinkBox.reset()
    videoClockBox.reset()
  }

  private func platformIndex(_ platform: HostPlatform) -> Int {
    switch platform {
    case .macos: 0
    case .windows: 1
    case .linux: 2
    }
  }

  private func describeCodeRejection(_ reason: CodeRejection) -> String {
    switch reason {
    case .wrong: "配对码错误，请核对 Mac 上最新显示的 6 位数字后重试。"
    case .tooSoon: "请等待上一轮校验完成或 1 秒后再试。"
    }
  }

  private func describeAuthFailure(_ reason: AuthenticationFailure) -> String {
    switch reason {
    case .pairingClosed:
      "Mac 配对窗口未打开，请在 Mac 菜单栏 Pinnace Host 中点击「添加新设备」后重试。"
    case .wrongPassword:
      "Mac 登录密码错误。"
    case .tooManyAttempts:
      "失败次数过多，请稍后重新打开 Mac 配对窗口后再试。"
    case .denied:
      "Mac 拒绝了本次认证请求。"
    }
  }

  internal var currentSessionEpochForTesting: UInt64 { sessionEpoch }
  internal var currentTransportEpochForTesting: UInt64 { transportEpoch }
  internal var currentDialGenerationForTesting: UInt64 { dialGeneration }
  internal var autoReconnectEnabledForTesting: Bool { autoReconnect }
  internal var activeConnectionForTesting: (any PinnaceConnectionProtocol)? { connection }

  internal func triggerHandleTransportEndedForTesting(
    error: Error,
    epoch: UInt64? = nil,
    transportEpoch: UInt64
  ) {
    handleTransportEnded(
      error: error,
      epoch: epoch ?? sessionEpoch,
      transportEpoch: transportEpoch
    )
  }

  internal func handleControlResponseForTesting(_ response: ControlResponse) {
    handleControlResponse(response, epoch: sessionEpoch)
  }

  internal func handleControlResponseWithEpochForTesting(_ response: ControlResponse, epoch: UInt64) {
    handleControlResponse(response, epoch: epoch)
  }

  internal var sessionEpochForTesting: UInt64 { sessionEpoch }

  internal func handleBottleMessageForTesting(_ text: String?) {
    handleBottleMessage(text, epoch: sessionEpoch)
  }

  internal func handleBlobForTesting(_ blob: Blob) {
    handleInboundBlob(blob, epoch: sessionEpoch)
  }

  internal func applyEffectiveStreamControlForTesting() {
    applyEffectiveStreamControl()
  }

  internal func setStateForTesting(_ newState: State, activeHostKey: String? = nil) {
    if let activeHostKey {
      self.activeHostKey = activeHostKey
    }
    self.state = newState
    clipboardMonitor.setSessionReady(isActiveStreamingSession)
  }

  internal func setHostInfoForTesting(_ info: HostInfo?) {
    self.hostInfo = info
    self.hostFeatures = Set(info?.features ?? [])
    if !supportsTouchBar {
      self.touchBarPID = nil
      self.touchBarItems = []
    }
  }

  internal func setInitialVideoFrameImageForTesting(_ image: UIImage?, windowReady: Bool = true) {
    self.initialVideoFrameImage = image
    self.decodedWindowFrameReady = (image != nil) && windowReady
  }

  internal func setLaunchPendingForTesting(
    appPath: String,
    displayName: String,
    existingWindowIDs: Set<UInt32> = [],
    showsWindow: Bool = false
  ) {
    state = .streaming
    controller = .you
    self.showsWindow = showsWindow
    pendingLaunchAppPath = appPath
    pendingLaunchWasOpenApp = true
    launchingAppPath = appPath
    windowIDsBeforeLaunch = existingWindowIDs
    launchState = .launching(targetKey: appPath, displayName: displayName)
  }

  #if DEBUG
  private func holdForDebugLaunchDelayIfNeeded(epoch: UInt64) -> Bool {
    guard debugLaunchDelayMs > 0 else { return false }
    if delayedLaunchCompletionTask == nil {
      let elapsedMs = (launchStartedAt.map { Date().timeIntervalSince($0) } ?? 0) * 1000.0
      let remainingMs = max(50, Int((Double(debugLaunchDelayMs) - elapsedMs).rounded()))
      delayedLaunchCompletionTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(remainingMs))
        guard let self, !Task.isCancelled, self.sessionEpoch == epoch else { return }
        self.delayedLaunchCompletionTask = nil
        self.debugLaunchDelayMs = 0
        if case .launching = self.launchState {
          self.completePendingLaunch()
        } else if self.awaitingWindowAppName != nil {
          self.completePendingLaunch()
        }
      }
    }
    return true
  }

  internal func setPreviewLaunchingForTesting(appPath: String?, displayName: String) {
    launchingAppPath = appPath
    launchStartedAt = .now
    launchState = .launching(targetKey: appPath ?? displayName, displayName: displayName)
  }

  internal func clearPreviewLaunchingForTesting() {
    launchingAppPath = nil
    launchStartedAt = nil
    isWindowTransitionCurtainVisible = false
    launchState = .idle
  }
  #endif

  private func resolveAppPath(pid: Int32, appName: String?) -> String? {
    if let winMatch = launcher?.windows.first(where: { $0.pid == pid && !($0.appPath ?? "").isEmpty }) {
      return winMatch.appPath
    }
    let trimmedName = appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !trimmedName.isEmpty {
      if let dockMatch = launcher?.dock.first(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) {
        return dockMatch.path
      }
      if let appMatch = launcher?.apps.first(where: {
        $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame
          || $0.fileName.caseInsensitiveCompare(trimmedName) == .orderedSame
      }) {
        return appMatch.path
      }
    }
    return nil
  }

  private func resolveAppName(forPath path: String) -> String {
    if let dock = launcher?.dock.first(where: { $0.path == path }), !dock.name.isEmpty {
      return dock.name
    }
    if let app = launcher?.apps.first(where: { $0.path == path }), !app.name.isEmpty {
      return app.name
    }
    return Self.resolvedDisplayName(nil, fallbackPath: path)
  }

  private func hydrateCachedLauncherIfAvailable(for hostKey: String?) {
    guard let hostKey, !hostKey.isEmpty else { return }
    if cachedIconsHostKey != hostKey {
      appIcons = [:]
      windowThumbnails = [:]
      iconCache.clearWindowThumbnails()
      cachedIconsHostKey = hostKey
    }
    let capturedGen = launcherAppliedGeneration
    if launcher == nil, launcherUpdatedAt == nil, let cached = iconCache.cachedLauncherContents(for: hostKey) {
      launcher = Self.deduplicateLauncherContents(cached, iconCache: iconCache, hostKey: hostKey)
    }
    let epoch = sessionEpoch
    iconCache.preloadHostLauncherCache(
      for: hostKey,
      onLauncherLoaded: { [weak self] cached in
        Task { @MainActor [weak self] in
          guard let self,
                self.sessionEpoch == epoch,
                self.activeHostKey == hostKey,
                self.launcherAppliedGeneration == capturedGen
          else { return }
          if self.launcher == nil, self.launcherUpdatedAt == nil {
            self.launcher = Self.deduplicateLauncherContents(cached, iconCache: self.iconCache, hostKey: hostKey)
          }
        }
      },
      onAssetsWarmed: { [weak self] in
        Task { @MainActor [weak self] in
          self?.scheduleThumbnailRevisionBump(epoch: epoch)
        }
      }
    )
  }

  private func scheduleThumbnailRevisionBump(epoch: UInt64) {
    guard sessionEpoch == epoch, thumbnailRevisionCoalesceTask == nil else { return }
    thumbnailRevisionCoalesceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(120))
      guard let self, !Task.isCancelled else { return }
      self.thumbnailRevisionCoalesceTask = nil
      guard self.sessionEpoch == epoch else { return }
      self.thumbnailRevision &+= 1
    }
  }

  private struct DeduplicationCandidate {
    let rawPath: String
    let canonicalPath: String
    let name: String
    let normalizedName: String
    let fileName: String
    let bundleToken: String
    let isRunning: Bool
    let isInDock: Bool
    let dockOrder: Int?
    let dockBadge: String?
    let directoryPriorityRank: Int
  }

  @MainActor
  private struct LauncherDeduplicator {
    let runningPaths: Set<String>
    let iconCache: LauncherIconCache?
    let resolvedHostKey: String
    var iconBytesByCanonicalPath: [String: Data] = [:]
    var clusters: [DeduplicationCandidate] = []

    mutating func cachedIconBytes(forRawPath rawPath: String, canonical: String) -> Data? {
      if let hit = iconBytesByCanonicalPath[canonical] {
        return hit
      }
      guard let iconCache, !resolvedHostKey.isEmpty,
            let bytes = iconCache.cachedRawPNG(forPath: rawPath, hostKey: resolvedHostKey)
      else {
        return nil
      }
      iconBytesByCanonicalPath[canonical] = bytes
      return bytes
    }

    func makeCandidate(
      rawPath: String,
      name: String,
      fileName: String,
      isInDock: Bool,
      dockOrder: Int?,
      dockBadge: String?,
      extraRunning: Bool
    ) -> DeduplicationCandidate {
      let canonical = PinnaceSessionClient.canonicalAppPath(rawPath)
      let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
      let resolvedName = trimmedName.isEmpty ? PinnaceSessionClient.bundleBaseName(forPath: rawPath) : trimmedName
      let resolvedFileName = fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? PinnaceSessionClient.bundleBaseName(forPath: rawPath)
        : fileName.trimmingCharacters(in: .whitespacesAndNewlines)
      return DeduplicationCandidate(
        rawPath: rawPath,
        canonicalPath: canonical,
        name: resolvedName,
        normalizedName: PinnaceSessionClient.normalizedAppDisplayName(resolvedName),
        fileName: resolvedFileName,
        bundleToken: PinnaceSessionClient.normalizedBundleToken(fileName: resolvedFileName, path: rawPath),
        isRunning: extraRunning || runningPaths.contains(canonical),
        isInDock: isInDock,
        dockOrder: dockOrder,
        dockBadge: dockBadge,
        directoryPriorityRank: PinnaceSessionClient.directoryPriorityRank(canonicalPath: canonical)
      )
    }

    func isBetterCandidate(_ lhs: DeduplicationCandidate, than rhs: DeduplicationCandidate) -> Bool {
      if lhs.isRunning != rhs.isRunning { return lhs.isRunning }
      if lhs.isInDock != rhs.isInDock { return lhs.isInDock }
      if lhs.directoryPriorityRank != rhs.directoryPriorityRank {
        return lhs.directoryPriorityRank < rhs.directoryPriorityRank
      }
      if lhs.rawPath.count != rhs.rawPath.count {
        return lhs.rawPath.count < rhs.rawPath.count
      }
      return lhs.canonicalPath < rhs.canonicalPath
    }

    mutating func areSameApp(_ lhs: DeduplicationCandidate, _ rhs: DeduplicationCandidate) -> Bool {
      if lhs.canonicalPath == rhs.canonicalPath {
        return true
      }
      guard !lhs.normalizedName.isEmpty, lhs.normalizedName == rhs.normalizedName else {
        return false
      }
      if !lhs.bundleToken.isEmpty, !rhs.bundleToken.isEmpty {
        if lhs.bundleToken == rhs.bundleToken {
          return true
        }
        if lhs.bundleToken.count >= 3, rhs.bundleToken.count >= 3,
           (lhs.bundleToken.contains(rhs.bundleToken) || rhs.bundleToken.contains(lhs.bundleToken))
        {
          return true
        }
      }
      if PinnaceSessionClient.normalizedAppDisplayName(lhs.fileName) == lhs.normalizedName
        || PinnaceSessionClient.normalizedAppDisplayName(rhs.fileName) == rhs.normalizedName
      {
        return true
      }
      if lhs.directoryPriorityRank == 4 || rhs.directoryPriorityRank == 4 {
        return true
      }
      let lhsIsSystem = lhs.canonicalPath.hasPrefix("/system/applications/")
      let rhsIsSystem = rhs.canonicalPath.hasPrefix("/system/applications/")
      if !lhsIsSystem && !rhsIsSystem,
         (lhs.canonicalPath.contains("/applications/") || rhs.canonicalPath.contains("/applications/"))
      {
        return true
      }
      if lhsIsSystem && rhsIsSystem {
        return true
      }
      if let lhsIcon = cachedIconBytes(forRawPath: lhs.rawPath, canonical: lhs.canonicalPath),
         let rhsIcon = cachedIconBytes(forRawPath: rhs.rawPath, canonical: rhs.canonicalPath),
         lhsIcon == rhsIcon
      {
        return true
      }
      return false
    }

    mutating func mergeIntoClusters(_ incoming: DeduplicationCandidate) {
      var matchIndex: Int?
      for idx in clusters.indices {
        let candidate = clusters[idx]
        if areSameApp(candidate, incoming) {
          matchIndex = idx
          break
        }
      }
      if let matchIndex {
        let existing = clusters[matchIndex]
        let winner = isBetterCandidate(incoming, than: existing) ? incoming : existing
        let loser = isBetterCandidate(incoming, than: existing) ? existing : incoming
        let mergedName = winner.name.isEmpty ? loser.name : winner.name
        let mergedFileName = winner.fileName.isEmpty ? loser.fileName : winner.fileName
        let mergedDockOrder: Int? = switch (existing.dockOrder, incoming.dockOrder) {
        case (.some(let a), .some(let b)): min(a, b)
        case (.some(let a), .none): a
        case (.none, .some(let b)): b
        case (.none, .none): nil
        }
        clusters[matchIndex] = DeduplicationCandidate(
          rawPath: winner.rawPath,
          canonicalPath: winner.canonicalPath,
          name: mergedName,
          normalizedName: PinnaceSessionClient.normalizedAppDisplayName(mergedName),
          fileName: mergedFileName,
          bundleToken: PinnaceSessionClient.normalizedBundleToken(fileName: mergedFileName, path: winner.rawPath),
          isRunning: existing.isRunning || incoming.isRunning,
          isInDock: existing.isInDock || incoming.isInDock,
          dockOrder: mergedDockOrder,
          dockBadge: existing.dockBadge ?? incoming.dockBadge,
          directoryPriorityRank: winner.directoryPriorityRank
        )
      } else {
        clusters.append(incoming)
      }
    }
  }

  /// Deterministically deduplicates redundant app entries (e.g. duplicate `/Applications` + `~/Applications` + alias/wrapper
  /// bundles with the same display name such as 「百度网盘」) while preserving distinct apps and original winning paths.
  public static func deduplicateLauncherContents(
    _ contents: LauncherContents,
    iconCache: LauncherIconCache? = nil,
    hostKey: String? = nil
  ) -> LauncherContents {
    let runningPaths = Set(
      contents.windows.compactMap { win -> String? in
        guard let path = win.appPath, !path.isEmpty else { return nil }
        return canonicalAppPath(path)
      }
    ).union(contents.dock.filter(\.isRunning).map { canonicalAppPath($0.path) })

    var deduplicator = LauncherDeduplicator(
      runningPaths: runningPaths,
      iconCache: iconCache,
      resolvedHostKey: hostKey ?? ""
    )
    deduplicator.clusters.reserveCapacity(contents.dock.count + contents.apps.count)

    for (index, dock) in contents.dock.enumerated() {
      guard !dock.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
      deduplicator.mergeIntoClusters(
        deduplicator.makeCandidate(
          rawPath: dock.path,
          name: dock.name,
          fileName: bundleBaseName(forPath: dock.path),
          isInDock: true,
          dockOrder: index,
          dockBadge: dock.badge,
          extraRunning: dock.isRunning
        )
      )
    }

    for app in contents.apps {
      guard !app.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
      deduplicator.mergeIntoClusters(
        deduplicator.makeCandidate(
          rawPath: app.path,
          name: app.name,
          fileName: app.fileName,
          isInDock: false,
          dockOrder: nil,
          dockBadge: nil,
          extraRunning: false
        )
      )
    }

    let dedupedDock: [DockApp] = deduplicator.clusters
      .filter { $0.isInDock && $0.dockOrder != nil }
      .sorted { ($0.dockOrder ?? 0) < ($1.dockOrder ?? 0) }
      .map { entry in
        DockApp(
          path: entry.rawPath,
          name: entry.name,
          isRunning: entry.isRunning,
          badge: entry.dockBadge
        )
      }

    let dedupedApps: [LauncherApp] = deduplicator.clusters
      .map { entry in
        LauncherApp(
          path: entry.rawPath,
          name: entry.name,
          fileName: entry.fileName
        )
      }
      .sorted {
        $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }

    return LauncherContents(
      windows: contents.windows,
      dock: dedupedDock,
      apps: dedupedApps,
      notice: contents.notice
    )
  }

  private static func canonicalAppPath(_ rawPath: String) -> String {
    var trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.count > 1 && trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    var standardized = (trimmed as NSString).standardizingPath
    let dataPrefix = "/System/Volumes/Data/"
    if standardized.hasPrefix(dataPrefix) {
      standardized = "/" + String(standardized.dropFirst(dataPrefix.count))
    }
    return standardized.lowercased()
  }

  private static func normalizedAppDisplayName(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping
      .lowercased()
  }

  private static func normalizedBundleToken(fileName: String, path: String) -> String {
    let base = fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? bundleBaseName(forPath: path)
      : fileName.trimmingCharacters(in: .whitespacesAndNewlines)
    var token = base.precomposedStringWithCanonicalMapping.lowercased()
    if token.hasSuffix(".app") {
      token.removeLast(4)
    }
    let suffixes = ["_universal", "-universal", "_macos", "-macos", " macos", "_arm64", "_x86_64", "_mac", "-mac", " mac", " copy"]
    var trimmedSuffix = true
    while trimmedSuffix {
      trimmedSuffix = false
      for suffix in suffixes where token.hasSuffix(suffix) {
        token.removeLast(suffix.count)
        trimmedSuffix = true
      }
    }
    let scalars = token.unicodeScalars.filter { scalar in
      CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value)
    }
    var cleaned = String(String.UnicodeScalarView(scalars))
    while let last = cleaned.last, last.isNumber {
      cleaned.removeLast()
    }
    return cleaned
  }

  private static func directoryPriorityRank(canonicalPath: String) -> Int {
    if canonicalPath.contains(".app/contents/") {
      return 4
    }
    if canonicalPath.hasPrefix("/applications/") {
      let rest = canonicalPath.dropFirst("/applications/".count)
      return rest.contains("/") ? 2 : 0
    }
    if canonicalPath.hasPrefix("/system/applications/") {
      return 1
    }
    if canonicalPath.contains("/applications/") {
      return 2
    }
    return 3
  }

  private static func bundleBaseName(forPath path: String) -> String {
    let last = (path as NSString).lastPathComponent
    if last.hasSuffix(".app") {
      return String(last.dropLast(4))
    }
    return last
  }

  private func describeConnectionError(_ error: Error?) -> String {
    guard let error else { return "无法连接到 Mac。" }
    return error.localizedDescription
  }
}
