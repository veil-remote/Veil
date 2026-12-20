import Foundation
import os
import PinnaceCore
import PinnaceProtocol

private let coreLog = Logger(subsystem: "com.veil.client", category: "PinnaceCore")

private final class CoreLogBridge: PinnaceCore.LogSink, @unchecked Sendable {
  private static let installOnce: Void = {
    PinnaceCore.setLogSink(sink: CoreLogBridge())
  }()

  static func ensureInstalled() {
    _ = installOnce
  }

  func record(level: String, target: String, message: String) {
    let lower = message.lowercased()
    if lower.contains("credential") || lower.contains("password") || lower.contains("secret") || lower.contains("token") {
      coreLog.notice("[\(level, privacy: .public)] \(target, privacy: .public): <redacted>")
      return
    }
    let upper = level.uppercased()
    if upper == "ERROR" {
      coreLog.error("\(target, privacy: .public): \(message, privacy: .public)")
    } else if upper == "WARN" {
      coreLog.warning("\(target, privacy: .public): \(message, privacy: .public)")
    } else {
      coreLog.notice("\(target, privacy: .public): \(message, privacy: .public)")
    }
  }
}

public enum TransportCarrier: Sendable, Equatable {
  case stream
  case quic

  public var displayName: String {
    switch self {
    case .stream: "TCP"
    case .quic: "QUIC"
    }
  }
}

public struct TransportFrame: Sendable, Equatable {
  public var channel: RelayChannel
  public var payload: Data
  public var tookUs: UInt32

  public init(channel: RelayChannel, payload: Data, tookUs: UInt32 = 0) {
    self.channel = channel
    self.payload = payload
    self.tookUs = tookUs
  }
}

public enum TransportError: Error, Equatable, LocalizedError, Sendable {
  case protocolViolation(String)
  case dead(String)
  case closed
  case unreachable
  case network(String)
  case identity(String)

  public var errorDescription: String? {
    switch self {
    case .protocolViolation(let detail): "协议校验失败：\(detail)"
    case .dead(let detail): "连接超时（\(detail)）"
    case .closed: "连接已关闭。"
    case .unreachable: "无法连接到指定地址。"
    case .network(let detail): "网络错误：\(detail)"
    case .identity(let detail): "设备证书校验失败：\(detail)"
    }
  }
}

/// Isolated P-256 TLS identity backed by `PinnaceCore.Identity` so `PinnaceCore` types stay confined to this file.
public final class TransportIdentity: @unchecked Sendable {
  fileprivate let raw: PinnaceCore.Identity

  private init(_ raw: PinnaceCore.Identity) {
    self.raw = raw
  }

  public static func generate() throws -> TransportIdentity {
    do {
      return TransportIdentity(try PinnaceCore.Identity.generate())
    } catch {
      throw TransportError.from(error)
    }
  }

  public static func fromDER(certificate: Data, privateKey: Data) throws -> TransportIdentity {
    do {
      return TransportIdentity(try PinnaceCore.Identity.fromDer(certificate: certificate, privateKey: privateKey))
    } catch {
      throw TransportError.from(error)
    }
  }

  public var key: String { raw.key() }
  public var certificate: Data { raw.certificate() }
  public var privateKey: Data { raw.privateKey() }
}

public enum TransportPathKind: String, Sendable, Equatable, Hashable {
  case direct
  case lan
  case punched
  case peerRelay
  case relayed
  case unknown

  public var displayName: String {
    switch self {
    case .direct: "直连"
    case .lan: "局域网"
    case .punched: "P2P 打洞"
    case .peerRelay: "对等中转"
    case .relayed: "中转"
    case .unknown: "未知"
    }
  }

  public var isRelay: Bool {
    switch self {
    case .peerRelay, .relayed: true
    case .direct, .lan, .punched, .unknown: false
    }
  }
}

public enum ActiveRouteSource: String, Sendable, Equatable, Hashable {
  case lan
  case systemTailscale
  case embeddedTailnetDirect
  case embeddedTailnetRelay
  case cloudflareP2P
  case cloudflareRelay
  case internet

  public var displayName: String {
    switch self {
    case .lan: "局域网直连"
    case .systemTailscale: "Tailscale 直连"
    case .embeddedTailnetDirect: "Tailscale 直连"
    case .embeddedTailnetRelay: "Tailscale 中继"
    case .cloudflareP2P: "Cloudflare 直连"
    case .cloudflareRelay: "Cloudflare 中继"
    case .internet: "直连"
    }
  }

  public var connectedStatusLabel: String {
    switch self {
    case .lan: "已通过局域网直连"
    case .systemTailscale, .embeddedTailnetDirect: "已通过 Tailscale 直连"
    case .embeddedTailnetRelay: "已通过 Tailscale 中继"
    case .cloudflareP2P: "已通过 Cloudflare 直连"
    case .cloudflareRelay: "已通过 Cloudflare 中继"
    case .internet: "已通过直连"
    }
  }

  public var shortSymbolName: String {
    switch self {
    case .lan: "wifi"
    case .systemTailscale, .embeddedTailnetDirect, .embeddedTailnetRelay: "network"
    case .cloudflareP2P, .cloudflareRelay: "cloud"
    case .internet: "globe"
    }
  }

  public var isDirect: Bool {
    switch self {
    case .lan, .systemTailscale, .embeddedTailnetDirect, .cloudflareP2P, .internet: true
    case .embeddedTailnetRelay, .cloudflareRelay: false
    }
  }

  public var isTailscale: Bool {
    switch self {
    case .systemTailscale, .embeddedTailnetDirect, .embeddedTailnetRelay: true
    default: false
    }
  }

  public var isCloudflare: Bool {
    switch self {
    case .cloudflareP2P, .cloudflareRelay: true
    default: false
    }
  }
}

public protocol PinnaceConnectionProtocol: AnyObject, Sendable {
  func carrier() -> TransportCarrier
  func rttMs() -> UInt32
  func peerKey() -> String
  func peerIp() -> String
  func pathKind() -> TransportPathKind
  func isSameTailnetUser() -> Bool
  func send(frame: TransportFrame) async throws
  func recv() async throws -> TransportFrame
  func admit()
  func enterSession()
  func close()
}

public extension PinnaceConnectionProtocol {
  func pathKind() -> TransportPathKind { .unknown }
  func isSameTailnetUser() -> Bool { false }
}

public protocol PinnaceTransportProtocol: Sendable {
  func connect(
    identity: TransportIdentity,
    host: String,
    port: UInt16,
    hostKey: String?
  ) async throws -> any PinnaceConnectionProtocol

  func connectCached(
    identity: TransportIdentity,
    hostKey: String
  ) async throws -> any PinnaceConnectionProtocol
}

public extension PinnaceTransportProtocol {
  func connectCached(
    identity: TransportIdentity,
    hostKey: String
  ) async throws -> any PinnaceConnectionProtocol {
    throw TransportError.unreachable
  }
}

public final class CoreConnectionAdapter: PinnaceConnectionProtocol, @unchecked Sendable {
  private let raw: PinnaceCore.Connection

  fileprivate init(_ raw: PinnaceCore.Connection) {
    self.raw = raw
  }

  public func carrier() -> TransportCarrier {
    switch raw.carrier() {
    case .stream: .stream
    case .quic: .quic
    }
  }

  public func rttMs() -> UInt32 { raw.rttMs() }
  public func peerKey() -> String { raw.peerKey() }
  public func peerIp() -> String { raw.peerIp() }
  public func pathKind() -> TransportPathKind { raw.pathKind().transportPathKind }
  public func isSameTailnetUser() -> Bool { false }

  public func send(frame: TransportFrame) async throws {
    do {
      let coreFrame = PinnaceCore.Frame(channel: frame.channel.coreChannel, payload: frame.payload, tookUs: frame.tookUs)
      try await raw.send(frame: coreFrame)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func recv() async throws -> TransportFrame {
    do {
      let received = try await raw.recv()
      return TransportFrame(
        channel: received.channel.relayChannel,
        payload: received.payload,
        tookUs: received.tookUs
      )
    } catch {
      throw TransportError.from(error)
    }
  }

  public func admit() { raw.admit() }
  public func enterSession() { raw.enterSession() }
  public func close() { raw.close() }
}

public struct CoreTransport: PinnaceTransportProtocol {
  public init() {
    CoreLogBridge.ensureInstalled()
  }

  public func connect(
    identity: TransportIdentity,
    host: String,
    port: UInt16,
    hostKey: String?
  ) async throws -> any PinnaceConnectionProtocol {
    do {
      let conn = try await PinnaceCore.connect(
        identity: identity.raw,
        host: host,
        port: port,
        hostKey: hostKey
      )
      return CoreConnectionAdapter(conn)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func connectCached(
    identity: TransportIdentity,
    hostKey: String
  ) async throws -> any PinnaceConnectionProtocol {
    do {
      let conn = try await PinnaceCore.connectCached(
        identity: identity.raw,
        hostKey: hostKey
      )
      return CoreConnectionAdapter(conn)
    } catch {
      throw TransportError.from(error)
    }
  }
}

// MARK: - ICE / Cloudflare P2P & TURN Transport Wrapper

public struct TransportIceCredentials: Sendable, Equatable {
  public let ufrag: String
  public let pwd: String
}

public enum TransportIceMapping: Sendable, Equatable {
  case independent
  case dependent
  case unknown

  public init(_ signalMapping: SignalBody.Mapping) {
    switch signalMapping {
    case .independent: self = .independent
    case .dependent: self = .dependent
    case .unknown: self = .unknown
    }
  }

  public var signalMapping: SignalBody.Mapping {
    switch self {
    case .independent: .independent
    case .dependent: .dependent
    case .unknown: .unknown
    }
  }

  fileprivate init(_ core: PinnaceCore.Mapping) {
    switch core {
    case .independent: self = .independent
    case .dependent: self = .dependent
    case .unknown: self = .unknown
    }
  }

  fileprivate var core: PinnaceCore.Mapping {
    switch self {
    case .independent: .independent
    case .dependent: .dependent
    case .unknown: .unknown
    }
  }
}

public final class TransportIceAgent: @unchecked Sendable {
  private let raw: PinnaceCore.IceAgent

  private init(_ raw: PinnaceCore.IceAgent) {
    self.raw = raw
  }

  public static func gather(servers: [IceServerEntry]) async throws -> TransportIceAgent {
    CoreLogBridge.ensureInstalled()
    let flatServers = servers.flatMap { entry in
      entry.urls
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .map { url in
          PinnaceCore.IceServer(
            url: url,
            username: entry.username ?? "",
            credential: entry.credential ?? ""
          )
        }
    }
    do {
      return TransportIceAgent(try await PinnaceCore.IceAgent.gather(servers: flatServers))
    } catch {
      throw TransportError.from(error)
    }
  }

  public func candidates() async throws -> [String] {
    do {
      return try await raw.candidates()
    } catch {
      throw TransportError.from(error)
    }
  }

  public func credentials() async throws -> TransportIceCredentials {
    do {
      let creds = try await raw.credentials()
      return TransportIceCredentials(ufrag: creds.ufrag, pwd: creds.pwd)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func mapping() async throws -> TransportIceMapping {
    do {
      return TransportIceMapping(try await raw.mapping())
    } catch {
      throw TransportError.from(error)
    }
  }

  public func addRemote(candidates: [String], mapping: TransportIceMapping) async throws {
    do {
      try await raw.addRemote(candidates: candidates, mapping: mapping.core)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func dial(
    identity: TransportIdentity,
    remoteUfrag: String,
    remotePwd: String,
    hostKey: String
  ) async throws -> any PinnaceConnectionProtocol {
    do {
      let conn = try await raw.dial(
        identity: identity.raw,
        remoteUfrag: remoteUfrag,
        remotePwd: remotePwd,
        hostKey: hostKey
      )
      return CoreConnectionAdapter(conn)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func cancel() {
    // PinnaceCore.IceAgent cancels automatically when deallocated.
  }
}

// MARK: - Embedded Userspace Tailnet Wrapper

public struct TransportTailnetPeer: Sendable, Equatable, Hashable, Identifiable {
  public let ip: String
  public let name: String
  public let os: String
  public let sameUser: Bool

  public var id: String { "\(ip)-\(name)" }

  public var isMacHostCandidate: Bool {
    let lowerOS = os.lowercased()
    if lowerOS == "ios" || lowerOS == "android" {
      return false
    }
    return lowerOS == "macos" || name.lowercased().hasSuffix("-pinnace")
  }
}

public enum TransportTailnetProblem: Error, Equatable, Hashable, Sendable, LocalizedError {
  case nodeRemoved
  case keyExpired
  case noLoginLink
  case loginTimedOut
  case loginEnded
  case badState(String)
  case refused(String)
  case other(String)

  public var requiresReauthentication: Bool {
    switch self {
    case .nodeRemoved, .keyExpired: true
    default: false
    }
  }

  public var errorDescription: String? {
    switch self {
    case .nodeRemoved:
      "该设备节点已从 Tailscale 管理后台移除，请重新登录。"
    case .keyExpired:
      "Tailscale 节点密钥已过期，请重新登录。"
    case .noLoginLink:
      "Tailscale 控制服务器未返回授权链接。"
    case .loginTimedOut:
      "Tailscale 网页授权已超时，请重试。"
    case .loginEnded:
      "Tailscale 登录流程已取消或结束。"
    case .badState(let detail):
      detail.isEmpty ? "Tailscale 本地节点状态已损坏，请重新登录。" : "Tailscale 状态异常：\(detail)"
    case .refused(let message):
      message.isEmpty ? "Tailscale 控制服务器拒绝了连接请求。" : "Tailscale 拒绝连接：\(message)"
    case .other(let detail):
      detail.isEmpty ? "Tailscale 连接出现异常。" : detail
    }
  }
}

public struct TransportTailnetStatus: Sendable, Equatable, Hashable {
  public let connected: Bool
  public let account: String
  public let ipv4: String
  public let peerCount: UInt32
  public let problem: TransportTailnetProblem?

  fileprivate init(_ core: PinnaceCore.TailnetStatus) {
    self.connected = core.connected
    self.account = core.account
    self.ipv4 = core.ipv4
    self.peerCount = core.peerCount
    self.problem = core.error.isEmpty ? nil : .other(core.error)
  }
}

public final class TransportTailnet: @unchecked Sendable {
  private let raw: PinnaceCore.Tailnet

  private init(_ raw: PinnaceCore.Tailnet) {
    self.raw = raw
  }

  public static func resume(stateJson: String) async throws -> TransportTailnet {
    do {
      return TransportTailnet(try await PinnaceCore.Tailnet.resume(stateJson: stateJson))
    } catch {
      throw TransportError.from(error)
    }
  }

  public func status() -> TransportTailnetStatus {
    TransportTailnetStatus(raw.status())
  }

  public func nextStatus() async -> TransportTailnetStatus? {
    await raw.nextStatus().map(TransportTailnetStatus.init)
  }

  public func peers() -> [TransportTailnetPeer] {
    []
  }

  public func hasPeerIP(_ ip: String) -> Bool {
    false
  }

  public func stateJson() -> String {
    raw.stateJson()
  }

  public func dial(
    identity: TransportIdentity,
    hostKey: String?,
    ip: String?,
    allowDerp: Bool
  ) async throws -> (any PinnaceConnectionProtocol)? {
    guard let hostKey, !hostKey.isEmpty else { return nil }
    do {
      guard let conn = try await raw.dial(
        identity: identity.raw,
        hostKey: hostKey,
        allowDerp: allowDerp
      ) else {
        return nil
      }
      return CoreConnectionAdapter(conn)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func logout() async {
    await raw.logout()
  }

  public func close() {
    raw.close()
  }
}

public final class TransportTailnetLogin: @unchecked Sendable {
  private let raw: PinnaceCore.TailnetLogin

  private init(_ raw: PinnaceCore.TailnetLogin) {
    self.raw = raw
  }

  public static func start(
    controlURL: String?,
    hostname: String,
    machineKey: String
  ) async throws -> TransportTailnetLogin {
    do {
      let login = try await PinnaceCore.TailnetLogin.start(
        controlUrl: controlURL,
        hostname: hostname,
        machineKey: machineKey
      )
      return TransportTailnetLogin(login)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func authURL() -> String {
    raw.authUrl()
  }

  public func waitAuthorized() async throws -> String {
    do {
      return try await raw.waitAuthorized()
    } catch {
      throw TransportError.from(error)
    }
  }

  public func cancel() {
    raw.cancel()
  }
}

public enum TailnetTransportHelpers {
  public static func generateMachineKey() -> String {
    PinnaceCore.tailnetGenerateMachineKey()
  }

  public static func loginWithAuthKey(
    controlURL: String?,
    hostname: String,
    authKey: String,
    machineKey: String
  ) async throws -> String {
    do {
      return try await PinnaceCore.tailnetLoginWithAuthKey(
        controlUrl: controlURL,
        hostname: hostname,
        authKey: authKey,
        machineKey: machineKey
      )
    } catch {
      throw TransportError.from(error)
    }
  }
}

/// Loopback listener wrapper used by tests without importing `PinnaceCore` outside `PinnaceTransport.swift`.
public final class PinnaceListenerAdapter: @unchecked Sendable {
  private let raw: PinnaceCore.Listener
  public let port: UInt16

  private init(raw: PinnaceCore.Listener) {
    self.raw = raw
    self.port = raw.port()
  }

  public static func bind(identity: TransportIdentity, port: UInt16 = 0) async throws -> PinnaceListenerAdapter {
    do {
      let listener = try await PinnaceCore.Listener.bind(identity: identity.raw, port: port)
      return PinnaceListenerAdapter(raw: listener)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func accept() async throws -> any PinnaceConnectionProtocol {
    do {
      let conn = try await raw.accept()
      return CoreConnectionAdapter(conn)
    } catch {
      throw TransportError.from(error)
    }
  }

  public func close() {
    raw.close()
  }
}

private extension PinnaceCore.PathKind {
  var transportPathKind: TransportPathKind {
    switch self {
    case .direct: .direct
    case .lan: .lan
    case .punched: .punched
    case .relayed: .relayed
    case .unknown: .unknown
    }
  }
}

private extension RelayChannel {
  var coreChannel: PinnaceCore.Channel {
    switch self {
    case .control: .control
    case .video: .video
    case .audio: .audio
    case .input: .input
    case .blob: .blob
    case .ping: .ping
    case .pong: .pong
    case .report: .report
    case .videoPart: .videoPart
    case .bottle: .bottle
    }
  }
}

private extension PinnaceCore.Channel {
  var relayChannel: RelayChannel {
    switch self {
    case .control: .control
    case .video: .video
    case .audio: .audio
    case .input: .input
    case .blob: .blob
    case .ping: .ping
    case .pong: .pong
    case .report: .report
    case .videoPart: .videoPart
    case .bottle: .bottle
    }
  }
}

private extension TransportError {
  static func from(_ error: Error) -> TransportError {
    if let existing = error as? TransportError {
      return existing
    }
    guard let pinnace = error as? PinnaceCore.PinnaceError else {
      return .network(error.localizedDescription)
    }
    switch pinnace {
    case .Protocol(let detail): return .protocolViolation(detail)
    case .Dead(let detail): return .dead(detail)
    case .Closed: return .closed
    case .Network(let detail): return .network(detail)
    case .Identity(let detail): return .identity(detail)
    }
  }
}
