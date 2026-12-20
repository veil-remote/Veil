import CoreGraphics
import Foundation
import Observation
import os
import PinnaceProtocol

/// UserDefaults keys and helpers for Line 2 stream quality, HUD, and remote camera settings.
public enum StreamQualityPreferences {
  public static let hudEnabledKey = "veil.stream.qualityHUDEnabled"
  public static let adaptiveQualityEnabledKey = "veil.stream.adaptiveQualityEnabled"
  public static let remoteCameraEnabledKey = "veil.camera.remoteCaptureEnabled"
  public static let remoteCameraPositionKey = "veil.camera.preferredPosition"

  public static func isHUDEnabled(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: hudEnabledKey)
  }

  public static func isAdaptiveQualityEnabled(defaults: UserDefaults = .standard) -> Bool {
    if defaults.object(forKey: adaptiveQualityEnabledKey) == nil {
      return true
    }
    return defaults.bool(forKey: adaptiveQualityEnabledKey)
  }

  public static func isRemoteCameraEnabled(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: remoteCameraEnabledKey)
  }
}

/// Overall link and decode health classification used by the stream quality HUD and diagnostics.
public enum StreamQualityHealth: String, Sendable, Equatable {
  case good
  case fair
  case poor
  case powerSave
}

/// Point-in-time snapshot of live stream metrics sampled at 1–2 Hz without blocking the 120 Hz UI thread.
public struct StreamQualitySnapshot: Sendable, Equatable {
  public let rttMs: UInt32
  public let queueDelayMs: Int
  public let jitterMs: Double
  public let bitrateKbps: Double
  public let decodeFPS: Double
  public let packetsInWindow: Int
  public let recentDroppedFrames: Int
  public let recentNeedsKeyframe: Int
  public let recentRendererFlushes: Int
  public let totalDroppedFrames: Int
  public let totalStutterEvents: Int
  public let pipThrottledFrames: Int
  public let carrier: TransportCarrier?
  public let hostQuality: StreamQuality?
  public let adaptiveTierName: String?
  public let isAdaptiveDegraded: Bool
  public let appliedMaxBitrateBps: Int?
  public let isPiPPowerSaving: Bool
  public let health: StreamQualityHealth

  public init(
    rttMs: UInt32,
    queueDelayMs: Int,
    jitterMs: Double,
    bitrateKbps: Double,
    decodeFPS: Double,
    packetsInWindow: Int,
    recentDroppedFrames: Int,
    recentNeedsKeyframe: Int,
    recentRendererFlushes: Int,
    totalDroppedFrames: Int,
    totalStutterEvents: Int,
    pipThrottledFrames: Int,
    carrier: TransportCarrier?,
    hostQuality: StreamQuality?,
    adaptiveTierName: String?,
    isAdaptiveDegraded: Bool,
    appliedMaxBitrateBps: Int?,
    isPiPPowerSaving: Bool,
    health: StreamQualityHealth
  ) {
    self.rttMs = rttMs
    self.queueDelayMs = queueDelayMs
    self.jitterMs = jitterMs
    self.bitrateKbps = bitrateKbps
    self.decodeFPS = decodeFPS
    self.packetsInWindow = packetsInWindow
    self.recentDroppedFrames = recentDroppedFrames
    self.recentNeedsKeyframe = recentNeedsKeyframe
    self.recentRendererFlushes = recentRendererFlushes
    self.totalDroppedFrames = totalDroppedFrames
    self.totalStutterEvents = totalStutterEvents
    self.pipThrottledFrames = pipThrottledFrames
    self.carrier = carrier
    self.hostQuality = hostQuality
    self.adaptiveTierName = adaptiveTierName
    self.isAdaptiveDegraded = isAdaptiveDegraded
    self.appliedMaxBitrateBps = appliedMaxBitrateBps
    self.isPiPPowerSaving = isPiPPowerSaving
    self.health = health
  }

  public static let empty = StreamQualitySnapshot(
    rttMs: 0,
    queueDelayMs: 0,
    jitterMs: 0,
    bitrateKbps: 0,
    decodeFPS: 0,
    packetsInWindow: 0,
    recentDroppedFrames: 0,
    recentNeedsKeyframe: 0,
    recentRendererFlushes: 0,
    totalDroppedFrames: 0,
    totalStutterEvents: 0,
    pipThrottledFrames: 0,
    carrier: nil,
    hostQuality: nil,
    adaptiveTierName: nil,
    isAdaptiveDegraded: false,
    appliedMaxBitrateBps: nil,
    isPiPPowerSaving: false,
    health: .good
  )

  /// Display latency: QUIC RTT when available (> 0), otherwise relative one-way queue delay, or "<1ms".
  public var latencyDisplayText: String {
    if rttMs > 0 {
      return "\(rttMs)ms"
    }
    if queueDelayMs > 0 {
      return "\(queueDelayMs)ms"
    }
    return "<1ms"
  }

  /// Display bitrate formatted compactly for single-line HUD rendering (`4.2M` / `680K`).
  public var bitrateDisplayText: String {
    if bitrateKbps >= 1000 {
      return String(format: "%.1fM", bitrateKbps / 1000.0)
    }
    return String(format: "%.0fK", max(0, bitrateKbps))
  }

  /// Display decoded/rendered FPS (`60fps`).
  public var fpsDisplayText: String {
    String(format: "%.0ffps", max(0, decodeFPS))
  }

  /// Compact single-line HUD capsule summary (`18ms · 4.2M · 60fps`).
  public var compactSummaryLine: String {
    let base = "\(latencyDisplayText) · \(bitrateDisplayText) · \(fpsDisplayText)"
    if isPiPPowerSaving {
      return "\(base) · 1fps省电"
    }
    if isAdaptiveDegraded, let tier = adaptiveTierName, !tier.isEmpty {
      return "\(base) · \(tier)"
    }
    return base
  }
}

/// Low-overhead lock-protected packet & decode metric collector shared across receive/decode threads.
public final class StreamQualityCollector: @unchecked Sendable {
  private struct PacketWindowSample {
    let timeUs: UInt64
    let bytes: Int
  }

  private struct State {
    var recentPackets: [PacketWindowSample] = []
    var recentDecodedFrameTimesUs: [UInt64] = []
    var latestRttMs: UInt32 = 0
    var minClockOffsetUs: Int64?
    var minOffsetEstablishedAtUs: UInt64 = 0
    var lastQueueDelayMs: Int = 0
    var lastArrivalUs: UInt64?
    var lastSentAtUs: UInt64?
    var jitterUs: Double = 0

    var totalDroppedFrames: Int = 0
    var totalNeedsKeyframe: Int = 0
    var totalRendererFlushes: Int = 0
    var totalStutterEvents: Int = 0
    var pipThrottledFrames: Int = 0

    var lastSnapshotDroppedFrames: Int = 0
    var lastSnapshotNeedsKeyframe: Int = 0
    var lastSnapshotRendererFlushes: Int = 0

    var hostQuality: StreamQuality?
    var adaptiveTierName: String?
    var isAdaptiveDegraded: Bool = false
    var appliedMaxBitrateBps: Int?
    var isPiPPowerSaving: Bool = false
  }

  private let lock = OSAllocatedUnfairLock(initialState: State())
  private static let rollingWindowUs: UInt64 = 1_000_000
  private static let baselineRefreshIntervalUs: UInt64 = 30_000_000
  private static let activeStreamJitterGapLimitUs: UInt64 = 250_000
  private static let slowDecodeThresholdUs: UInt64 = 18_000

  public init() {}

  public static func monotonicNowUs() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000
  }

  /// Records an arriving video packet from the transport receive loop.
  public func recordPacketArrival(
    bytes: Int,
    sentAtUs: UInt64,
    rttMs: UInt32,
    nowUs: UInt64 = StreamQualityCollector.monotonicNowUs()
  ) {
    let clampedBytes = max(0, bytes)
    lock.withLock { state in
      state.latestRttMs = rttMs
      state.recentPackets.append(PacketWindowSample(timeUs: nowUs, bytes: clampedBytes))
      prunePacketsLocked(&state, nowUs: nowUs)

      // Relative one-way queue delay against the minimum observed clock offset.
      let rawOffset = Int64(bitPattern: nowUs) &- Int64(bitPattern: sentAtUs)
      if let baseline = state.minClockOffsetUs {
        let baselineExpired = nowUs >= state.minOffsetEstablishedAtUs
          && (nowUs - state.minOffsetEstablishedAtUs) >= Self.baselineRefreshIntervalUs
        if rawOffset < baseline || baselineExpired {
          state.minClockOffsetUs = rawOffset
          state.minOffsetEstablishedAtUs = nowUs
          state.lastQueueDelayMs = 0
        } else {
          state.lastQueueDelayMs = max(0, Int((rawOffset - baseline) / 1000))
        }
      } else {
        state.minClockOffsetUs = rawOffset
        state.minOffsetEstablishedAtUs = nowUs
        state.lastQueueDelayMs = 0
      }

      // RFC 3550 EWMA inter-arrival jitter; skip idle static-screen gaps >= 250ms so static Mac screens
      // do not artificially spike jitter and cause false adaptive quality downgrades.
      if let prevArrival = state.lastArrivalUs,
         let prevSent = state.lastSentAtUs,
         nowUs >= prevArrival,
         sentAtUs >= prevSent
      {
        let arrivalDelta = nowUs - prevArrival
        let sentDelta = sentAtUs - prevSent
        if arrivalDelta < Self.activeStreamJitterGapLimitUs && sentDelta < Self.activeStreamJitterGapLimitUs {
          let transitDiff = abs(Int64(arrivalDelta) - Int64(sentDelta))
          state.jitterUs += (Double(transitDiff) - state.jitterUs) / 16.0
        }
      }
      state.lastArrivalUs = nowUs
      state.lastSentAtUs = sentAtUs
    }
  }

  /// Records a cleanly decoded and enqueued video sample from the decode pipeline.
  public func recordDecodedFrame(
    dimensions: CGSize,
    decodeEnqueueUs: UInt64,
    isKeyframe: Bool,
    nowUs: UInt64 = StreamQualityCollector.monotonicNowUs()
  ) {
    _ = dimensions
    _ = isKeyframe
    lock.withLock { state in
      state.recentDecodedFrameTimesUs.append(nowUs)
      pruneDecodedFramesLocked(&state, nowUs: nowUs)
      if decodeEnqueueUs >= Self.slowDecodeThresholdUs {
        state.totalStutterEvents += 1
      }
    }
  }

  public func recordFrameDrop() {
    lock.withLock { state in
      state.totalDroppedFrames += 1
      state.totalStutterEvents += 1
    }
  }

  public func recordNeedsKeyframe() {
    lock.withLock { state in
      state.totalNeedsKeyframe += 1
    }
  }

  public func recordRendererFlush() {
    lock.withLock { state in
      state.totalRendererFlushes += 1
      state.totalStutterEvents += 1
    }
  }

  public func recordPiPThrottledFrame() {
    lock.withLock { state in
      state.pipThrottledFrames += 1
    }
  }

  public func recordHostQuality(_ quality: StreamQuality) {
    lock.withLock { state in
      state.hostQuality = quality
    }
  }

  public func recordAdaptiveState(
    tierName: String?,
    isDegraded: Bool,
    appliedMaxBitrateBps: Int?,
    isPiPPowerSaving: Bool
  ) {
    lock.withLock { state in
      state.adaptiveTierName = tierName
      state.isAdaptiveDegraded = isDegraded
      state.appliedMaxBitrateBps = appliedMaxBitrateBps
      state.isPiPPowerSaving = isPiPPowerSaving
    }
  }

  public func reset() {
    lock.withLock { state in
      state = State()
    }
  }

  /// Produces a snapshot and computes per-sampling-interval deltas for drop/keyframe/flush counters.
  public func takeSnapshot(
    carrier: TransportCarrier?,
    fallbackRttMs: UInt32,
    nowUs: UInt64 = StreamQualityCollector.monotonicNowUs()
  ) -> StreamQualitySnapshot {
    lock.withLock { state in
      prunePacketsLocked(&state, nowUs: nowUs)
      pruneDecodedFramesLocked(&state, nowUs: nowUs)

      let effectiveRtt = state.latestRttMs > 0 ? state.latestRttMs : fallbackRttMs
      let windowBytes = state.recentPackets.reduce(0) { $0 + $1.bytes }
      let bitrateKbps = Double(windowBytes) * 8.0 / 1000.0
      let decodeFPS = Double(state.recentDecodedFrameTimesUs.count)
      let jitterMs = state.jitterUs / 1000.0

      let droppedDelta = max(0, state.totalDroppedFrames - state.lastSnapshotDroppedFrames)
      let keyframeDelta = max(0, state.totalNeedsKeyframe - state.lastSnapshotNeedsKeyframe)
      let flushDelta = max(0, state.totalRendererFlushes - state.lastSnapshotRendererFlushes)

      state.lastSnapshotDroppedFrames = state.totalDroppedFrames
      state.lastSnapshotNeedsKeyframe = state.totalNeedsKeyframe
      state.lastSnapshotRendererFlushes = state.totalRendererFlushes

      let health = Self.classifyHealth(
        rttMs: effectiveRtt,
        queueDelayMs: state.lastQueueDelayMs,
        jitterMs: jitterMs,
        packetsInWindow: state.recentPackets.count,
        recentDroppedFrames: droppedDelta,
        recentNeedsKeyframe: keyframeDelta,
        recentRendererFlushes: flushDelta,
        isAdaptiveDegraded: state.isAdaptiveDegraded,
        isPiPPowerSaving: state.isPiPPowerSaving
      )

      return StreamQualitySnapshot(
        rttMs: effectiveRtt,
        queueDelayMs: state.lastQueueDelayMs,
        jitterMs: jitterMs,
        bitrateKbps: bitrateKbps,
        decodeFPS: decodeFPS,
        packetsInWindow: state.recentPackets.count,
        recentDroppedFrames: droppedDelta,
        recentNeedsKeyframe: keyframeDelta,
        recentRendererFlushes: flushDelta,
        totalDroppedFrames: state.totalDroppedFrames,
        totalStutterEvents: state.totalStutterEvents,
        pipThrottledFrames: state.pipThrottledFrames,
        carrier: carrier,
        hostQuality: state.hostQuality,
        adaptiveTierName: state.adaptiveTierName,
        isAdaptiveDegraded: state.isAdaptiveDegraded,
        appliedMaxBitrateBps: state.appliedMaxBitrateBps,
        isPiPPowerSaving: state.isPiPPowerSaving,
        health: health
      )
    }
  }

  private func prunePacketsLocked(_ state: inout State, nowUs: UInt64) {
    let cutoff = nowUs >= Self.rollingWindowUs ? (nowUs - Self.rollingWindowUs) : 0
    while let first = state.recentPackets.first, first.timeUs < cutoff {
      state.recentPackets.removeFirst()
    }
  }

  private func pruneDecodedFramesLocked(_ state: inout State, nowUs: UInt64) {
    let cutoff = nowUs >= Self.rollingWindowUs ? (nowUs - Self.rollingWindowUs) : 0
    while let first = state.recentDecodedFrameTimesUs.first, first < cutoff {
      state.recentDecodedFrameTimesUs.removeFirst()
    }
  }

  private static func classifyHealth(
    rttMs: UInt32,
    queueDelayMs: Int,
    jitterMs: Double,
    packetsInWindow: Int,
    recentDroppedFrames: Int,
    recentNeedsKeyframe: Int,
    recentRendererFlushes: Int,
    isAdaptiveDegraded: Bool,
    isPiPPowerSaving: Bool
  ) -> StreamQualityHealth {
    if isPiPPowerSaving {
      return .powerSave
    }
    let isActiveStream = packetsInWindow >= 6
    if rttMs >= 200
      || queueDelayMs >= 120
      || (isActiveStream && jitterMs >= 65)
      || recentRendererFlushes >= 1
      || recentDroppedFrames >= 4
    {
      return .poor
    }
    if isAdaptiveDegraded
      || rttMs >= 90
      || queueDelayMs >= 50
      || (isActiveStream && jitterMs >= 30)
      || recentDroppedFrames >= 2
      || recentNeedsKeyframe >= 2
    {
      return .fair
    }
    return .good
  }
}

/// EWMA smoother and target-cap normalizer for UI telemetry (never alters raw values fed to adaptive quality control).
private struct DisplayTelemetrySmoother: Sendable {
  static let ewmaAlpha: Double = 0.25
  static let displayRefreshInterval: Duration = .milliseconds(1400)

  private var smoothedRttMs: Double?
  private var smoothedHudFPS: Double?
  private var smoothedDisplayFPS: Double?
  private var smoothedBitrateKbps: Double?

  mutating func reset() {
    smoothedRttMs = nil
    smoothedHudFPS = nil
    smoothedDisplayFPS = nil
    smoothedBitrateKbps = nil
  }

  mutating func seedInitialRTTIfNeeded(_ rttMs: UInt32) {
    if smoothedRttMs == nil, rttMs > 0 {
      smoothedRttMs = Double(rttMs)
    }
  }

  mutating func ingest(
    raw: StreamQualitySnapshot,
    displayLinkFPS: Double?
  ) -> (rttMs: UInt32, hudFPS: Double, controlCenterFPS: Double, bitrateKbps: Double) {
    let targetCap: Double = if let hostFPS = raw.hostQuality?.fps, hostFPS > 0 {
      Double(hostFPS)
    } else if max(raw.decodeFPS, displayLinkFPS ?? 0) > 75 {
      120.0
    } else {
      60.0
    }

    if raw.rttMs > 0 {
      let incoming = Double(raw.rttMs)
      if let prev = smoothedRttMs {
        smoothedRttMs = prev + Self.ewmaAlpha * (incoming - prev)
      } else {
        smoothedRttMs = incoming
      }
    }
    let outputRtt: UInt32 = smoothedRttMs.map { UInt32(max(1, Int($0.rounded()))) } ?? 0

    let zeroDrops = raw.recentDroppedFrames == 0 && raw.recentRendererFlushes == 0
    let hudFPS = smoothFPS(
      rawValue: raw.decodeFPS,
      state: &smoothedHudFPS,
      targetCap: targetCap,
      zeroDrops: zeroDrops,
      isPiPPowerSaving: raw.isPiPPowerSaving
    )
    let combinedRawFPS = raw.isPiPPowerSaving ? raw.decodeFPS : max(raw.decodeFPS, displayLinkFPS ?? 0)
    let controlCenterFPS = smoothFPS(
      rawValue: combinedRawFPS,
      state: &smoothedDisplayFPS,
      targetCap: targetCap,
      zeroDrops: zeroDrops,
      isPiPPowerSaving: raw.isPiPPowerSaving
    )

    if raw.bitrateKbps > 0 {
      if let prev = smoothedBitrateKbps {
        smoothedBitrateKbps = prev + Self.ewmaAlpha * (raw.bitrateKbps - prev)
      } else {
        smoothedBitrateKbps = raw.bitrateKbps
      }
    } else if var prev = smoothedBitrateKbps {
      prev *= 0.75
      smoothedBitrateKbps = prev < 1.0 ? nil : prev
    }

    return (
      rttMs: outputRtt,
      hudFPS: hudFPS,
      controlCenterFPS: controlCenterFPS,
      bitrateKbps: smoothedBitrateKbps ?? 0
    )
  }

  private func smoothFPS(
    rawValue: Double,
    state: inout Double?,
    targetCap: Double,
    zeroDrops: Bool,
    isPiPPowerSaving: Bool
  ) -> Double {
    guard rawValue > 0 else {
      if var prev = state {
        prev *= 0.75
        if prev < 0.5 {
          state = nil
          return 0
        }
        state = prev
        return min(targetCap, prev.rounded())
      }
      return 0
    }

    let clampedRaw = min(rawValue, targetCap)
    if let prev = state {
      state = prev + Self.ewmaAlpha * (clampedRaw - prev)
    } else {
      state = clampedRaw
    }

    var result = state ?? clampedRaw
    if zeroDrops && !isPiPPowerSaving {
      if targetCap == 60.0, result >= 57.5, result <= 62.5 {
        result = 60.0
      } else if targetCap == 120.0, result >= 116.0, result <= 124.0 {
        result = 120.0
      }
    }
    return min(targetCap, max(0, result.rounded()))
  }
}

/// MainActor observable wrapper sampled 1–2 times per second for HUD and adaptive quality evaluation.
@MainActor
@Observable
public final class StreamQualityMonitor {
  @ObservationIgnored public let collector = StreamQualityCollector()
  /// Smoothed and cadence-throttled (`~1.4s`) snapshot for HUD rendering.
  public private(set) var snapshot: StreamQualitySnapshot = .empty
  /// Unsmoothed raw snapshot preserved for adaptive bitrate decisions without display lag.
  @ObservationIgnored public private(set) var rawSnapshot: StreamQualitySnapshot = .empty
  public private(set) var displayRTTMs: UInt32 = 0
  public private(set) var displayFPS: Double = 0
  public private(set) var displayBitrateKbps: Double = 0

  @ObservationIgnored private var smoother = DisplayTelemetrySmoother()
  @ObservationIgnored private var lastDisplayPublishAt: ContinuousClock.Instant?

  public init() {}

  public func seedInitialRTTIfNeeded(_ rttMs: UInt32) {
    smoother.seedInitialRTTIfNeeded(rttMs)
    if displayRTTMs == 0, rttMs > 0 {
      displayRTTMs = rttMs
    }
  }

  /// Refreshes telemetry: returns the **raw** snapshot for adaptive quality control while updating UI-facing
  /// EWMA-smoothed fields at most once every `~1.4s` (or immediately on health/tier transitions).
  @discardableResult
  public func refresh(
    carrier: TransportCarrier?,
    fallbackRttMs: UInt32,
    displayLinkFPS: Double? = nil
  ) -> StreamQualitySnapshot {
    let raw = collector.takeSnapshot(carrier: carrier, fallbackRttMs: fallbackRttMs)
    rawSnapshot = raw
    let smoothed = smoother.ingest(raw: raw, displayLinkFPS: displayLinkFPS)

    let now = ContinuousClock.now
    let hasMeaningfulReading = smoothed.rttMs > 0 || smoothed.controlCenterFPS > 0 || smoothed.bitrateKbps > 0
    let isFirstPublish = lastDisplayPublishAt == nil && hasMeaningfulReading
    let cadenceElapsed = lastDisplayPublishAt.map { now - $0 >= DisplayTelemetrySmoother.displayRefreshInterval } ?? false
    let stateChanged = raw.health != snapshot.health
      || raw.isPiPPowerSaving != snapshot.isPiPPowerSaving
      || raw.isAdaptiveDegraded != snapshot.isAdaptiveDegraded

    if isFirstPublish || cadenceElapsed || stateChanged {
      lastDisplayPublishAt = now
      if displayRTTMs != smoothed.rttMs {
        displayRTTMs = smoothed.rttMs
      }
      if displayFPS != smoothed.controlCenterFPS {
        displayFPS = smoothed.controlCenterFPS
      }
      if abs(displayBitrateKbps - smoothed.bitrateKbps) >= 0.5 || (smoothed.bitrateKbps == 0 && displayBitrateKbps != 0) {
        displayBitrateKbps = smoothed.bitrateKbps
      }
      let displaySnapshot = StreamQualitySnapshot(
        rttMs: smoothed.rttMs,
        queueDelayMs: raw.queueDelayMs,
        jitterMs: raw.jitterMs,
        bitrateKbps: smoothed.bitrateKbps,
        decodeFPS: smoothed.hudFPS,
        packetsInWindow: raw.packetsInWindow,
        recentDroppedFrames: raw.recentDroppedFrames,
        recentNeedsKeyframe: raw.recentNeedsKeyframe,
        recentRendererFlushes: raw.recentRendererFlushes,
        totalDroppedFrames: raw.totalDroppedFrames,
        totalStutterEvents: raw.totalStutterEvents,
        pipThrottledFrames: raw.pipThrottledFrames,
        carrier: raw.carrier,
        hostQuality: raw.hostQuality,
        adaptiveTierName: raw.adaptiveTierName,
        isAdaptiveDegraded: raw.isAdaptiveDegraded,
        appliedMaxBitrateBps: raw.appliedMaxBitrateBps,
        isPiPPowerSaving: raw.isPiPPowerSaving,
        health: raw.health
      )
      if snapshot != displaySnapshot {
        snapshot = displaySnapshot
      }
    }

    return raw
  }

  public func reset() {
    collector.reset()
    smoother.reset()
    lastDisplayPublishAt = nil
    rawSnapshot = .empty
    if snapshot != .empty {
      snapshot = .empty
    }
    displayRTTMs = 0
    displayFPS = 0
    displayBitrateKbps = 0
  }
}
