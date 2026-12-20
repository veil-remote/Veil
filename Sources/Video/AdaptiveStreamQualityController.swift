import Foundation
import PinnaceProtocol

/// Discrete bitrate and encoding scale quality tiers mapped onto `ControlRequest.setMaxBitrate` and Batch A
/// `ControlRequest.setScale` (when `dynamicStreamControl` is supported by the host).
///
/// Protocol v0.1.4 (`Vendor/PinnaceProtocol`) exposes `setMaxBitrate(bitrate:)` and `setFitsContent(fits:)` during
/// `.session`, while extended Batch A hosts add `setMaxFPS(fps:)` and encoder-only `setScale(scale:)` without
/// resizing the virtual display or reflowing macOS windows; official v0.1.4 hosts cleanly fall back to bitrate-only.
public enum AdaptiveQualityTier: Int, CaseIterable, Comparable, Sendable {
  case minimal = 0
  case smooth = 1
  case balanced = 2
  case high = 3
  case ultra = 4

  public static let pipPowerSaveBitrateBps: Int = 1_500_000
  public static let dataSaverCeilingBps: Int = 8_000_000
  public static let standardCeilingBps: Int = 20_000_000

  public static func < (lhs: AdaptiveQualityTier, rhs: AdaptiveQualityTier) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  public var maxBitrateBps: Int {
    switch self {
    case .minimal: 1_500_000
    case .smooth: 3_000_000
    case .balanced: 6_000_000
    case .high: 12_000_000
    case .ultra: 20_000_000
    }
  }

  /// Encoder-only scale multiplier sent via `ControlRequest.setScale` on Batch A hosts (never resizes display).
  public var encodingScale: Double {
    switch self {
    case .ultra, .high: 1.0
    case .balanced: 0.85
    case .smooth: 0.70
    case .minimal: 0.55
    }
  }

  public var shortLabel: String {
    switch self {
    case .minimal: "省流"
    case .smooth: "流畅"
    case .balanced: "均衡"
    case .high: "高清"
    case .ultra: "极清"
    }
  }

  public static func ceilingTier(dataSaverEnabled: Bool) -> AdaptiveQualityTier {
    dataSaverEnabled ? .high : .ultra
  }

  public func effectiveBitrateBps(dataSaverEnabled: Bool) -> Int {
    let ceilingBps = dataSaverEnabled ? Self.dataSaverCeilingBps : Self.standardCeilingBps
    return min(maxBitrateBps, ceilingBps)
  }

  public func steppedDown(by steps: Int = 1) -> AdaptiveQualityTier {
    let targetRaw = max(Self.minimal.rawValue, rawValue - max(1, steps))
    return AdaptiveQualityTier(rawValue: targetRaw) ?? .minimal
  }

  public func steppedUp(ceiling: AdaptiveQualityTier) -> AdaptiveQualityTier {
    let targetRaw = min(ceiling.rawValue, rawValue + 1)
    return AdaptiveQualityTier(rawValue: targetRaw) ?? ceiling
  }
}

/// Anti-oscillation hysteresis state machine that quickly drops bitrate under congestion and slowly recovers
/// once the link remains healthy for 10–12 seconds.
@MainActor
public final class AdaptiveStreamQualityController {
  public var isEnabled: Bool
  public private(set) var currentTier: AdaptiveQualityTier
  public private(set) var isPiPPowerSaving: Bool = false

  public var severeDowngradeHold: Duration = .milliseconds(1_500)
  public var moderateDowngradeHold: Duration = .milliseconds(2_500)
  public var downgradeCooldown: Duration = .seconds(3)
  public var upgradeStabilityHold: Duration = .seconds(10)
  public var postOscillationUpgradeHold: Duration = .seconds(12)
  public var postPiPWarmupGrace: Duration = .milliseconds(2_500)

  private var severeDegradedSince: ContinuousClock.Instant?
  private var moderateDegradedSince: ContinuousClock.Instant?
  private var healthySince: ContinuousClock.Instant?
  private var lastDowngradeAt: ContinuousClock.Instant?
  private var lastUpgradeAt: ContinuousClock.Instant?
  private var suppressEvaluationUntil: ContinuousClock.Instant?
  private var recentOscillationCount: Int = 0

  public init(isEnabled: Bool = StreamQualityPreferences.isAdaptiveQualityEnabled()) {
    self.isEnabled = isEnabled
    self.currentTier = .ultra
  }

  public func reset(dataSaverEnabled: Bool) {
    currentTier = AdaptiveQualityTier.ceilingTier(dataSaverEnabled: dataSaverEnabled)
    isPiPPowerSaving = false
    clearTimers()
    lastDowngradeAt = nil
    lastUpgradeAt = nil
    suppressEvaluationUntil = nil
    recentOscillationCount = 0
  }

  /// Pauses adaptive downgrades during PiP ~1fps power save and grants a brief warmup grace on PiP exit.
  public func setPiPPowerSaving(_ enabled: Bool, now: ContinuousClock.Instant = .now) {
    guard isPiPPowerSaving != enabled else { return }
    isPiPPowerSaving = enabled
    clearTimers()
    if !enabled {
      suppressEvaluationUntil = now + postPiPWarmupGrace
    }
  }

  public func clampToCeiling(dataSaverEnabled: Bool) {
    let ceiling = AdaptiveQualityTier.ceilingTier(dataSaverEnabled: dataSaverEnabled)
    if currentTier > ceiling {
      currentTier = ceiling
    }
  }

  public func targetBitrateBps(dataSaverEnabled: Bool) -> Int {
    if isPiPPowerSaving {
      return AdaptiveQualityTier.pipPowerSaveBitrateBps
    }
    guard isEnabled else {
      return dataSaverEnabled ? AdaptiveQualityTier.dataSaverCeilingBps : AdaptiveQualityTier.standardCeilingBps
    }
    return currentTier.effectiveBitrateBps(dataSaverEnabled: dataSaverEnabled)
  }

  /// Target encoder scale (`0.55...1.0`) for Batch A `dynamicStreamControl` hosts; returns `1.0` when disabled.
  public func targetEncodingScale(dataSaverEnabled: Bool) -> Double {
    guard isEnabled else {
      return 1.0
    }
    if isPiPPowerSaving {
      return currentTier.encodingScale
    }
    let ceiling = AdaptiveQualityTier.ceilingTier(dataSaverEnabled: dataSaverEnabled)
    return min(currentTier, ceiling).encodingScale
  }

  public func isDegraded(dataSaverEnabled: Bool) -> Bool {
    guard isEnabled, !isPiPPowerSaving else { return false }
    return currentTier < AdaptiveQualityTier.ceilingTier(dataSaverEnabled: dataSaverEnabled)
  }

  /// Evaluates the latest telemetry snapshot and returns `true` if `currentTier` changed.
  @discardableResult
  public func evaluate(
    snapshot: StreamQualitySnapshot,
    dataSaverEnabled: Bool,
    now: ContinuousClock.Instant = .now
  ) -> Bool {
    let ceiling = AdaptiveQualityTier.ceilingTier(dataSaverEnabled: dataSaverEnabled)
    if currentTier > ceiling {
      currentTier = ceiling
    }

    guard isEnabled, !isPiPPowerSaving else {
      clearTimers()
      return false
    }

    if let suppressUntil = suppressEvaluationUntil, now < suppressUntil {
      clearTimers()
      return false
    }

    // Require active packet delivery before evaluating inter-arrival jitter so static Mac screens never degrade.
    let isActiveStream = snapshot.packetsInWindow >= 6
    let isSevere = snapshot.rttMs >= 220
      || snapshot.queueDelayMs >= 130
      || (isActiveStream && snapshot.jitterMs >= 70)
      || snapshot.recentRendererFlushes >= 1
      || snapshot.recentDroppedFrames >= 4

    let isModerate = !isSevere && (
      snapshot.rttMs >= 110
        || snapshot.queueDelayMs >= 60
        || (isActiveStream && snapshot.jitterMs >= 35)
        || snapshot.recentDroppedFrames >= 2
        || snapshot.recentNeedsKeyframe >= 2
    )

    let isHealthy = (snapshot.rttMs == 0 || snapshot.rttMs <= 65)
      && snapshot.queueDelayMs <= 25
      && (!isActiveStream || snapshot.jitterMs <= 18)
      && snapshot.recentDroppedFrames == 0
      && snapshot.recentNeedsKeyframe == 0
      && snapshot.recentRendererFlushes == 0

    let cooldownReady = lastDowngradeAt.map { now - $0 >= downgradeCooldown } ?? true

    if isSevere {
      healthySince = nil
      if severeDegradedSince == nil {
        severeDegradedSince = now
      }
      if moderateDegradedSince == nil {
        moderateDegradedSince = now
      }
      if let since = severeDegradedSince,
         now - since >= severeDowngradeHold,
         cooldownReady,
         currentTier > .minimal
      {
        return commitDowngrade(steps: 2, now: now)
      }
      return false
    }

    severeDegradedSince = nil

    if isModerate {
      healthySince = nil
      if moderateDegradedSince == nil {
        moderateDegradedSince = now
      }
      if let since = moderateDegradedSince,
         now - since >= moderateDowngradeHold,
         cooldownReady,
         currentTier > .minimal
      {
        return commitDowngrade(steps: 1, now: now)
      }
      return false
    }

    moderateDegradedSince = nil

    if isHealthy && currentTier < ceiling {
      if healthySince == nil {
        healthySince = now
      }
      let requiredHold = recentOscillationCount > 0 ? postOscillationUpgradeHold : upgradeStabilityHold
      if let since = healthySince, now - since >= requiredHold {
        let next = currentTier.steppedUp(ceiling: ceiling)
        guard next != currentTier else { return false }
        currentTier = next
        healthySince = nil
        lastUpgradeAt = now
        if recentOscillationCount > 0 {
          recentOscillationCount -= 1
        }
        return true
      }
    } else if !isHealthy {
      healthySince = nil
    }

    return false
  }

  private func commitDowngrade(steps: Int, now: ContinuousClock.Instant) -> Bool {
    let next = currentTier.steppedDown(by: steps)
    guard next != currentTier else {
      clearTimers()
      return false
    }
    if let lastUpgradeAt, now - lastUpgradeAt <= .seconds(15) {
      recentOscillationCount = min(3, recentOscillationCount + 1)
    }
    currentTier = next
    lastDowngradeAt = now
    clearTimers()
    return true
  }

  private func clearTimers() {
    severeDegradedSince = nil
    moderateDegradedSince = nil
    healthySince = nil
  }
}
