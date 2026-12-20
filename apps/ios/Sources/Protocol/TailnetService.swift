import Foundation
import Network
import Observation
import os
import PinnaceCore
import PinnaceProtocol
import UIKit

private let tailnetLog = Logger(subsystem: "com.veil.client", category: "Tailnet")

/// Maps Tailscale DERP region IDs (`1...28`, custom `900+`) to readable region labels.
public enum TailscaleDERPRegionCatalog {
  private static let regionNames: [UInt16: String] = [
    1: "New York City (nyc)",
    2: "San Francisco (sfo)",
    3: "Singapore (sin)",
    4: "Frankfurt (fra)",
    5: "Sydney (syd)",
    6: "Bangalore (blr)",
    7: "Tokyo (tok)",
    8: "London (lhr)",
    9: "Dallas (dfw)",
    10: "Seattle (sea)",
    11: "São Paulo (sao)",
    12: "Chicago (ord)",
    13: "Denver (den)",
    14: "Amsterdam (ams)",
    15: "Johannesburg (jnb)",
    16: "Miami (mia)",
    17: "Los Angeles (lax)",
    18: "Paris (par)",
    19: "Madrid (mad)",
    20: "Hong Kong (hkg)",
    21: "Toronto (tor)",
    22: "Warsaw (waw)",
    23: "Dubai (dbi)",
    24: "Ashburn (iad)",
    25: "Nairobi (nai)",
    26: "Helsinki (hel)",
    27: "Nuremberg (nue)",
    28: "Mumbai (bom)",
  ]

  public static func regionName(for id: UInt16) -> String? {
    regionNames[id]
  }

  public static func isCustomRegion(_ id: UInt16?) -> Bool {
    guard let id else { return false }
    return id >= 900
  }

  public static func displayLabel(for id: UInt16?) -> String {
    guard let id, id > 0 else { return "未知" }
    if isCustomRegion(id) {
      return "自建 DERP (#\(id))"
    }
    if let name = regionName(for: id) {
      return "\(name) · #\(id)"
    }
    return "DERP 区域 #\(id)"
  }
}

/// Non-secret metadata decoded from `PinnaceCore.Tailnet.stateJson()`.
public struct TailnetStateMetadata: Sendable, Equatable {
  public let controlURL: String?
  public let hostname: String?
  public let tailnetName: String?
  public let loginName: String?
  public let ipv4: String?
  public let ipv6: String?
  public let hostPeers: [String: String]

  public init(
    controlURL: String?,
    hostname: String?,
    tailnetName: String?,
    loginName: String?,
    ipv4: String?,
    ipv6: String?,
    hostPeers: [String: String]
  ) {
    self.controlURL = controlURL
    self.hostname = hostname
    self.tailnetName = tailnetName
    self.loginName = loginName
    self.ipv4 = ipv4
    self.ipv6 = ipv6
    self.hostPeers = hostPeers
  }

  public static func parse(stateJson: String) -> TailnetStateMetadata? {
    let trimmed = stateJson.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let data = trimmed.data(using: .utf8),
          let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      return nil
    }

    func nonEmptyString(_ key: String) -> String? {
      guard let value = raw[key] as? String else { return nil }
      let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
      return cleaned.isEmpty ? nil : cleaned
    }

    var parsedPeers: [String: String] = [:]
    if let peersDict = raw["host_peers"] as? [String: Any] {
      for (hostKey, rawIP) in peersDict {
        guard let ip = rawIP as? String else { continue }
        let cleanedKey = hostKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedKey.isEmpty, !cleanedIP.isEmpty {
          parsedPeers[cleanedKey] = cleanedIP
        }
      }
    }

    return TailnetStateMetadata(
      controlURL: nonEmptyString("control_url"),
      hostname: nonEmptyString("hostname"),
      tailnetName: nonEmptyString("tailnet_name"),
      loginName: nonEmptyString("login_name"),
      ipv4: nonEmptyString("ipv4"),
      ipv6: nonEmptyString("ipv6"),
      hostPeers: parsedPeers
    )
  }
}

/// Cached `hostKey -> Tailnet IP` mapping persisted in the embedded node's `state_json`.
public struct CachedHostPeerEntry: Sendable, Equatable, Hashable, Identifiable {
  public var id: String { "\(hostKey)-\(ip)" }
  public let hostKey: String
  public let ip: String

  public var shortHostKey: String {
    String(hostKey.prefix(8))
  }
}

/// Live Tailscale & route diagnostics snapshot rendered in `SessionDiagnosticsSheet`.
public struct TailscaleSessionDiagnostics: Sendable, Equatable {
  public let routeSource: ActiveRouteSource?
  public let channelKindTitle: String
  public let deliveryModeTitle: String
  public let isRelayed: Bool
  public let isTailscaleRoute: Bool
  public let peerName: String?
  public let peerIP: String?
  public let peerRoleLabel: String?
  public let cachedEmbeddedPeerIP: String?
  public let endpointDisplay: String
  public let derpRegionID: UInt16?
  public let derpRegionLabel: String
  public let isCustomDerpWarningActive: Bool
  public let handshakeDurationMs: Int?
  public let rttMs: UInt32
  public let carrier: TransportCarrier?
  public let liveThroughputMbps: Double
  public let avgThroughputMbps: Double
  public let peakThroughputMbps: Double
  public let systemTunnelSummary: TailscaleAddressDetector.SystemTunnelSummary
  public let embeddedConnected: Bool
  public let embeddedHostname: String?
  public let embeddedIPv4: String?
  public let embeddedTailnetName: String?
  public let embeddedPeerCount: UInt32
  public let embeddedPreferredDerpDisplay: String
  public let raceReport: ConnectionRaceReport?
}

/// Manages both system Tailscale / VPN tunnel detection (`100.64.0.0/10` and `198.18.0.0/15`) and Veil's embedded
/// userspace `PinnaceCore.Tailnet` node (browser sign-in, Auth Key sign-in, Headscale URL, and DERP/direct dialing).
@MainActor
@Observable
public final class TailnetService {
  public enum EmbeddedState: Equatable, Sendable {
    case off
    case configuring
    case signingIn(URL, loginID: UUID)
    case on(TransportTailnetStatus)
    case error(String)

    public var isSigningIn: Bool {
      if case .signingIn = self { return true }
      return false
    }

    public var authURL: URL? {
      if case .signingIn(let url, _) = self { return url }
      return nil
    }
  }

  public static let shared = TailnetService()

  public private(set) var systemTailnetIPv4: String?
  public private(set) var systemTailnetIPv6: String?
  public private(set) var systemTunnelSummary: TailscaleAddressDetector.SystemTunnelSummary = .empty
  public private(set) var embeddedState: EmbeddedState = .off
  public private(set) var embeddedPreferredDerpID: UInt16?
  public private(set) var embeddedMetadata: TailnetStateMetadata?
  public private(set) var peers: [TransportTailnetPeer] = []
  public private(set) var problem: TransportTailnetProblem?
  public private(set) var savedControlURL: String

  public var hasNativeSystemTailscaleInterface: Bool {
    systemTailnetIPv4 != nil || systemTailnetIPv6 != nil
  }

  public var hasSystemProxyVPNTunnel: Bool {
    systemTunnelSummary.hasProxyVPNTunnel
  }

  public var isSystemTailscaleActive: Bool {
    hasNativeSystemTailscaleInterface || hasSystemProxyVPNTunnel
  }

  public var isEmbeddedRunning: Bool {
    tailnet != nil
  }

  public var activeEmbeddedTailnet: TransportTailnet? {
    tailnet
  }

  public var isEmbeddedConnected: Bool {
    if case .on(let status) = embeddedState {
      return status.connected
    }
    return false
  }

  public var embeddedIPv4: String? {
    if case .on(let status) = embeddedState {
      let trimmed = status.ipv4.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return trimmed
      }
    }
    return embeddedMetadata?.ipv4
  }

  public var embeddedIPv6: String? {
    embeddedMetadata?.ipv6
  }

  public var embeddedHostname: String? {
    embeddedMetadata?.hostname
  }

  public var embeddedTailnetName: String? {
    embeddedMetadata?.tailnetName
  }

  public var embeddedPeerCount: UInt32 {
    if case .on(let status) = embeddedState {
      return status.peerCount
    }
    return 0
  }

  public var preferredDerpDisplay: String {
    TailscaleDERPRegionCatalog.displayLabel(for: embeddedPreferredDerpID)
  }

  public var isCustomDerpRegionSelected: Bool {
    TailscaleDERPRegionCatalog.isCustomRegion(embeddedPreferredDerpID)
  }

  public var cachedHostPeerEntries: [CachedHostPeerEntry] {
    guard let hostPeers = embeddedMetadata?.hostPeers else { return [] }
    return hostPeers
      .map { CachedHostPeerEntry(hostKey: $0.key, ip: $0.value) }
      .sorted { lhs, rhs in
        if lhs.ip != rhs.ip {
          return lhs.ip.localizedStandardCompare(rhs.ip) == .orderedAscending
        }
        return lhs.hostKey < rhs.hostKey
      }
  }

  public var embeddedAccount: String? {
    if case .on(let status) = embeddedState {
      let trimmed = status.account.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return trimmed
      }
    }
    return embeddedMetadata?.loginName
  }

  /// Prefer Mac / Pinnace peers first and same-account peers above others.
  public var macPeers: [TransportTailnetPeer] {
    let filtered = peers.filter { peer in
      let os = peer.os.lowercased()
      return os != "ios" && os != "android"
    }
    return filtered.sorted { lhs, rhs in
      if lhs.sameUser != rhs.sameUser {
        return lhs.sameUser
      }
      if lhs.isMacHostCandidate != rhs.isMacHostCandidate {
        return lhs.isMacHostCandidate
      }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
  }

  public var settingsSummaryText: String {
    switch embeddedState {
    case .on(let status):
      if let problem = status.problem, problem.requiresReauthentication {
        return "需重新登录"
      }
      if !status.ipv4.isEmpty {
        return "已连 · \(status.ipv4)"
      }
      return status.connected ? "已连接" : "重连中"
    case .signingIn:
      return "等待授权"
    case .configuring:
      return "配置中"
    case .error:
      return "异常"
    case .off:
      if let systemIP = systemTailnetIPv4 {
        return "系统 VPN · \(systemIP)"
      }
      if let proxyIP = systemTunnelSummary.proxyTunnelIPv4 {
        return "代理 VPN · \(proxyIP)"
      }
      return "未启用"
    }
  }

  private let machineKeyStore: KeychainBlobStore
  private let stateJsonStore: KeychainBlobStore
  private let controlURLStore: KeychainBlobStore
  private let systemTunnelProvider: @Sendable () -> TailscaleAddressDetector.SystemTunnelSummary

  @ObservationIgnored
  private var tailnet: TransportTailnet?
  @ObservationIgnored
  private var activeLogin: TransportTailnetLogin?
  @ObservationIgnored
  private var loginTask: Task<Void, Never>?
  @ObservationIgnored
  private var watchTask: Task<Void, Never>?
  @ObservationIgnored
  private var resumeTask: Task<Void, Never>?
  @ObservationIgnored
  private var pathMonitor: NWPathMonitor?

  public init(
    startMonitoring: Bool = true,
    systemTunnelProvider: @escaping @Sendable () -> TailscaleAddressDetector.SystemTunnelSummary = {
      TailscaleAddressDetector.currentSystemTunnelSummary()
    }
  ) {
    self.systemTunnelProvider = systemTunnelProvider
    self.machineKeyStore = KeychainBlobStore(
      service: "com.veil.client.tailnet",
      account: "machine-key",
      fallbackFileName: "tailnet-machine-key.txt"
    )
    self.stateJsonStore = KeychainBlobStore(
      service: "com.veil.client.tailnet",
      account: "state-json",
      fallbackFileName: "tailnet-state.json"
    )
    self.controlURLStore = KeychainBlobStore(
      service: "com.veil.client.tailnet",
      account: "control-url",
      fallbackFileName: "tailnet-control-url.txt"
    )

    if let data = controlURLStore.load().data,
       let raw = String(data: data, encoding: .utf8)
    {
      self.savedControlURL = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
      self.savedControlURL = ""
    }

    refreshSystemStatus()
    if startMonitoring {
      startPathMonitor()
      if let stateData = stateJsonStore.load().data,
         let stateJson = String(data: stateData, encoding: .utf8),
         !stateJson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        self.embeddedMetadata = TailnetStateMetadata.parse(stateJson: stateJson)
        embeddedState = .configuring
        resumeTask = Task { [weak self] in
          await self?.resumeSavedNode(stateJson: stateJson)
        }
      }
    }
  }

  deinit {
    pathMonitor?.cancel()
  }

  public func refreshSystemStatus() {
    let summary = systemTunnelProvider()
    if systemTunnelSummary != summary {
      systemTunnelSummary = summary
    }
    if systemTailnetIPv4 != summary.tailnetIPv4 {
      systemTailnetIPv4 = summary.tailnetIPv4
    }
    if systemTailnetIPv6 != summary.tailnetIPv6 {
      systemTailnetIPv6 = summary.tailnetIPv6
    }
  }

  public func waitUntilInitialized() async {
    if let resumeTask {
      await resumeTask.value
    }
  }

  public func hasPeerIP(_ ip: String) -> Bool {
    let normalized = ip.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty else { return false }
    if tailnet?.hasPeerIP(normalized) == true {
      return true
    }
    return cachedHostPeerEntries.contains { $0.ip == normalized }
  }

  public func cachedPeerIP(forHostKey hostKey: String?) -> String? {
    guard let trimmed = hostKey?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty,
          let ip = embeddedMetadata?.hostPeers[trimmed]
    else {
      return nil
    }
    return TailscaleAddressDetector.isTailnetAddress(ip) ? ip : nil
  }

  /// Resolves the Tailnet peer IP corresponding to a host's saved addresses or name, if known to the embedded node.
  public func matchingPeerIP(for endpoints: [HostEndpoint], hostName: String? = nil) -> String? {
    for endpoint in endpoints
    where TailscaleAddressDetector.isTailnetIPv4(endpoint.host)
      || TailscaleAddressDetector.isTailnetIPv6(endpoint.host)
    {
      if hasPeerIP(endpoint.host) {
        return endpoint.host
      }
    }
    guard let rawName = hostName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty else {
      return nil
    }
    let normalizedTarget = Self.normalizePeerMatchName(rawName)
    guard !normalizedTarget.isEmpty else { return nil }
    if let matched = macPeers.first(where: { Self.normalizePeerMatchName($0.name) == normalizedTarget }) {
      return matched.ip
    }
    if let prefixMatched = macPeers.first(where: {
      let peerNorm = Self.normalizePeerMatchName($0.name)
      return !peerNorm.isEmpty && (peerNorm.contains(normalizedTarget) || normalizedTarget.contains(peerNorm))
    }) {
      return prefixMatched.ip
    }
    return nil
  }

  public func signInWithBrowser(controlURL: String? = nil) {
    cancelInFlightLogin()
    tearDownNodeOnly()
    problem = nil

    let normalizedControl = Self.normalizedControlURL(controlURL)
    persistControlURL(normalizedControl)
    embeddedState = .configuring

    loginTask = Task { [weak self] in
      guard let self else { return }
      do {
        let machineKey = try self.loadOrCreateMachineKey()
        let login = try await TransportTailnetLogin.start(
          controlURL: normalizedControl,
          hostname: Self.deviceHostname(),
          machineKey: machineKey
        )
        guard !Task.isCancelled else {
          login.cancel()
          return
        }
        self.activeLogin = login
        let rawAuthURL = login.authURL().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawAuthURL), !rawAuthURL.isEmpty else {
          login.cancel()
          self.activeLogin = nil
          throw TransportTailnetProblem.noLoginLink
        }
        self.embeddedState = .signingIn(url, loginID: UUID())

        let stateJson = try await login.waitAuthorized()
        self.activeLogin = nil
        guard !Task.isCancelled else { return }
        try self.saveStateJson(stateJson)
        try await self.startNode(stateJson: stateJson)
      } catch is CancellationError {
        self.activeLogin = nil
        if self.tailnet == nil {
          self.embeddedState = .off
        }
      } catch {
        self.activeLogin = nil
        tailnetLog.error("Browser Tailscale sign-in failed: \(error.localizedDescription, privacy: .public)")
        self.embeddedState = .error(error.localizedDescription)
      }
    }
  }

  public func signInWithAuthKey(_ authKey: String, controlURL: String? = nil) async {
    let trimmedKey = authKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedKey.isEmpty else {
      embeddedState = .error("请输入有效的 Auth Key。")
      return
    }

    cancelInFlightLogin()
    tearDownNodeOnly()
    problem = nil

    let normalizedControl = Self.normalizedControlURL(controlURL)
    persistControlURL(normalizedControl)
    embeddedState = .configuring

    do {
      let machineKey = try loadOrCreateMachineKey()
      let stateJson = try await TailnetTransportHelpers.loginWithAuthKey(
        controlURL: normalizedControl,
        hostname: Self.deviceHostname(),
        authKey: trimmedKey,
        machineKey: machineKey
      )
      try saveStateJson(stateJson)
      try await startNode(stateJson: stateJson)
    } catch {
      tailnetLog.error("Auth-key Tailscale sign-in failed: \(error.localizedDescription, privacy: .public)")
      embeddedState = .error(error.localizedDescription)
    }
  }

  public func cancelSignIn() {
    cancelInFlightLogin()
    if tailnet == nil {
      embeddedState = .off
    }
  }

  public func signOut() async {
    resumeTask?.cancel()
    resumeTask = nil
    cancelInFlightLogin()
    watchTask?.cancel()
    watchTask = nil

    let existingNode = tailnet
    tailnet = nil
    peers = []
    problem = nil
    embeddedPreferredDerpID = nil
    embeddedMetadata = nil
    embeddedState = .off
    stateJsonStore.delete()

    if let existingNode {
      await existingNode.logout()
      existingNode.close()
    }
  }

  public func dial(
    identity: TransportIdentity,
    hostKey: String?,
    ip: String?,
    allowDerp: Bool
  ) async throws -> (any PinnaceConnectionProtocol)? {
    await waitUntilInitialized()
    guard let tailnet else { return nil }
    return try await tailnet.dial(
      identity: identity,
      hostKey: hostKey,
      ip: ip,
      allowDerp: allowDerp
    )
  }

  // MARK: - Private Lifecycle

  private func resumeSavedNode(stateJson: String) async {
    defer { resumeTask = nil }
    do {
      try await startNode(stateJson: stateJson)
    } catch is CancellationError {
      if tailnet == nil {
        embeddedState = .off
      }
    } catch {
      tailnetLog.error("Resume saved Tailnet state failed: \(error.localizedDescription, privacy: .public)")
      embeddedState = .error(error.localizedDescription)
    }
  }

  private func startNode(stateJson: String) async throws {
    tearDownNodeOnly()
    let node = try await TransportTailnet.resume(stateJson: stateJson)
    tailnet = node

    let initialStatus = node.status()
    peers = node.peers()
    problem = initialStatus.problem
    embeddedPreferredDerpID = Self.extractPreferredDerpID(from: node)
    let currentJson = node.stateJson()
    embeddedMetadata = TailnetStateMetadata.parse(stateJson: currentJson.isEmpty ? stateJson : currentJson)
    embeddedState = .on(initialStatus)
    persistNodeStateIfChanged(node, previous: stateJson)

    watchTask = Task { [weak self] in
      var lastSaved = stateJson
      while !Task.isCancelled, let next = await node.nextStatus() {
        guard let self else { break }
        self.peers = node.peers()
        self.problem = next.problem
        self.embeddedPreferredDerpID = Self.extractPreferredDerpID(from: node)
        self.embeddedState = .on(next)

        let updatedJson = node.stateJson()
        if !updatedJson.isEmpty {
          self.embeddedMetadata = TailnetStateMetadata.parse(stateJson: updatedJson)
          if updatedJson != lastSaved {
            lastSaved = updatedJson
            try? self.saveStateJson(updatedJson)
          }
        }
        if let problem = next.problem, problem.requiresReauthentication {
          self.stateJsonStore.delete()
        }
      }
    }
  }

  private func cancelInFlightLogin() {
    loginTask?.cancel()
    loginTask = nil
    activeLogin?.cancel()
    activeLogin = nil
  }

  private func tearDownNodeOnly() {
    watchTask?.cancel()
    watchTask = nil
    if let existing = tailnet {
      tailnet = nil
      existing.close()
    }
    peers = []
    embeddedPreferredDerpID = nil
    embeddedMetadata = nil
  }

  /// Extracts `PinnaceCore.TailnetStatus.preferredDerp` safely without altering `PinnaceTransport.swift`.
  private static func extractPreferredDerpID(from node: TransportTailnet) -> UInt16? {
    for child in Mirror(reflecting: node).children {
      if child.label == "raw", let rawTailnet = child.value as? PinnaceCore.Tailnet {
        let id = rawTailnet.status().preferredDerp
        return id > 0 ? id : nil
      }
    }
    return nil
  }

  private func startPathMonitor() {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.refreshSystemStatus()
      }
    }
    monitor.start(queue: DispatchQueue(label: "com.veil.tailnet.path-monitor"))
    pathMonitor = monitor
  }

  private func loadOrCreateMachineKey() throws -> String {
    if let data = machineKeyStore.load().data,
       let existing = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
       !existing.isEmpty
    {
      return existing
    }
    let generated = TailnetTransportHelpers.generateMachineKey()
    try machineKeyStore.save(Data(generated.utf8))
    return generated
  }

  private func saveStateJson(_ json: String) throws {
    try stateJsonStore.save(Data(json.utf8))
  }

  private func persistNodeStateIfChanged(_ node: TransportTailnet, previous: String) {
    let latest = node.stateJson()
    if !latest.isEmpty, latest != previous {
      try? saveStateJson(latest)
    }
  }

  private func persistControlURL(_ normalized: String?) {
    let value = normalized ?? ""
    savedControlURL = value
    if value.isEmpty {
      controlURLStore.delete()
    } else {
      _ = try? controlURLStore.save(Data(value.utf8))
    }
  }

  private static func normalizedControlURL(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  private static func deviceHostname() -> String {
    let base = Pairing.deviceName(UIDevice.current.name)
      .lowercased()
      .replacingOccurrences(of: #"[^a-z0-9-]+"#, with: "-", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let prefix = base.isEmpty ? "veil" : String(base.prefix(40))
    return "\(prefix)-veil"
  }

  private static func normalizePeerMatchName(_ name: String) -> String {
    var lower = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if let dot = lower.firstIndex(of: ".") {
      lower = String(lower[..<dot])
    }
    if lower.hasSuffix("-pinnace") {
      lower = String(lower.dropLast("-pinnace".count))
    }
    return lower.replacingOccurrences(of: #"[^a-z0-9]"#, with: "", options: .regularExpression)
  }
}
