import AuthenticationServices
import Foundation
import Observation
import os
import PinnaceCloudflare
import PinnaceProtocol
import UIKit

private let cfLog = Logger(subsystem: "com.veil.client", category: "Cloudflare")

/// Manages Cloudflare remote access (`v0.1.4` §11): OAuth PKCE (when configured) & scoped API token credentials
/// stored in Keychain, `"pinnace"` D1 mailbox discovery, `AccountHost` listing, `CloudflareUsage` quota telemetry,
/// and ICE / Realtime TURN signaling + dialing.
@MainActor
@Observable
public final class CloudflareRemoteService: NSObject {
  public enum AuthKind: Equatable, Sendable {
    case none
    case oauth
    case apiToken
  }

  public static let shared = CloudflareRemoteService()

  private static let paysForWorkersDefaultsKey = "veil.cloudflare.paysForWorkers"
  private static let selectedAccountDefaultsKey = "veil.cloudflare.selectedAccountID"

  public static let oauthCallbackScheme = "veil"
  public static let oauthCallbackHost = "oauth"
  public static let oauthCallbackPath = "/callback"

  public static func isExpectedOAuthCallbackURL(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == oauthCallbackScheme,
          url.host?.lowercased() == oauthCallbackHost
    else {
      return false
    }
    return url.path == oauthCallbackPath
  }

  public let oauthClientID: String
  public let oauthRedirectURL: URL?

  public var isOAuthConfigured: Bool {
    !oauthClientID.isEmpty && oauthRedirectURL != nil
  }

  public private(set) var authKind: AuthKind = .none
  public private(set) var authenticatingKind: AuthKind?
  public var isAuthenticating: Bool {
    authenticatingKind != nil
  }
  public private(set) var isRefreshing: Bool = false
  public private(set) var accounts: [CloudflareAPI.Account] = []
  public private(set) var account: CloudflareAPI.Account?
  public private(set) var mailbox: Mailbox?
  public private(set) var hasMailbox: Bool = false
  public private(set) var hosts: [AccountHost] = []
  public private(set) var usage: CloudflareUsage?
  public private(set) var usageLastFetchedAt: Date?
  public private(set) var usageError: String?
  public private(set) var lastError: String?

  public var paysForWorkers: Bool {
    didSet {
      defaults.set(paysForWorkers, forKey: Self.paysForWorkersDefaultsKey)
    }
  }

  public var isSignedIn: Bool {
    authKind != .none
  }

  public var settingsSummaryText: String {
    guard isSignedIn else { return "未登录" }
    if hasMailbox {
      if !hosts.isEmpty {
        return "已就绪 · \(hosts.count) 台 Mac"
      }
      return account?.name ?? "已连接"
    }
    return account != nil ? "待创建信箱" : "已配置"
  }

  private let defaults: UserDefaults
  private let tokensStore: KeychainBlobStore
  private let apiTokenStore: KeychainBlobStore
  private let mailboxStore: KeychainBlobStore

  @ObservationIgnored
  private var authEpoch: Int = 0
  @ObservationIgnored
  private var oauthSession: CloudflareSession?
  @ObservationIgnored
  private var staticAPIToken: String?
  @ObservationIgnored
  private var webAuthSession: ASWebAuthenticationSession?
  @ObservationIgnored
  private var oauthCallbackContinuation: CheckedContinuation<URL, Error>?
  @ObservationIgnored
  private var refreshTask: Task<Void, Never>?

  public init(
    defaults: UserDefaults = .standard,
    oauthClientID: String? = nil,
    oauthRedirectURLString: String? = nil,
    keychainService: String = "com.veil.client.cloudflare",
    fallbackDirectory: URL? = nil,
    startAutoRefresh: Bool = true
  ) {
    self.defaults = defaults
    let info = Bundle.main.infoDictionary ?? [:]
    let rawClientID = Self.normalizedBuildSetting(oauthClientID ?? (info["PinnaceCloudflareClientID"] as? String))
    let rawRedirect = Self.normalizedBuildSetting(oauthRedirectURLString ?? (info["PinnaceCloudflareRedirectURL"] as? String))
    self.oauthClientID = rawClientID
    if let url = URL(string: rawRedirect),
       let scheme = url.scheme?.lowercased(),
       scheme == "https" || scheme == "http",
       let host = url.host,
       !host.isEmpty
    {
      self.oauthRedirectURL = url
    } else {
      self.oauthRedirectURL = nil
    }
    self.paysForWorkers = defaults.bool(forKey: Self.paysForWorkersDefaultsKey)

    self.tokensStore = KeychainBlobStore(
      service: keychainService,
      account: "oauth-tokens",
      fallbackFileName: "cloudflare-oauth-tokens.json",
      fallbackDirectory: fallbackDirectory
    )
    self.apiTokenStore = KeychainBlobStore(
      service: keychainService,
      account: "api-token",
      fallbackFileName: "cloudflare-api-token.txt",
      fallbackDirectory: fallbackDirectory
    )
    self.mailboxStore = KeychainBlobStore(
      service: keychainService,
      account: "mailbox",
      fallbackFileName: "cloudflare-mailbox.json",
      fallbackDirectory: fallbackDirectory
    )

    super.init()
    restorePersistedState()

    if startAutoRefresh && isSignedIn {
      refreshTask = Task { [weak self] in
        await self?.refreshAll(forceUsage: false)
      }
    }
  }

  public func host(forKey hostKey: String) -> AccountHost? {
    hosts.first { $0.key == hostKey }
  }

  public func addresses(forKey hostKey: String) -> [HostEndpoint] {
    guard let match = host(forKey: hostKey) else { return [] }
    return match.addresses.compactMap { EndpointInputParser.parseEndpoint($0) }
  }

  // MARK: - Sign In / Sign Out

  /// Minimal OAuth scopes needed by Veil as a client (excludes `realtime.read`/`realtime.write` since
  /// TURN keys are managed solely by the Mac Host, and omits optional `account-analytics.read`).
  public static let oauthClientScopes = [
    "account-settings.read",
    "d1.read",
    "d1.write",
    "offline_access",
  ]

  public func signInWithOAuth() async {
    guard isOAuthConfigured, let redirectURL = oauthRedirectURL else {
      lastError = "当前构建未配置 Cloudflare OAuth 客户端与 HTTPS 回调地址，请使用下方的 API 令牌登录。"
      return
    }
    guard !isAuthenticating else { return }

    authenticatingKind = .oauth
    lastError = nil
    usageError = nil
    defer { authenticatingKind = nil }

    do {
      let oauth = CloudflareOAuth(clientID: oauthClientID, scopes: Self.oauthClientScopes)
      let tokens = try await oauth.signIn(redirect: redirectURL) { [weak self] authURL in
        guard let self else { throw CancellationError() }
        return try await self.runWebAuthentication(authURL: authURL)
      }
      authEpoch &+= 1
      let session = makeOAuthSession(oauth: oauth, tokens: tokens, epoch: authEpoch)
      try saveOAuthTokens(tokens)
      apiTokenStore.delete()
      mailboxStore.delete()
      defaults.removeObject(forKey: Self.selectedAccountDefaultsKey)
      staticAPIToken = nil
      accounts = []
      account = nil
      mailbox = nil
      hasMailbox = false
      hosts = []
      usage = nil
      usageLastFetchedAt = nil
      oauthSession = session
      authKind = .oauth
      cfLog.notice("Cloudflare OAuth sign-in succeeded")
      await refreshAll(forceUsage: true)
    } catch is CancellationError {
      // User dismissed browser login.
    } catch let authError as ASWebAuthenticationSessionError where authError.code == .canceledLogin {
      // User dismissed ASWebAuthenticationSession.
    } catch let cfError as CloudflareError {
      if case .denied(let reason) = cfError, reason == "access_denied" {
        lastError = "您已取消 Cloudflare 授权。"
      } else {
        cfLog.error("Cloudflare OAuth sign-in failed: \(cfError.localizedDescription, privacy: .public)")
        lastError = cfError.localizedDescription
      }
    } catch {
      cfLog.error("Cloudflare OAuth sign-in failed: \(error.localizedDescription, privacy: .public)")
      lastError = error.localizedDescription
    }
  }

  public func handleOAuthCallback(_ url: URL) {
    guard Self.isExpectedOAuthCallbackURL(url) else { return }
    guard let continuation = oauthCallbackContinuation else { return }
    oauthCallbackContinuation = nil
    webAuthSession?.cancel()
    webAuthSession = nil
    continuation.resume(returning: url)
  }

  public func signInWithAPIToken(_ rawToken: String) async {
    let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      lastError = "请输入 Cloudflare API 令牌。"
      return
    }
    guard !isAuthenticating else { return }

    authenticatingKind = .apiToken
    lastError = nil
    usageError = nil
    defer { authenticatingKind = nil }

    let api = CloudflareAPI(token: trimmed)
    do {
      let fetchedAccounts = try await api.accounts()
      guard let firstAccount = fetchedAccounts.first else {
        throw CloudflareError.noAccount
      }
      authEpoch &+= 1
      let backend = try apiTokenStore.save(Data(trimmed.utf8))
      tokensStore.delete()
      mailboxStore.delete()
      defaults.removeObject(forKey: Self.selectedAccountDefaultsKey)
      oauthSession = nil
      staticAPIToken = trimmed
      authKind = .apiToken
      accounts = fetchedAccounts
      account = firstAccount
      mailbox = nil
      hasMailbox = false
      hosts = []
      usage = nil
      usageLastFetchedAt = nil
      cfLog.notice("Cloudflare API token saved backend=\(backend.rawValue, privacy: .public)")
      await refreshAll(forceUsage: true)
    } catch {
      cfLog.error("Cloudflare API token sign-in failed: \(error.localizedDescription, privacy: .public)")
      lastError = error.localizedDescription
    }
  }

  public func signOut() async {
    authEpoch &+= 1
    refreshTask?.cancel()
    refreshTask = nil
    webAuthSession?.cancel()
    webAuthSession = nil
    if let cont = oauthCallbackContinuation {
      oauthCallbackContinuation = nil
      cont.resume(throwing: CancellationError())
    }

    let previousSession = oauthSession
    oauthSession = nil
    staticAPIToken = nil
    authKind = .none
    authenticatingKind = nil
    accounts = []
    account = nil
    mailbox = nil
    hasMailbox = false
    hosts = []
    usage = nil
    usageLastFetchedAt = nil
    usageError = nil
    lastError = nil

    defaults.removeObject(forKey: Self.selectedAccountDefaultsKey)
    tokensStore.delete()
    apiTokenStore.delete()
    mailboxStore.delete()

    if let previousSession {
      await previousSession.revoke()
    }
  }

  public func selectAccount(_ target: CloudflareAPI.Account) async {
    guard isSignedIn, target.id != account?.id else { return }
    defaults.set(target.id, forKey: Self.selectedAccountDefaultsKey)
    account = target
    mailbox = nil
    hasMailbox = false
    hosts = []
    usage = nil
    usageLastFetchedAt = nil
    usageError = nil
    mailboxStore.delete()
    await refreshAll(forceUsage: true)
  }

  // MARK: - Refresh Hosts & Usage

  public func refreshHostsIfNeeded() async {
    guard isSignedIn, !isRefreshing else { return }
    await refreshAll(forceUsage: false)
  }

  public func refreshAll(forceUsage: Bool = true) async {
    guard isSignedIn, !isRefreshing else { return }
    isRefreshing = true
    lastError = nil
    defer { isRefreshing = false }

    do {
      let api = try await activeAPI()
      let fetchedAccounts = try await api.accounts()
      guard !fetchedAccounts.isEmpty else {
        throw CloudflareError.noAccount
      }
      accounts = fetchedAccounts

      let explicitAccountID = defaults.string(forKey: Self.selectedAccountDefaultsKey)
      let resolvedAccount: CloudflareAPI.Account
      let foundMailbox: Mailbox?

      if let explicitAccountID,
         let chosen = fetchedAccounts.first(where: { $0.id == explicitAccountID })
      {
        resolvedAccount = chosen
        if let cached = mailbox, cached.account.id == chosen.id {
          foundMailbox = cached
        } else {
          foundMailbox = try await findMailbox(in: chosen, api: api)
        }
      } else if let cached = mailbox,
                let matched = fetchedAccounts.first(where: { $0.id == cached.account.id })
      {
        resolvedAccount = matched
        foundMailbox = cached
      } else if let discovered = try await discoverMailbox(across: fetchedAccounts, api: api) {
        resolvedAccount = discovered.account
        foundMailbox = discovered
      } else {
        resolvedAccount = fetchedAccounts[0]
        foundMailbox = nil
      }

      account = resolvedAccount

      if let foundMailbox {
        mailbox = foundMailbox
        try? saveMailbox(foundMailbox)
        hasMailbox = true
        do {
          hosts = try await foundMailbox.hosts(api: api)
        } catch {
          // Database might have been recreated or deleted on Mac; re-discover in resolved account.
          if let refreshed = try await findMailbox(in: resolvedAccount, api: api) {
            mailbox = refreshed
            account = refreshed.account
            try? saveMailbox(refreshed)
            hasMailbox = true
            hosts = try await refreshed.hosts(api: api)
          } else {
            mailbox = nil
            mailboxStore.delete()
            hasMailbox = false
            hosts = []
          }
        }
      } else {
        mailbox = nil
        mailboxStore.delete()
        hasMailbox = false
        hosts = []
      }
      cfLog.notice("Cloudflare D1 refresh hasMailbox=\(self.hasMailbox) hosts=\(self.hosts.count)")

      let shouldFetchUsage = forceUsage
        || usage == nil
        || usageLastFetchedAt.map { Date().timeIntervalSince($0) >= 60 } ?? true
      if shouldFetchUsage {
        do {
          let fetched = try await CloudflareUsage.fetch(in: resolvedAccount, api: api)
          usage = fetched
          usageLastFetchedAt = .now
          usageError = nil
        } catch {
          usage = nil
          if authKind == .oauth {
            usageError = "当前 OAuth 授权采用最小连接权限，未包含用量统计（Account Analytics:Read），不影响远程连接。"
          } else {
            usageError = "未能读取用量统计（需 Account Analytics:Read 权限）。"
          }
        }
      }
    } catch let cfError as CloudflareError {
      if case .signInExpired(let reason) = cfError {
        await signOut()
        lastError = CloudflareError.signInExpired(reason).localizedDescription
      } else {
        lastError = cfError.localizedDescription
      }
    } catch is CancellationError {
      // Ignored.
    } catch {
      lastError = error.localizedDescription
    }
  }

  // MARK: - Cloudflare ICE / TURN Dialing (`v1.md` §11)

  public func dial(
    identity: TransportIdentity,
    hostKey: String
  ) async throws -> (any PinnaceConnectionProtocol)? {
    guard isSignedIn else { return nil }
    let trimmedKey = hostKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedKey.isEmpty else { return nil }
    let hostPrefix = String(trimmedKey.prefix(8))

    // Fast path: reuse cached ICE/QUIC tunnel when available.
    if let cached = try? await CoreTransport().connectCached(identity: identity, hostKey: trimmedKey) {
      cfLog.notice("Cloudflare reused cached QUIC path hostPrefix=\(hostPrefix, privacy: .public) pathKind=\(cached.pathKind().rawValue, privacy: .public)")
      return cached
    }

    let api = try await activeAPI()
    let activeMailbox: Mailbox
    if let existing = mailbox {
      activeMailbox = existing
    } else {
      let fetchedAccounts = try await api.accounts()
      guard !fetchedAccounts.isEmpty else { throw CloudflareError.noAccount }
      accounts = fetchedAccounts
      let explicitID = defaults.string(forKey: Self.selectedAccountDefaultsKey) ?? account?.id
      let discovered: Mailbox?
      if let explicitID, let target = fetchedAccounts.first(where: { $0.id == explicitID }) {
        discovered = try await findMailbox(in: target, api: api)
      } else {
        discovered = try await discoverMailbox(across: fetchedAccounts, api: api)
      }
      if let discovered {
        mailbox = discovered
        hasMailbox = true
        account = discovered.account
        try? saveMailbox(discovered)
        activeMailbox = discovered
      } else {
        hasMailbox = false
        cfLog.error("Cloudflare D1 mailbox missing during dial hostPrefix=\(hostPrefix, privacy: .public)")
        throw TransportError.network("未找到 Cloudflare D1 信箱（pinnace），请先在 Mac 端开启远程连接。")
      }
    }

    var servers = try await activeMailbox.iceServers(of: trimmedKey, api: api) ?? []
    guard !servers.isEmpty else {
      cfLog.error("Cloudflare D1 host has no iceServers hostPrefix=\(hostPrefix, privacy: .public)")
      throw TransportError.network("该 Mac 尚未开启 Cloudflare 远程连接或未注册 ICE 节点。")
    }
    let hasStun = servers.contains { entry in
      entry.urls.contains { $0.lowercased().hasPrefix("stun:") }
    }
    if !hasStun {
      servers.insert(StunServers.entry, at: 0)
    }
    let redactedURLs = servers.flatMap(\.urls).map { Self.redactedICEServerURL($0) }.joined(separator: ",")
    cfLog.notice("Cloudflare D1 iceServers loaded hostPrefix=\(hostPrefix, privacy: .public) count=\(servers.count) urls=\(redactedURLs, privacy: .public)")

    let agent: TransportIceAgent
    do {
      agent = try await TransportIceAgent.gather(servers: servers)
    } catch {
      cfLog.error("Cloudflare ICE gather failed hostPrefix=\(hostPrefix, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
      throw error
    }
    return try await withTaskCancellationHandler {
      let candidates = try await agent.candidates()
      let creds = try await agent.credentials()
      let mapping = try await agent.mapping()
      let attempt = SignalBody.newAttempt()
      let offerSummary = Self.summarizeCandidateTypes(candidates)
      cfLog.notice("Cloudflare ICE gather complete hostPrefix=\(hostPrefix, privacy: .public) \(offerSummary, privacy: .public) nat=\(mapping.signalMapping.rawValue, privacy: .public)")

      let offer = SignalBody.offer(
        SignalBody.Ice(
          attempt: attempt,
          ufrag: creds.ufrag,
          pwd: creds.pwd,
          candidates: candidates,
          nat: mapping.signalMapping
        )
      )
      try await activeMailbox.send(offer, from: identity.key, to: trimmedKey, api: api)
      cfLog.notice("Cloudflare D1 offer sent hostPrefix=\(hostPrefix, privacy: .public) attemptPrefix=\(String(attempt.prefix(8)), privacy: .public)")

      let deadline = ContinuousClock.now + .seconds(60)
      var pollCount = 0
      var matchedAnswer: SignalBody.Ice?

      while ContinuousClock.now < deadline {
        try Task.checkCancellation()
        let signals = try await activeMailbox.takeSignals(for: identity.key, api: api)
        for signal in signals where signal.sender == trimmedKey {
          if case .answer(let answer) = signal.content, answer.attempt == attempt {
            matchedAnswer = answer
            break
          }
        }
        if matchedAnswer != nil {
          break
        }
        pollCount += 1
        let sleepMs = pollCount < 8 ? 350 : 750
        try await Task.sleep(for: .milliseconds(sleepMs))
      }

      guard let answer = matchedAnswer else {
        agent.cancel()
        cfLog.error("Cloudflare D1 answer timeout hostPrefix=\(hostPrefix, privacy: .public) polls=\(pollCount)")
        throw TransportError.dead("Cloudflare 远程信令应答超时，请确认 Mac 在线且已开启远程连接。")
      }

      let answerSummary = Self.summarizeCandidateTypes(answer.candidates)
      cfLog.notice("Cloudflare D1 answer received hostPrefix=\(hostPrefix, privacy: .public) polls=\(pollCount) \(answerSummary, privacy: .public) nat=\(answer.nat.rawValue, privacy: .public)")

      try await agent.addRemote(
        candidates: answer.candidates,
        mapping: TransportIceMapping(answer.nat)
      )
      cfLog.notice("Cloudflare ICE dialing remote hostPrefix=\(hostPrefix, privacy: .public)")
      do {
        let conn = try await agent.dial(
          identity: identity,
          remoteUfrag: answer.ufrag,
          remotePwd: answer.pwd,
          hostKey: trimmedKey
        )
        cfLog.notice("Cloudflare ICE connected hostPrefix=\(hostPrefix, privacy: .public) carrier=\(conn.carrier().displayName, privacy: .public) pathKind=\(conn.pathKind().rawValue, privacy: .public) rttMs=\(conn.rttMs())")
        return conn
      } catch {
        cfLog.error("Cloudflare ICE dial failed hostPrefix=\(hostPrefix, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        throw error
      }
    } onCancel: {
      agent.cancel()
    }
  }

  private static func redactedICEServerURL(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    // Strip any credentials/userinfo if present and preserve only scheme/host/port and transport=...
    let withoutUser: String
    if let schemeRange = trimmed.range(of: ":"), let at = trimmed.range(of: "@") {
      withoutUser = String(trimmed[..<schemeRange.upperBound]) + String(trimmed[at.upperBound...])
    } else {
      withoutUser = trimmed
    }
    if let q = withoutUser.firstIndex(of: "?") {
      let base = String(withoutUser[..<q])
      let query = withoutUser[withoutUser.index(after: q)...]
      let transportPart = query.split(separator: "&").first { $0.lowercased().hasPrefix("transport=") }
      return transportPart.map { "\(base)?\($0)" } ?? base
    }
    return withoutUser
  }

  private static func summarizeCandidateTypes(_ candidates: [String]) -> String {
    var hostCount = 0
    var srflxCount = 0
    var prflxCount = 0
    var relayCount = 0
    var otherCount = 0
    for c in candidates {
      if c.contains(" typ host") {
        hostCount += 1
      } else if c.contains(" typ srflx") {
        srflxCount += 1
      } else if c.contains(" typ prflx") {
        prflxCount += 1
      } else if c.contains(" typ relay") {
        relayCount += 1
      } else {
        otherCount += 1
      }
    }
    return "candidates(total=\(candidates.count),host=\(hostCount),srflx=\(srflxCount),prflx=\(prflxCount),relay=\(relayCount),other=\(otherCount))"
  }

  // MARK: - Private Helpers

  private static func normalizedBuildSetting(_ raw: String?) -> String {
    let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || (trimmed.hasPrefix("$(") && trimmed.hasSuffix(")")) {
      return ""
    }
    return trimmed
  }

  private func findMailbox(in targetAccount: CloudflareAPI.Account, api: CloudflareAPI) async throws -> Mailbox? {
    try await Mailbox.find(in: targetAccount, api: api)
  }

  private func discoverMailbox(across candidates: [CloudflareAPI.Account], api: CloudflareAPI) async throws -> Mailbox? {
    for candidate in candidates {
      if let found = try await findMailbox(in: candidate, api: api) {
        return found
      }
    }
    return nil
  }

  private func restorePersistedState() {
    if isOAuthConfigured,
       let tokenData = tokensStore.load().data,
       let tokens = try? JSONDecoder().decode(CloudflareTokens.self, from: tokenData)
    {
      let oauth = CloudflareOAuth(clientID: oauthClientID, scopes: Self.oauthClientScopes)
      oauthSession = makeOAuthSession(oauth: oauth, tokens: tokens, epoch: authEpoch)
      authKind = .oauth
    } else if let apiData = apiTokenStore.load().data,
              let raw = String(data: apiData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
    {
      staticAPIToken = raw
      authKind = .apiToken
    } else {
      authKind = .none
    }

    if authKind != .none,
       let mailboxData = mailboxStore.load().data,
       let decoded = try? JSONDecoder().decode(Mailbox.self, from: mailboxData)
    {
      mailbox = decoded
      account = decoded.account
      hasMailbox = true
    }
  }

  private func activeAPI() async throws -> CloudflareAPI {
    switch authKind {
    case .oauth:
      guard let oauthSession else { throw CloudflareError.signInExpired("本地会话缺失") }
      return try await oauthSession.api()
    case .apiToken:
      guard let staticAPIToken, !staticAPIToken.isEmpty else {
        throw CloudflareError.signInExpired("本地令牌缺失")
      }
      return CloudflareAPI(token: staticAPIToken)
    case .none:
      throw CloudflareError.signInExpired("未登录 Cloudflare")
    }
  }

  private func makeOAuthSession(oauth: CloudflareOAuth, tokens: CloudflareTokens, epoch: Int) -> CloudflareSession {
    CloudflareSession(oauth: oauth, tokens: tokens) { [weak self] refreshed in
      Task { @MainActor [weak self] in
        guard let self, self.authEpoch == epoch, self.authKind == .oauth else { return }
        try? self.saveOAuthTokens(refreshed)
      }
    }
  }

  private func saveOAuthTokens(_ tokens: CloudflareTokens) throws {
    let data = try JSONEncoder().encode(tokens)
    try tokensStore.save(data)
  }

  private func saveMailbox(_ mailbox: Mailbox) throws {
    let data = try JSONEncoder().encode(mailbox)
    try mailboxStore.save(data)
  }

  private func runWebAuthentication(authURL: URL) async throws -> URL {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        self.oauthCallbackContinuation = continuation
        let session = ASWebAuthenticationSession(
          url: authURL,
          callbackURLScheme: Self.oauthCallbackScheme
        ) { [weak self] callbackURL, error in
          Task { @MainActor [weak self] in
            guard let self else { return }
            self.webAuthSession = nil
            guard let pending = self.oauthCallbackContinuation else { return }
            self.oauthCallbackContinuation = nil
            if let callbackURL {
              if Self.isExpectedOAuthCallbackURL(callbackURL) {
                pending.resume(returning: callbackURL)
              } else {
                pending.resume(throwing: CloudflareError.denied("收到非预期的 OAuth 回调地址（期望 \(Self.oauthCallbackScheme)://\(Self.oauthCallbackHost)\(Self.oauthCallbackPath)）。"))
              }
            } else if let error {
              pending.resume(throwing: error)
            } else {
              pending.resume(throwing: CancellationError())
            }
          }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.webAuthSession = session
        if !session.start() {
          self.webAuthSession = nil
          if let pending = self.oauthCallbackContinuation {
            self.oauthCallbackContinuation = nil
            pending.resume(throwing: CloudflareError.denied("无法打开系统网页授权会话。"))
          }
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.webAuthSession?.cancel()
        self?.webAuthSession = nil
        if let pending = self?.oauthCallbackContinuation {
          self?.oauthCallbackContinuation = nil
          pending.resume(throwing: CancellationError())
        }
      }
    }
  }
}

extension CloudflareRemoteService: ASWebAuthenticationPresentationContextProviding {
  public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let activeScenes = scenes.filter { $0.activationState == .foregroundActive }
    let candidateScenes = activeScenes.isEmpty ? scenes : activeScenes
    if let window = candidateScenes.flatMap(\.windows).first(where: \.isKeyWindow)
      ?? candidateScenes.flatMap(\.windows).first
    {
      return window
    }
    if let scene = candidateScenes.first {
      return ASPresentationAnchor(windowScene: scene)
    }
    return ASPresentationAnchor(frame: .zero)
  }
}
