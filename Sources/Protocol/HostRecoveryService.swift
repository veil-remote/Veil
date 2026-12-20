import Foundation
import PinnaceProtocol

/// Backoff & recovery window policy for Mac reboots / unexpected disconnects.
public enum RebootRecoveryPolicy {
  /// 5-minute window covers a full Mac reboot, FileVault / login window, and PinnaceHost relaunch.
  public static let rebootRecoveryWindowSeconds: TimeInterval = 300
  /// Shorter fallback window when reboot long-window recovery is explicitly disabled for a host.
  public static let standardReconnectWindowSeconds: TimeInterval = 45

  public static func delaySeconds(forAttempt attempt: Int) -> TimeInterval {
    switch max(1, attempt) {
    case 1: return 1.0
    case 2: return 2.0
    case 3: return 3.0
    case 4: return 5.0
    case 5: return 8.0
    case 6: return 10.0
    default: return 12.0
    }
  }

  /// Short backoff curve used after requesting `ManagedServiceKind.pinnaceHostSelf` restart.
  public static func hostSelfRestartDelaySeconds(forAttempt attempt: Int) -> TimeInterval {
    switch max(1, attempt) {
    case 1: return 1.0
    case 2: return 1.0
    case 3: return 1.5
    case 4: return 2.0
    case 5: return 3.0
    default: return delaySeconds(forAttempt: attempt)
    }
  }
}

/// Observable recovery progress tracked while `PinnaceSessionClient` waits for an offline/rebooting Mac.
public struct HostRecoveryState: Equatable, Sendable {
  public var isActive: Bool = false
  public var startedAt: Date? = nil
  public var maxWindowSeconds: TimeInterval = RebootRecoveryPolicy.rebootRecoveryWindowSeconds
  public var attempt: Int = 0
  public var nextProbeAt: Date? = nil
  public var isProbingNow: Bool = false
  public var lastFailureReason: String? = nil
  public var lastWakeSentAt: Date? = nil

  public init(
    isActive: Bool = false,
    startedAt: Date? = nil,
    maxWindowSeconds: TimeInterval = RebootRecoveryPolicy.rebootRecoveryWindowSeconds,
    attempt: Int = 0,
    nextProbeAt: Date? = nil,
    isProbingNow: Bool = false,
    lastFailureReason: String? = nil,
    lastWakeSentAt: Date? = nil
  ) {
    self.isActive = isActive
    self.startedAt = startedAt
    self.maxWindowSeconds = maxWindowSeconds
    self.attempt = attempt
    self.nextProbeAt = nextProbeAt
    self.isProbingNow = isProbingNow
    self.lastFailureReason = lastFailureReason
    self.lastWakeSentAt = lastWakeSentAt
  }

  public func elapsedSeconds(at now: Date = .now) -> TimeInterval {
    guard let startedAt else { return 0 }
    return max(0, now.timeIntervalSince(startedAt))
  }

  public func remainingSeconds(at now: Date = .now) -> TimeInterval {
    max(0, maxWindowSeconds - elapsedSeconds(at: now))
  }

  public func hasExpired(at now: Date = .now) -> Bool {
    guard isActive, startedAt != nil else { return false }
    return elapsedSeconds(at: now) >= maxWindowSeconds
  }

  public func formattedElapsedAndWindow(at now: Date = .now) -> String {
    let elapsed = Int(elapsedSeconds(at: now).rounded(.down))
    let window = Int(maxWindowSeconds.rounded(.down))
    return "\(Self.formatMinutesSeconds(elapsed)) / \(Self.formatMinutesSeconds(window))"
  }

  public func secondsUntilNextProbe(at now: Date = .now) -> Int {
    guard let nextProbeAt else { return 0 }
    return max(0, Int(ceil(nextProbeAt.timeIntervalSince(now))))
  }

  public mutating func begin(
    reason: String,
    maxWindowSeconds: TimeInterval = RebootRecoveryPolicy.rebootRecoveryWindowSeconds,
    now: Date = .now
  ) {
    isActive = true
    startedAt = now
    self.maxWindowSeconds = max(1, maxWindowSeconds)
    attempt = 0
    nextProbeAt = nil
    isProbingNow = false
    lastFailureReason = reason
  }

  public mutating func recordAttempt(
    _ attempt: Int,
    reason: String,
    nextDelaySeconds: TimeInterval,
    now: Date = .now
  ) {
    if !isActive || startedAt == nil {
      startedAt = now
    }
    isActive = true
    self.attempt = max(1, attempt)
    isProbingNow = false
    lastFailureReason = reason
    nextProbeAt = now.addingTimeInterval(max(0, nextDelaySeconds))
  }

  public mutating func markProbingNow() {
    isProbingNow = true
    nextProbeAt = nil
  }

  public mutating func finish() {
    isActive = false
    startedAt = nil
    attempt = 0
    nextProbeAt = nil
    isProbingNow = false
    lastFailureReason = nil
  }

  private static func formatMinutesSeconds(_ totalSeconds: Int) -> String {
    let clamped = max(0, totalSeconds)
    let minutes = clamped / 60
    let seconds = clamped % 60
    return String(format: "%d:%02d", minutes, seconds)
  }
}

public enum HostRecoveryCapability: String, CaseIterable, Identifiable, Sendable {
  case wakeOnLAN
  case rebootAutoReconnect
  case remoteLockScreenUnlock
  case hostProcessRestart

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .wakeOnLAN: "网络唤醒 (Wake-on-LAN)"
    case .rebootAutoReconnect: "Mac 重启后自动重连"
    case .remoteLockScreenUnlock: "重连后锁屏远程解锁"
    case .hostProcessRestart: "远程重启 PinnaceHost 进程"
    }
  }

  public var detail: String {
    switch self {
    case .wakeOnLAN:
      return "向局域网广播地址与主机子网广播发送 IEEE 802.3 魔术包，唤醒睡眠中的 Mac。"
    case .rebootAutoReconnect:
      return "连接意外中断或 Mac 重启时，在最长达 5 分钟内指数退避探测并自动恢复会话。"
    case .remoteLockScreenUnlock:
      return "Mac 重启或锁屏重连上线后，自动拉起面容 ID / 登录密码解锁恢复画面。"
    case .hostProcessRestart:
      return "当 PinnaceHost 本身已无响应时，加密中继通道已断开，无法通过该通道唤醒自身。"
    }
  }
}

public enum HostRecoverySupportStatus: Equatable, Sendable {
  case supported(summary: String)
  case requiresConfiguration(reason: String)
  case unsupportedByProtocol(reason: String, hostRequirement: String)
}

/// Evaluates client-side & protocol-backed host recovery capabilities honestly without faking unimplemented host commands.
public enum HostRecoveryService {
  public static func evaluateCapabilities(
    for host: TrustedHost?,
    hostInfo: HostInfo?,
    hostFeatures: Set<HostFeature> = []
  ) -> [(capability: HostRecoveryCapability, status: HostRecoverySupportStatus)] {
    let wolStatus: HostRecoverySupportStatus = if let mac = host?.normalizedMACAddress {
      .supported(summary: "已配置 MAC \(mac)")
    } else {
      .requiresConfiguration(reason: "请在「编辑设备」填写 Mac 网卡 MAC 地址以启用。")
    }

    let rebootStatus: HostRecoverySupportStatus = if host?.isAutoReconnectAfterRebootEnabled ?? true {
      .supported(summary: "已开启（最长 5 分钟退避探测）")
    } else {
      .requiresConfiguration(reason: "已切换为 45 秒标准重连窗口，可在「编辑设备」重新开启。")
    }

    let unlockStatus: HostRecoverySupportStatus = if let hostInfo, !hostInfo.features.contains(.unlock) {
      .requiresConfiguration(reason: "当前 Mac 主机未开启远程解锁能力。")
    } else {
      .supported(summary: "支持锁屏密码与钥匙串面容 ID 自动解锁")
    }

    let supportsRemoteProcessRestart = hostFeatures.contains(.processRecovery)
      || (hostInfo?.features.contains(.processRecovery) ?? false)
    let hostRestartStatus: HostRecoverySupportStatus = if supportsRemoteProcessRestart {
      .supported(summary: "支持远程安全重启 Mac 宿主")
    } else {
      .unsupportedByProtocol(
        reason: "PinnaceProtocol v0.1.4 无进程管理控制消息，且 PinnaceHost 崩溃后中继通道不可达。",
        hostRequirement: "需独立于 Host 的 macOS LaunchAgent 守护哨兵或 Tailscale/LAN SSH 管理入口（launchctl kickstart）。"
      )
    }

    return [
      (.wakeOnLAN, wolStatus),
      (.rebootAutoReconnect, rebootStatus),
      (.remoteLockScreenUnlock, unlockStatus),
      (.hostProcessRestart, hostRestartStatus),
    ]
  }

  /// Sends a Wake-on-LAN magic packet burst for `host` and records `lastWakeSentAt` in `store` on success.
  public static func sendWakeOnLAN(
    for host: TrustedHost,
    store: TrustedHostStore? = nil
  ) async -> Result<WakeOnLANResult, WakeOnLANError> {
    guard let mac = host.normalizedMACAddress ?? host.macAddress else {
      return .failure(.invalidMACAddress)
    }
    do {
      let result = try await WakeOnLANService.sendWakePacket(
        macAddress: mac,
        hostEndpoints: host.addresses,
        customBroadcastSubnet: host.broadcastSubnet
      )
      if let store {
        try? store.recordWakeSent(hostKey: host.hostKey, at: result.sentAt)
      }
      return .success(result)
    } catch let error as WakeOnLANError {
      return .failure(error)
    } catch {
      return .failure(.allSendsFailed(errno))
    }
  }
}
