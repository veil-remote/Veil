import Foundation
import Observation
import os
import PinnaceProtocol
import SwiftUI
import UIKit

private let transitionLog = Logger(subsystem: "com.veil.client", category: "Transition")

public struct ConnectionTimingSummary: Codable, Equatable, Sendable {
  public let hostKeyPrefix: String
  public let wasLockedPath: Bool
  public let t0ToT1Ms: Int?
  public let t1ToT2Ms: Int?
  public let t0ToT2Ms: Int?
  public let t4ToT5Ms: Int?
  public let t0ToT5Ms: Int?
  public let launcherAlreadyLoadedAtT5: Bool
}

/// Classifies and formats the active/candidate Mac connection route (`局域网 · x.x.x.x`, `Tailscale · 100.x.x.x`, or `互联网 · x.x.x.x`).
public struct ConnectionRouteDescriptor: Equatable, Sendable {
  public enum TransportRouteKind: String, Equatable, Sendable {
    case lan
    case tailscale
    case internet

    public var label: String {
      switch self {
      case .lan: "局域网"
      case .tailscale: "Tailscale"
      case .internet: "互联网"
      }
    }
  }

  public let kind: TransportRouteKind
  public let address: String
  public let customDisplayText: String?

  public var kindLabel: String { kind.label }

  public var displayText: String {
    if let customDisplayText, !customDisplayText.isEmpty {
      return customDisplayText
    }
    return address.isEmpty ? kind.label : "\(kind.label) · \(address)"
  }

  public init(kind: TransportRouteKind, address: String, customDisplayText: String? = nil) {
    self.kind = kind
    self.address = address
    self.customDisplayText = customDisplayText
  }

  public static func resolve(
    routeSource: ActiveRouteSource?,
    pathKind: TransportPathKind = .unknown,
    peerIP: String?,
    endpointHost: String?,
    fallbackHost: String?
  ) -> ConnectionRouteDescriptor? {
    let rawAddress = [peerIP, endpointHost, fallbackHost]
      .compactMap { $0 }
      .map { normalizeAddress($0) }
      .first { !$0.isEmpty && !ConnectionAddressClassifier.isPlaceholderHost($0) }

    if let routeSource {
      let mappedKind: TransportRouteKind = switch routeSource {
      case .lan: .lan
      case .systemTailscale, .embeddedTailnetDirect, .embeddedTailnetRelay: .tailscale
      case .cloudflareP2P, .cloudflareRelay, .internet: .internet
      }
      let addressText = rawAddress ?? ""
      if routeSource == .cloudflareRelay {
        return ConnectionRouteDescriptor(kind: mappedKind, address: addressText, customDisplayText: routeSource.displayName)
      }
      let formatted = addressText.isEmpty ? routeSource.displayName : "\(routeSource.displayName) · \(addressText)"
      return ConnectionRouteDescriptor(kind: mappedKind, address: addressText, customDisplayText: formatted)
    }

    if let endpointHost {
      let trimmed = endpointHost.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed == "Cloudflare" {
        return ConnectionRouteDescriptor(kind: .internet, address: "", customDisplayText: "Cloudflare · 远程信令")
      }
      if trimmed == "Tailscale DERP" {
        return ConnectionRouteDescriptor(kind: .tailscale, address: "", customDisplayText: "Tailscale · DERP 中转")
      }
      if trimmed == "Tailscale 直连" {
        return ConnectionRouteDescriptor(kind: .tailscale, address: "", customDisplayText: "Tailscale · 内置直连")
      }
    }

    if pathKind == .punched {
      let addr = rawAddress ?? ""
      let text = addr.isEmpty ? "P2P 打洞" : "P2P 打洞 · \(addr)"
      return ConnectionRouteDescriptor(kind: .internet, address: addr, customDisplayText: text)
    }

    return resolve(peerIP: peerIP, endpointHost: endpointHost, fallbackHost: fallbackHost)
  }

  public static func resolve(
    peerIP: String?,
    endpointHost: String?,
    fallbackHost: String?
  ) -> ConnectionRouteDescriptor? {
    let candidates = [peerIP, endpointHost, fallbackHost]
    for raw in candidates {
      guard let raw else { continue }
      let normalized = normalizeAddress(raw)
      guard !normalized.isEmpty else { continue }
      return ConnectionRouteDescriptor(
        kind: classify(normalized),
        address: normalized
      )
    }
    return nil
  }

  public static func normalizeAddress(_ raw: String) -> String {
    ConnectionAddressClassifier.normalizeHost(raw)
  }

  public static func classify(_ normalizedHostOrIP: String) -> TransportRouteKind {
    switch ConnectionAddressClassifier.classify(normalizedHostOrIP) {
    case .lan: .lan
    case .tailscale: .tailscale
    case .internet: .internet
    }
  }
}

/// Visual stages of the device-card -> bottom-card -> 0.22s full-screen zoom choreography.
public enum ConnectionOverlayPhase: Equatable, Sendable {
  case idle
  case connecting(hostKey: String)
  case preparing(hostKey: String)
  case unlocking(hostKey: String)
  case zooming(hostKey: String)

  public var activeHostKey: String? {
    switch self {
    case .idle:
      nil
    case .connecting(let hostKey), .preparing(let hostKey), .unlocking(let hostKey), .zooming(let hostKey):
      hostKey
    }
  }

  public var isPreparing: Bool {
    switch self {
    case .preparing, .zooming:
      true
    case .idle, .connecting, .unlocking:
      false
    }
  }

  public var isUnlocking: Bool {
    if case .unlocking = self { return true }
    return false
  }

  public var isZooming: Bool {
    if case .zooming = self { return true }
    return false
  }
}

/// Resolved transition style entering `SessionContainerView`.
public enum SessionTransitionPresentationStyle: Equatable, Sendable {
  case zoom(sourceID: String)
  case fallbackScaleOpacity
}

/// Pure policy rules for zoom navigation transition (`~0.22s`), fallback, and single-line failure formatting.
public enum SessionTransitionPolicy {
  public static let fallbackScale: CGFloat = 0.96
  public static let zoomTransitionDuration: Double = 0.22

  public static func resolveStyle(
    sourceID: String?,
    isZoomTransitionAvailable: Bool = true,
    reduceMotion: Bool = false
  ) -> SessionTransitionPresentationStyle {
    guard isZoomTransitionAvailable, !reduceMotion, let sourceID, !sourceID.isEmpty else {
      return .fallbackScaleOpacity
    }
    return .zoom(sourceID: sourceID)
  }

  public static func singleLineErrorMessage(_ raw: String) -> String {
    let collapsed = raw
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    return collapsed.isEmpty ? "连接失败，请稍后重试。" : collapsed
  }

  public static func friendlyConnectionErrorMessage(_ raw: String) -> String {
    let single = singleLineErrorMessage(raw)
    let lower = single.lowercased()
    if lower.contains("connection refused") || lower.contains("os error 61") || lower.contains("econnrefused") {
      return "目标 Mac 拒绝连接，请确认已开启 VeilHost 且端口正确。"
    }
    if lower.contains("timed out") || lower.contains("timeout") || lower.contains("超时") {
      return "连接超时，目标 Mac 未响应，请检查网络或调整地址顺序。"
    }
    if lower.contains("network is unreachable") || lower.contains("no route to host") || lower.contains("host is down") || lower.contains("enetunreach") || lower.contains("ehostunreach") {
      return "网络不可达，无法访问该地址，请检查局域网或 Tailscale 连接。"
    }
    if lower.contains("could not resolve") || lower.contains("nodename nor servname") || lower.contains("dns") {
      return "无法解析主机地址，请检查设备名称或改用 IP 地址。"
    }
    if lower.contains("pairing closed") || lower.contains("配对窗口未打开") {
      return "Mac 配对窗口未打开，请在 Mac 端点击「添加新设备」后重试。"
    }
    if lower.contains("authentication") || lower.contains("untrusted") || lower.contains("denied") {
      return "身份验证未通过，请重新配对或检查设备信任状态。"
    }
    if lower.contains("reset by peer") || lower.contains("broken pipe") || lower.contains("eof") {
      return "连接被远端中断，请确认 Mac 未睡眠后重试。"
    }
    return single
  }
}

public extension View {
  /// Marks the source view for `.navigationTransition(.zoom(sourceID:in:))` (iOS 18+, deployed on iOS 26+).
  @ViewBuilder
  func veilMatchedTransitionSource(
    id: String,
    in namespace: Namespace.ID,
    enabled: Bool = true
  ) -> some View {
    if enabled {
      if #available(iOS 18.0, *) {
        self.matchedTransitionSource(id: id, in: namespace)
      } else {
        self
      }
    } else {
      self
    }
  }

  /// Applies `.navigationTransition(.zoom(sourceID:in:))` when available, falling back to `.opacity.combined(with: .scale(0.96))`.
  @ViewBuilder
  func veilSessionNavigationTransition(
    style: SessionTransitionPresentationStyle,
    in namespace: Namespace.ID
  ) -> some View {
    switch style {
    case .zoom(let sourceID):
      if #available(iOS 18.0, *) {
        self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
      } else {
        self.transition(.opacity.combined(with: .scale(SessionTransitionPolicy.fallbackScale)))
      }
    case .fallbackScaleOpacity:
      self.transition(.opacity.combined(with: .scale(SessionTransitionPolicy.fallbackScale)))
    }
  }
}

/// Coordinates connection stages (`connecting` -> `preparing` -> `0.22s zooming` -> pure-black full-screen launcher),
/// true cancellation via `session.cancel()`, and in-place bottom-card failure recovery without pre-launching Mac windows.
@MainActor
@Observable
public final class ConnectionTransitionController {
  public struct SessionCollapseContext: Identifiable {
    public let id: UUID
    public let hostKey: String
    public let hostName: String
    public let snapshotImage: UIImage?
    public let sourceRect: CGRect

    public init(
      id: UUID = UUID(),
      hostKey: String,
      hostName: String,
      snapshotImage: UIImage?,
      sourceRect: CGRect
    ) {
      self.id = id
      self.hostKey = hostKey
      self.hostName = hostName
      self.snapshotImage = snapshotImage
      self.sourceRect = sourceRect
    }
  }

  public struct FailedConnectionContext: Equatable, Sendable {
    public let host: TrustedHost
    public let endpoints: [HostEndpoint]
    public let message: String
    public let isEphemeral: Bool
  }

  public private(set) var overlayPhase: ConnectionOverlayPhase = .idle
  public private(set) var activeHost: TrustedHost?
  public private(set) var activeZoomSourceID: String?
  public private(set) var isSessionPresented: Bool = false
  public private(set) var isPairingSheetPresented: Bool = false
  public private(set) var hostErrors: [String: String] = [:]
  public private(set) var generalError: String?
  public private(set) var failedContext: FailedConnectionContext?
  public private(set) var collapseContext: SessionCollapseContext?
  public private(set) var lastTimingSummary: ConnectionTimingSummary?

  public var minimumConnectingDwell: Duration
  public var minimumPreparingDwell: Duration
  public var minimumBottomCardDisplayDuration: Duration
  public var maxFirstFrameWait: Duration
  public var zoomDuration: Duration
  public var pollInterval: Duration

  private var choreographyTask: Task<Void, Never>?
  private var postPresentationCleanupTask: Task<Void, Never>?
  private var generation: UInt64 = 0
  private var activeEndpoints: [HostEndpoint] = []

  private var t0StartAt: ContinuousClock.Instant?
  private var t1PreparingAt: ContinuousClock.Instant?
  private var t2UnlockingAt: ContinuousClock.Instant?
  private var t4UnlockedAt: ContinuousClock.Instant?
  private var t5PresentedAt: ContinuousClock.Instant?
  private var bottomCardPresentedAt: ContinuousClock.Instant?
  private var wasLockedInAttempt = false

  public init(
    minimumConnectingDwell: Duration = .milliseconds(120),
    minimumPreparingDwell: Duration = .milliseconds(60),
    minimumBottomCardDisplayDuration: Duration = .milliseconds(400),
    maxFirstFrameWait: Duration = .seconds(15),
    zoomDuration: Duration = .milliseconds(220),
    pollInterval: Duration = .milliseconds(15)
  ) {
    self.minimumConnectingDwell = minimumConnectingDwell
    self.minimumPreparingDwell = minimumPreparingDwell
    self.minimumBottomCardDisplayDuration = minimumBottomCardDisplayDuration
    self.maxFirstFrameWait = maxFirstFrameWait
    self.zoomDuration = zoomDuration
    self.pollInterval = pollInterval
  }

  public static func prepareSourceID(for hostKey: String) -> String {
    "prepare-\(hostKey)"
  }

  public static func cardSourceID(for hostKey: String) -> String {
    "card-\(hostKey)"
  }

  public func isCardConnecting(_ hostKey: String) -> Bool {
    overlayPhase.activeHostKey == hostKey
  }

  public func errorText(for hostKey: String) -> String? {
    guard !isCardConnecting(hostKey) else { return nil }
    return hostErrors[hostKey]
  }

  public func clearError(for hostKey: String) {
    hostErrors.removeValue(forKey: hostKey)
  }

  public func clearGeneralError() {
    generalError = nil
  }

  public func dismissFailureOverlay() {
    bottomCardPresentedAt = nil
    withAnimation(VeilMotion.dismiss) {
      failedContext = nil
      generalError = nil
    }
  }

  /// Captures the outgoing session frame & screen rect and mounts a symmetric shared-element collapse
  /// overlay synchronously before `SessionContainerView` unmounts on disconnect.
  public func beginDisconnectCollapse(
    hostKey: String,
    hostName: String,
    snapshotImage: UIImage?,
    sourceRect: CGRect
  ) {
    guard collapseContext == nil else { return }
    generation &+= 1
    choreographyTask?.cancel()
    choreographyTask = nil
    postPresentationCleanupTask?.cancel()
    postPresentationCleanupTask = nil
    isPairingSheetPresented = false
    bottomCardPresentedAt = nil

    var immediate = Transaction()
    immediate.disablesAnimations = true
    withTransaction(immediate) {
      collapseContext = SessionCollapseContext(
        hostKey: hostKey,
        hostName: hostName,
        snapshotImage: snapshotImage,
        sourceRect: sourceRect
      )
      isSessionPresented = false
      overlayPhase = .idle
      activeHost = nil
      activeZoomSourceID = nil
    }
  }

  /// Clears the completed collapse overlay once its reverse spring/fade finishes.
  public func finishDisconnectCollapse(id: UUID) {
    guard collapseContext?.id == id else { return }
    collapseContext = nil
  }

  /// Starts a card-initiated connection and runs the async bottom-card -> 0.22s zoom transition choreography.
  public func startConnection(
    host: TrustedHost,
    endpoints: [HostEndpoint]? = nil,
    viewportSize: DisplaySize,
    adaptiveDataSaver: Bool,
    session: PinnaceSessionClient,
    connectSession: Bool = true,
    qualitySettings: HostQualitySettings = .default
  ) {
    choreographyTask?.cancel()
    choreographyTask = nil
    postPresentationCleanupTask?.cancel()
    postPresentationCleanupTask = nil
    generation &+= 1
    let currentGen = generation

    let resolvedEndpoints = endpoints ?? host.addresses
    hostErrors.removeValue(forKey: host.hostKey)
    generalError = nil
    collapseContext = nil
    isPairingSheetPresented = false
    isSessionPresented = false
    activeHost = host
    activeEndpoints = resolvedEndpoints
    activeZoomSourceID = Self.prepareSourceID(for: host.hostKey)

    let startedAt = ContinuousClock.now
    if overlayPhase == .idle && failedContext == nil {
      bottomCardPresentedAt = startedAt
    } else if bottomCardPresentedAt == nil {
      bottomCardPresentedAt = startedAt
    }
    t0StartAt = startedAt
    t1PreparingAt = nil
    t2UnlockingAt = nil
    t4UnlockedAt = nil
    t5PresentedAt = nil
    wasLockedInAttempt = false
    lastTimingSummary = nil
    transitionLog.notice("[Timing] T0 startConnection hostPrefix=\(String(host.hostKey.prefix(8)), privacy: .public)")

    // Clear any lingering failure state inside the same animation transaction so retry morphs
    // in-place on the single mounted bottom card instead of dismissing and re-presenting.
    withAnimation(VeilMotion.emphasis) {
      failedContext = nil
      overlayPhase = .connecting(hostKey: host.hostKey)
    }

    if connectSession {
      session.connect(
        to: resolvedEndpoints,
        customName: host.customName,
        expectedHostKey: host.hostKey.hasPrefix("ephemeral-") ? nil : host.hostKey,
        viewportSize: viewportSize,
        adaptiveDataSaver: adaptiveDataSaver,
        qualitySettings: qualitySettings
      )
    }

    choreographyTask = Task { @MainActor [weak self] in
      await self?.runChoreography(
        host: host,
        session: session,
        startedAt: startedAt,
        expectedGeneration: currentGen
      )
    }
  }

  /// Interrupts the active connection immediately (`session.cancel()`), resets the card, and slides the bottom card down.
  public func cancel(session: PinnaceSessionClient) {
    generation &+= 1
    choreographyTask?.cancel()
    choreographyTask = nil
    postPresentationCleanupTask?.cancel()
    postPresentationCleanupTask = nil
    isPairingSheetPresented = false
    isSessionPresented = false
    failedContext = nil
    bottomCardPresentedAt = nil
    activeEndpoints = []

    session.cancel()

    withAnimation(VeilMotion.dismiss) {
      overlayPhase = .idle
      activeHost = nil
      activeZoomSourceID = nil
    }
  }

  /// Synchronizes presentation state when `session.state` changes externally (e.g., disconnect inside session).
  public func handleExternalSessionStateChange(_ newState: PinnaceSessionClient.State, session: PinnaceSessionClient) {
    switch newState {
    case .idle:
      choreographyTask?.cancel()
      choreographyTask = nil
      postPresentationCleanupTask?.cancel()
      postPresentationCleanupTask = nil
      isPairingSheetPresented = false
      bottomCardPresentedAt = nil
      if collapseContext != nil {
        var immediate = Transaction()
        immediate.disablesAnimations = true
        withTransaction(immediate) {
          isSessionPresented = false
          overlayPhase = .idle
          activeHost = nil
          activeZoomSourceID = nil
        }
        return
      }
      if isSessionPresented {
        withAnimation(.smooth(duration: 0.26, extraBounce: 0)) {
          isSessionPresented = false
        }
      }
      if overlayPhase != .idle {
        withAnimation(VeilMotion.dismiss) {
          overlayPhase = .idle
          activeHost = nil
        }
      }

    case .failed(let message):
      if !isSessionPresented && !isPairingSheetPresented {
        let targetKey = activeHost?.hostKey ?? session.activeHostKey
        failAndReturnToCard(message: message, hostKey: targetKey, session: session)
      }

    default:
      break
    }
  }

  // MARK: - Private Choreography

  private func runChoreography(
    host: TrustedHost,
    session: PinnaceSessionClient,
    startedAt: ContinuousClock.Instant,
    expectedGeneration: UInt64
  ) async {
    // Stage 1: Connecting (card spinner + bottom connection card)
    while !Task.isCancelled, generation == expectedGeneration {
      switch session.state {
      case .idle:
        await resetOverlayToIdleRespectingDwell(expectedGeneration: expectedGeneration)
        return

      case .failed(let message):
        failAndReturnToCard(message: message, hostKey: host.hostKey, session: session)
        return

      case .awaitingCodeEntry, .verifyingCode, .awaitingPassword, .verifyingPassword:
        withAnimation(VeilMotion.panel) {
          overlayPhase = .idle
          isPairingSheetPresented = true
        }
        await monitorInteractivePairing(host: host, session: session, expectedGeneration: expectedGeneration)
        return

      case .startingSession, .streaming, .reconfiguring:
        let elapsed = ContinuousClock.now - startedAt
        if elapsed < minimumConnectingDwell {
          try? await Task.sleep(for: minimumConnectingDwell - elapsed)
          guard !Task.isCancelled, generation == expectedGeneration else { return }
          if case .idle = session.state {
            await resetOverlayToIdleRespectingDwell(expectedGeneration: expectedGeneration)
            return
          }
          if case .failed(let msg) = session.state {
            failAndReturnToCard(message: msg, hostKey: host.hostKey, session: session)
            return
          }
        }
        await runPreparingStage(host: host, session: session, expectedGeneration: expectedGeneration)
        return

      case .connecting, .reconnecting:
        try? await Task.sleep(for: pollInterval)
      }
    }
  }

  private func runPreparingStage(
    host: TrustedHost,
    session: PinnaceSessionClient,
    expectedGeneration: UInt64
  ) async {
    guard !Task.isCancelled, generation == expectedGeneration else { return }

    let preparingStartedAt = ContinuousClock.now
    if t1PreparingAt == nil {
      t1PreparingAt = preparingStartedAt
      let t0ToT1 = elapsedMs(from: t0StartAt, to: preparingStartedAt) ?? -1
      transitionLog.notice("[Timing] T1 preparing hostPrefix=\(String(host.hostKey.prefix(8)), privacy: .public) T0->T1=\(t0ToT1)ms")
      recordTimingSummary(for: host, session: session)
    }
    var sentTakeControlForUnlock = false

    withAnimation(VeilMotion.emphasis) {
      overlayPhase = .preparing(hostKey: host.hostKey)
    }

    while !Task.isCancelled, generation == expectedGeneration {
      switch session.state {
      case .idle:
        await resetOverlayToIdleRespectingDwell(expectedGeneration: expectedGeneration)
        return

      case .failed(let message):
        failAndReturnToCard(message: message, hostKey: host.hostKey, session: session)
        return

      case .awaitingCodeEntry, .verifyingCode, .awaitingPassword, .verifyingPassword:
        withAnimation(VeilMotion.panel) {
          overlayPhase = .idle
          isPairingSheetPresented = true
        }
        await monitorInteractivePairing(host: host, session: session, expectedGeneration: expectedGeneration)
        return

      case .streaming, .reconfiguring:
        let prepElapsed = ContinuousClock.now - preparingStartedAt
        if session.lockedUser != nil {
          if session.controller != .you && !sentTakeControlForUnlock {
            sentTakeControlForUnlock = true
            session.takeControl()
          }
          let lockedMinDwell = min(minimumPreparingDwell, .milliseconds(60))
          if prepElapsed < lockedMinDwell {
            try? await Task.sleep(for: pollInterval)
            continue
          }
          await runUnlockingStage(host: host, session: session, expectedGeneration: expectedGeneration)
          return
        }

        // Session handshake & virtual display are ready (and unlocked): preload launcher payload immediately in background
        // without blocking entry, then enter directly into the 0.22s zoom -> pure-black full-screen launcher.
        if session.launcher == nil && !session.isFetchingLauncher {
          session.fetchLauncher()
        }
        if prepElapsed >= minimumPreparingDwell {
          await runZoomTransitionAndPresent(
            for: host,
            session: session,
            expectedGeneration: expectedGeneration
          )
          return
        }
        try? await Task.sleep(for: pollInterval)

      case .connecting, .startingSession, .reconnecting:
        try? await Task.sleep(for: pollInterval)
      }
    }
  }

  private func runUnlockingStage(
    host: TrustedHost,
    session: PinnaceSessionClient,
    expectedGeneration: UInt64
  ) async {
    guard !Task.isCancelled, generation == expectedGeneration else { return }

    if session.controller != .you {
      session.takeControl()
    }

    wasLockedInAttempt = true
    if t2UnlockingAt == nil {
      let now = ContinuousClock.now
      t2UnlockingAt = now
      let t0ToT2 = elapsedMs(from: t0StartAt, to: now) ?? -1
      let t1ToT2 = elapsedMs(from: t1PreparingAt, to: now) ?? -1
      transitionLog.notice("[Timing] T2 unlocking hostPrefix=\(String(host.hostKey.prefix(8)), privacy: .public) T1->T2=\(t1ToT2)ms T0->T2=\(t0ToT2)ms")
      recordTimingSummary(for: host, session: session)
    }

    withAnimation(VeilMotion.emphasis) {
      overlayPhase = .unlocking(hostKey: host.hostKey)
    }

    while !Task.isCancelled, generation == expectedGeneration {
      switch session.state {
      case .idle:
        await resetOverlayToIdleRespectingDwell(expectedGeneration: expectedGeneration)
        return

      case .failed(let message):
        failAndReturnToCard(message: message, hostKey: host.hostKey, session: session)
        return

      case .awaitingCodeEntry, .verifyingCode, .awaitingPassword, .verifyingPassword:
        withAnimation(VeilMotion.panel) {
          overlayPhase = .idle
          isPairingSheetPresented = true
        }
        await monitorInteractivePairing(host: host, session: session, expectedGeneration: expectedGeneration)
        return

      case .streaming, .reconfiguring:
        if session.lockedUser == nil {
          if t4UnlockedAt == nil {
            t4UnlockedAt = ContinuousClock.now
          }
          if session.launcher == nil && !session.isFetchingLauncher {
            session.fetchLauncher()
          }
          await runZoomTransitionAndPresent(
            for: host,
            session: session,
            expectedGeneration: expectedGeneration
          )
          return
        }
        try? await Task.sleep(for: pollInterval)

      case .connecting, .startingSession, .reconnecting:
        try? await Task.sleep(for: pollInterval)
      }
    }
  }

  private func runZoomTransitionAndPresent(
    for host: TrustedHost,
    session: PinnaceSessionClient,
    expectedGeneration: UInt64
  ) async {
    guard !Task.isCancelled, generation == expectedGeneration else { return }
    if session.lockedUser != nil {
      await runUnlockingStage(host: host, session: session, expectedGeneration: expectedGeneration)
      return
    }
    await waitForMinimumBottomCardDisplay(expectedGeneration: expectedGeneration)
    guard !Task.isCancelled, generation == expectedGeneration else { return }
    if case .idle = session.state {
      resetOverlayToIdle()
      return
    }
    if case .failed(let msg) = session.state {
      failAndReturnToCard(message: msg, hostKey: host.hostKey, session: session)
      return
    }
    if session.lockedUser != nil {
      await runUnlockingStage(host: host, session: session, expectedGeneration: expectedGeneration)
      return
    }
    bottomCardPresentedAt = nil
    activeZoomSourceID = Self.prepareSourceID(for: host.hostKey)

    withAnimation(.smooth(duration: SessionTransitionPolicy.zoomTransitionDuration, extraBounce: 0)) {
      overlayPhase = .zooming(hostKey: host.hostKey)
    }

    if zoomDuration > .zero {
      try? await Task.sleep(for: zoomDuration)
      guard !Task.isCancelled, generation == expectedGeneration else { return }
      if case .idle = session.state {
        resetOverlayToIdle()
        return
      }
      if case .failed(let msg) = session.state {
        failAndReturnToCard(message: msg, hostKey: host.hostKey, session: session)
        return
      }
      if session.lockedUser != nil {
        await runUnlockingStage(host: host, session: session, expectedGeneration: expectedGeneration)
        return
      }
    }

    presentSession(for: host, session: session, expectedGeneration: expectedGeneration)
  }

  private func monitorInteractivePairing(
    host: TrustedHost,
    session: PinnaceSessionClient,
    expectedGeneration: UInt64
  ) async {
    while !Task.isCancelled, generation == expectedGeneration {
      switch session.state {
      case .idle:
        isPairingSheetPresented = false
        await resetOverlayToIdleRespectingDwell(expectedGeneration: expectedGeneration)
        return

      case .failed(let message):
        isPairingSheetPresented = false
        let resolvedKey = session.activeHostKey ?? host.hostKey
        failAndReturnToCard(message: message, hostKey: resolvedKey, session: session)
        return

      case .startingSession, .streaming, .reconfiguring:
        isPairingSheetPresented = false
        let resolvedKey = session.activeHostKey ?? host.hostKey
        let updatedHost = TrustedHost(
          hostKey: resolvedKey,
          name: session.hostInfo?.computerName ?? host.name,
          customName: host.customName,
          addresses: host.addresses,
          platform: host.platform,
          lastConnectedAt: .now,
          interactionMode: host.interactionMode,
          isPinned: host.isPinned
        )
        activeHost = updatedHost
        activeZoomSourceID = Self.prepareSourceID(for: updatedHost.hostKey)
        await runPreparingStage(host: updatedHost, session: session, expectedGeneration: expectedGeneration)
        return

      default:
        try? await Task.sleep(for: pollInterval)
      }
    }
  }

  private func presentSession(
    for host: TrustedHost,
    session: PinnaceSessionClient,
    expectedGeneration: UInt64
  ) {
    guard generation == expectedGeneration else { return }
    activeZoomSourceID = Self.prepareSourceID(for: host.hostKey)

    let now = ContinuousClock.now
    t5PresentedAt = now
    recordTimingSummary(for: host, session: session)
    let t4ToT5 = elapsedMs(from: t4UnlockedAt, to: now) ?? -1
    let t0ToT5 = elapsedMs(from: t0StartAt, to: now) ?? -1
    transitionLog.notice(
      "[Timing] T5 presentSession hostPrefix=\(String(host.hostKey.prefix(8)), privacy: .public) lockedPath=\(self.wasLockedInAttempt) T4->T5=\(t4ToT5)ms T0->T5=\(t0ToT5)ms launcherReady=\(session.launcher != nil)"
    )

    var immediate = Transaction()
    immediate.disablesAnimations = true
    withTransaction(immediate) {
      isSessionPresented = true
    }

    // Clear the underlying zoom scrim once the pure-black full-screen launcher in SessionContainerView has mounted.
    postPresentationCleanupTask?.cancel()
    postPresentationCleanupTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(60))
      guard let self, !Task.isCancelled, self.generation == expectedGeneration, self.isSessionPresented else {
        return
      }
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        self.overlayPhase = .idle
        self.failedContext = nil
        if !host.hostKey.hasPrefix("ephemeral-") {
          self.activeZoomSourceID = Self.cardSourceID(for: host.hostKey)
        }
      }
    }
  }

  #if DEBUG
  public func debugPresentSimulatedSession() {
    generation &+= 1
    var immediate = Transaction()
    immediate.disablesAnimations = true
    withTransaction(immediate) {
      overlayPhase = .idle
      failedContext = nil
      isSessionPresented = true
    }
  }
  #endif

  private func elapsedMs(
    from start: ContinuousClock.Instant?,
    to end: ContinuousClock.Instant?
  ) -> Int? {
    guard let start, let end else { return nil }
    let duration = end - start
    let comps = duration.components
    return Int(comps.seconds * 1000 + comps.attoseconds / 1_000_000_000_000_000)
  }

  private func recordTimingSummary(for host: TrustedHost, session: PinnaceSessionClient) {
    lastTimingSummary = ConnectionTimingSummary(
      hostKeyPrefix: String(host.hostKey.prefix(8)),
      wasLockedPath: wasLockedInAttempt,
      t0ToT1Ms: elapsedMs(from: t0StartAt, to: t1PreparingAt),
      t1ToT2Ms: elapsedMs(from: t1PreparingAt, to: t2UnlockingAt),
      t0ToT2Ms: elapsedMs(from: t0StartAt, to: t2UnlockingAt),
      t4ToT5Ms: elapsedMs(from: t4UnlockedAt, to: t5PresentedAt),
      t0ToT5Ms: elapsedMs(from: t0StartAt, to: t5PresentedAt),
      launcherAlreadyLoadedAtT5: session.launcher != nil
    )
  }

  private func waitForMinimumBottomCardDisplay(expectedGeneration: UInt64) async {
    guard let shownAt = bottomCardPresentedAt else { return }
    let elapsed = ContinuousClock.now - shownAt
    if elapsed < minimumBottomCardDisplayDuration {
      try? await Task.sleep(for: minimumBottomCardDisplayDuration - elapsed)
      guard !Task.isCancelled, generation == expectedGeneration else { return }
    }
  }

  private func resetOverlayToIdleRespectingDwell(expectedGeneration: UInt64) async {
    await waitForMinimumBottomCardDisplay(expectedGeneration: expectedGeneration)
    guard !Task.isCancelled, generation == expectedGeneration else { return }
    bottomCardPresentedAt = nil
    resetOverlayToIdle()
  }

  private func resetOverlayToIdle() {
    bottomCardPresentedAt = nil
    withAnimation(VeilMotion.dismiss) {
      overlayPhase = .idle
      activeHost = nil
      activeZoomSourceID = nil
    }
  }

  private func failAndReturnToCard(
    message: String,
    hostKey: String?,
    session: PinnaceSessionClient
  ) {
    generation &+= 1
    choreographyTask?.cancel()
    choreographyTask = nil
    postPresentationCleanupTask?.cancel()
    postPresentationCleanupTask = nil
    isPairingSheetPresented = false
    isSessionPresented = false

    let previousHost = activeHost
    let previousEndpoints = activeEndpoints
    let singleLine = SessionTransitionPolicy.singleLineErrorMessage(message)
    if let hostKey, !hostKey.isEmpty, !hostKey.hasPrefix("ephemeral-") {
      hostErrors[hostKey] = singleLine
    } else {
      generalError = singleLine
    }

    let friendly = SessionTransitionPolicy.friendlyConnectionErrorMessage(message)
    let resolvedFailedHost = previousHost ?? hostKey.map {
      TrustedHost(hostKey: $0, name: "Mac", addresses: previousEndpoints)
    }

    session.cancel()

    withAnimation(VeilMotion.emphasis) {
      overlayPhase = .idle
      activeHost = nil
      activeZoomSourceID = nil
      if let resolvedFailedHost {
        failedContext = FailedConnectionContext(
          host: resolvedFailedHost,
          endpoints: previousEndpoints.isEmpty ? resolvedFailedHost.addresses : previousEndpoints,
          message: friendly,
          isEphemeral: resolvedFailedHost.hostKey.hasPrefix("ephemeral-")
        )
      }
    }
  }
}
