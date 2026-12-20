import Darwin
import Foundation
import os
import PinnaceProtocol

private let racingLog = Logger(subsystem: "com.veil.client", category: "ConnectionRacing")

/// Broad network class used to schedule Happy Eyeballs 50ms LAN head-start and classify route addresses.
public enum ConnectionAddressCategory: String, Sendable, Equatable, Hashable {
  case lan
  case tailscale
  case internet
}

/// Origin of a transport dial attempt.
public enum ConnectionDialOrigin: String, Sendable, Equatable {
  case direct
  case systemTailscale
  case embeddedTailnet
  case cloudflare
}

/// Live dialing / connected route phase exposed by `PinnaceSessionClient` for bottom-card & diagnostics UI.
public enum ConnectionDialPhase: Equatable, Sendable {
  case idle
  case racingDirect(candidateCount: Int, hasLAN: Bool, hasTailscale: Bool)
  case dialingSingleDirect(endpoint: HostEndpoint)
  case dialingTailnetRelay
  case dialingCloudflare
  case connected(routeSource: ActiveRouteSource, address: String)
}

/// Errors emitted while validating a peer's cryptographic key and admission greeting during handshake racing.
public enum TrustedHandshakeError: Error, Equatable, LocalizedError, Sendable {
  case peerKeyMismatch(expected: String, actual: String)
  case missingPeerKey
  case authenticationFailed(reason: AuthenticationFailure, matchedExpectedHostKey: Bool)
  case unexpectedGreeting
  case timedOut

  public var errorDescription: String? {
    switch self {
    case .peerKeyMismatch:
      return "连接到的设备公钥与已配对的 Mac 不匹配。"
    case .missingPeerKey:
      return "远端设备未提供有效的公钥凭证。"
    case .authenticationFailed(let reason, _):
      switch reason {
      case .pairingClosed:
        return "Mac 配对窗口未打开，请在 Mac 端点击「添加新设备」后重试。"
      case .wrongPassword:
        return "Mac 登录密码错误。"
      case .tooManyAttempts:
        return "失败次数过多，请稍后重新打开 Mac 配对窗口后再试。"
      case .denied:
        return "Mac 拒绝了本次认证请求。"
      }
    case .unexpectedGreeting:
      return "远端返回了非预期的握手响应。"
    case .timedOut:
      return "连接握手超时。"
    }
  }
}

/// Normalized host classification and endpoint deduplication helper shared across probing, racing, and UI formatting.
public enum ConnectionAddressClassifier {
  private static let placeholderHosts: Set<String> = [
    "cloudflare",
    "tailscale",
    "tailscale derp",
    "tailscale 直连",
    "内置 tailnet",
    "内置 tailscale",
  ]

  public static func normalizeHost(_ raw: String) -> String {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }

    if trimmed.hasPrefix("[") {
      if let closing = trimmed.firstIndex(of: "]") {
        trimmed = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closing])
      }
    } else if trimmed.count(where: { $0 == ":" }) == 1,
              let colon = trimmed.lastIndex(of: ":")
    {
      trimmed = String(trimmed[..<colon])
    }

    if let percent = trimmed.firstIndex(of: "%") {
      trimmed = String(trimmed[..<percent])
    }

    if trimmed.lowercased().hasPrefix("::ffff:") {
      let mapped = String(trimmed.dropFirst("::ffff:".count))
      if !mapped.isEmpty {
        trimmed = mapped
      }
    }
    return trimmed
  }

  public static func isPlaceholderHost(_ rawHost: String) -> Bool {
    let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return trimmed.isEmpty || placeholderHosts.contains(trimmed)
  }

  /// Classifies an address or hostname into `.tailscale`, `.lan`, or `.internet`.
  /// Tailscale ranges (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`, `*.ts.net`) are checked BEFORE generic IPv6 ULA (`fc00::/7`).
  public static func classify(_ rawHost: String) -> ConnectionAddressCategory {
    let norm = normalizeHost(rawHost)
    guard !norm.isEmpty else { return .internet }

    if TailscaleAddressDetector.isTailnetAddress(norm) {
      return .tailscale
    }

    var lowerNoDot = norm.lowercased()
    while lowerNoDot.hasSuffix(".") {
      lowerNoDot.removeLast()
    }
    if lowerNoDot == "localhost" || lowerNoDot == "::1" || lowerNoDot.hasSuffix(".local") {
      return .lan
    }

    if let ipv4 = parseIPv4Octets(norm) {
      return isLANIPv4Octets(ipv4) ? .lan : .internet
    }

    if let ipv6 = parseIPv6Bytes(norm) {
      // Check IPv4-mapped IPv6 (`::ffff:a.b.c.d`) in expanded form as well.
      if ipv6[0..<10].allSatisfy({ $0 == 0 }), ipv6[10] == 0xFF, ipv6[11] == 0xFF {
        let mapped = [ipv6[12], ipv6[13], ipv6[14], ipv6[15]]
        let mappedString = "\(mapped[0]).\(mapped[1]).\(mapped[2]).\(mapped[3])"
        if TailscaleAddressDetector.isTailnetIPv4(mappedString) {
          return .tailscale
        }
        return isLANIPv4Octets(mapped) ? .lan : .internet
      }
      // Loopback `::1`
      if ipv6[0..<15].allSatisfy({ $0 == 0 }), ipv6[15] == 1 {
        return .lan
      }
      // Link-local `fe80::/10`
      if ipv6[0] == 0xFE && (ipv6[1] & 0xC0) == 0x80 {
        return .lan
      }
      // Unique-local `fc00::/7` (Tailscale `fd7a:115c:a1e0::/48` was already matched above)
      if (ipv6[0] & 0xFE) == 0xFC {
        return .lan
      }
    }

    return .internet
  }

  public static func deduplicateEndpoints(_ endpoints: [HostEndpoint]) -> [HostEndpoint] {
    var result: [HostEndpoint] = []
    var seen = Set<String>()
    for endpoint in endpoints {
      let trimmedHost = endpoint.host.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedHost.isEmpty, !isPlaceholderHost(trimmedHost) else { continue }
      let normHost = normalizeHost(trimmedHost).lowercased()
      guard !normHost.isEmpty else { continue }
      let key = "\(normHost)|\(endpoint.port)"
      if seen.insert(key).inserted {
        result.append(HostEndpoint(host: trimmedHost, port: endpoint.port))
      }
    }
    return result
  }

  private static func parseIPv4Octets(_ host: String) -> [UInt8]? {
    var addr = in_addr()
    guard host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
      return nil
    }
    return withUnsafeBytes(of: addr) { Array($0.prefix(4)) }
  }

  private static func parseIPv6Bytes(_ host: String) -> [UInt8]? {
    var addr6 = in6_addr()
    guard host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 else {
      return nil
    }
    return withUnsafeBytes(of: addr6) { Array($0.prefix(16)) }
  }

  private static func isLANIPv4Octets(_ octets: [UInt8]) -> Bool {
    guard octets.count == 4 else { return false }
    let a = octets[0]
    let b = octets[1]
    if a == 10 || a == 127 { return true }
    if a == 172 && (16...31).contains(b) { return true }
    if a == 192 && b == 168 { return true }
    if a == 169 && b == 254 { return true }
    return false
  }
}

/// Completed trusted-handshake winner produced by `ConnectionRacer`.
public struct TrustedHandshakeResult: Sendable {
  public let connection: any PinnaceConnectionProtocol
  public let endpoint: HostEndpoint
  public let origin: ConnectionDialOrigin
  public let initialGreeting: ControlResponse
  public let bottleMessage: String?
  public let elapsedMs: Int

  public init(
    connection: any PinnaceConnectionProtocol,
    endpoint: HostEndpoint,
    origin: ConnectionDialOrigin,
    initialGreeting: ControlResponse,
    bottleMessage: String?,
    elapsedMs: Int
  ) {
    self.connection = connection
    self.endpoint = endpoint
    self.origin = origin
    self.initialGreeting = initialGreeting
    self.bottleMessage = bottleMessage
    self.elapsedMs = elapsedMs
  }
}

/// Single candidate dial branch entering `ConnectionRacer`.
public struct ConnectionRaceCandidate: Sendable {
  public let id: UUID
  public let endpoint: HostEndpoint
  public let origin: ConnectionDialOrigin
  public let category: ConnectionAddressCategory
  public let dial: @Sendable () async throws -> any PinnaceConnectionProtocol

  public var isLAN: Bool {
    category == .lan
  }

  public init(
    id: UUID = UUID(),
    endpoint: HostEndpoint,
    origin: ConnectionDialOrigin,
    category: ConnectionAddressCategory,
    dial: @escaping @Sendable () async throws -> any PinnaceConnectionProtocol
  ) {
    self.id = id
    self.endpoint = endpoint
    self.origin = origin
    self.category = category
    self.dial = dial
  }
}

/// Per-candidate outcome recorded during `dialEndpoints` / `ConnectionRacer.race` for diagnostics UI.
public struct ConnectionRaceAttemptRecord: Sendable, Equatable, Identifiable {
  public enum Outcome: Sendable, Equatable {
    case won(carrier: TransportCarrier, pathKind: TransportPathKind, peerIP: String)
    case failed(reason: String)
    case cancelled
  }

  public let id: UUID
  public let stage: String
  public let endpoint: String
  public let origin: ConnectionDialOrigin
  public let category: ConnectionAddressCategory
  public let outcome: Outcome
  public let elapsedMs: Int
  public let headStartDelayMs: Int

  public init(
    id: UUID = UUID(),
    stage: String,
    endpoint: String,
    origin: ConnectionDialOrigin,
    category: ConnectionAddressCategory,
    outcome: Outcome,
    elapsedMs: Int,
    headStartDelayMs: Int
  ) {
    self.id = id
    self.stage = stage
    self.endpoint = endpoint
    self.origin = origin
    self.category = category
    self.outcome = outcome
    self.elapsedMs = elapsedMs
    self.headStartDelayMs = headStartDelayMs
  }
}

/// Complete candidate-level racing report stored on `PinnaceSessionClient` after each connection attempt.
public struct ConnectionRaceReport: Sendable, Equatable {
  public let startedAt: Date
  public let totalElapsedMs: Int
  public let winnerID: UUID?
  public let attempts: [ConnectionRaceAttemptRecord]
  public let systemTunnelMode: TailscaleAddressDetector.SystemTunnelMode
  public let embeddedPreferredDerpID: UInt16?

  public init(
    startedAt: Date,
    totalElapsedMs: Int,
    winnerID: UUID?,
    attempts: [ConnectionRaceAttemptRecord],
    systemTunnelMode: TailscaleAddressDetector.SystemTunnelMode,
    embeddedPreferredDerpID: UInt16?
  ) {
    self.startedAt = startedAt
    self.totalElapsedMs = totalElapsedMs
    self.winnerID = winnerID
    self.attempts = attempts
    self.systemTunnelMode = systemTunnelMode
    self.embeddedPreferredDerpID = embeddedPreferredDerpID
  }
}

/// Thread-safe recorder capturing candidate outcomes during `ConnectionRacer.race`.
public final class ConnectionRaceRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private let stage: String
  private var order: [UUID] = []
  private var records: [UUID: ConnectionRaceAttemptRecord] = [:]

  public init(stage: String = "Stage 1") {
    self.stage = stage
  }

  public func registerCandidate(_ candidate: ConnectionRaceCandidate, headStartDelayMs: Int) {
    lock.withLock {
      if records[candidate.id] == nil {
        order.append(candidate.id)
      }
      records[candidate.id] = ConnectionRaceAttemptRecord(
        id: candidate.id,
        stage: stage,
        endpoint: candidate.endpoint.displayString,
        origin: candidate.origin,
        category: candidate.category,
        outcome: .cancelled,
        elapsedMs: 0,
        headStartDelayMs: headStartDelayMs
      )
    }
  }

  public func markWon(
    id: UUID,
    carrier: TransportCarrier,
    pathKind: TransportPathKind,
    peerIP: String,
    elapsedMs: Int
  ) {
    lock.withLock {
      guard let existing = records[id] else { return }
      records[id] = ConnectionRaceAttemptRecord(
        id: existing.id,
        stage: existing.stage,
        endpoint: existing.endpoint,
        origin: existing.origin,
        category: existing.category,
        outcome: .won(carrier: carrier, pathKind: pathKind, peerIP: peerIP),
        elapsedMs: elapsedMs,
        headStartDelayMs: existing.headStartDelayMs
      )
    }
  }

  public func markFailed(id: UUID, reason: String, elapsedMs: Int) {
    lock.withLock {
      guard let existing = records[id] else { return }
      if case .won = existing.outcome { return }
      records[id] = ConnectionRaceAttemptRecord(
        id: existing.id,
        stage: existing.stage,
        endpoint: existing.endpoint,
        origin: existing.origin,
        category: existing.category,
        outcome: .failed(reason: reason),
        elapsedMs: elapsedMs,
        headStartDelayMs: existing.headStartDelayMs
      )
    }
  }

  public func markCancelledIfPending(id: UUID, elapsedMs: Int) {
    lock.withLock {
      guard let existing = records[id] else { return }
      if case .cancelled = existing.outcome, existing.elapsedMs == 0 {
        records[id] = ConnectionRaceAttemptRecord(
          id: existing.id,
          stage: existing.stage,
          endpoint: existing.endpoint,
          origin: existing.origin,
          category: existing.category,
          outcome: .cancelled,
          elapsedMs: elapsedMs,
          headStartDelayMs: existing.headStartDelayMs
        )
      }
    }
  }

  public func markPendingAsCancelled(elapsedMs: Int) {
    lock.withLock {
      for id in order {
        guard let existing = records[id] else { continue }
        if case .cancelled = existing.outcome, existing.elapsedMs == 0 {
          records[id] = ConnectionRaceAttemptRecord(
            id: existing.id,
            stage: existing.stage,
            endpoint: existing.endpoint,
            origin: existing.origin,
            category: existing.category,
            outcome: .cancelled,
            elapsedMs: elapsedMs,
            headStartDelayMs: existing.headStartDelayMs
          )
        }
      }
    }
  }

  public func snapshot() -> [ConnectionRaceAttemptRecord] {
    lock.withLock {
      order.compactMap { records[$0] }
    }
  }
}

/// Parallel trusted-handshake racer implementing Happy Eyeballs with LAN (50ms) and system Tailscale (150ms) head starts.
public enum ConnectionRacer {
  public static let lanHeadStartDuration: Duration = .milliseconds(50)
  public static let systemTailscaleHeadStartDuration: Duration = .milliseconds(150)

  public static func durationToMilliseconds(_ duration: Duration) -> Int {
    max(
      0,
      Int((Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) * 1e-15).rounded())
    )
  }

  /// Runs `operation` with a non-blocking timeout/cancellation wrapper so un-cancellable FFI sockets
  /// never stall callers waiting for a task group to drain.
  public static func withNonBlockingTimeout<T: Sendable>(
    duration: Duration?,
    timeoutError: @escaping @Sendable () -> Error = { TrustedHandshakeError.timedOut },
    operation: @escaping @Sendable () async throws -> T,
    onLateSuccess: (@Sendable (T) -> Void)? = nil
  ) async throws -> T {
    let box = NonBlockingTimeoutBox<T>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard box.install(continuation) else { return }
        if Task.isCancelled {
          box.complete(with: .failure(CancellationError()))
          return
        }
        let workTask = Task.detached(priority: .userInitiated) {
          do {
            let value = try await operation()
            box.complete(with: .success(value), onLateSuccess: onLateSuccess)
          } catch {
            box.complete(with: .failure(error))
          }
        }
        let timeoutTask: Task<Void, Never>? = duration.map { limit in
          Task.detached(priority: .userInitiated) {
            do {
              try await Task.sleep(for: limit)
              box.complete(with: .failure(timeoutError()))
            } catch {
              // Cancelled once work finishes or caller cancels.
            }
          }
        }
        box.setTasks(work: workTask, timeout: timeoutTask)
      }
    } onCancel: {
      box.complete(with: .failure(CancellationError()))
    }
  }

  /// Verifies peer key identity and reads the Mac's initial admission greeting (`hello` / `pairingRequired` / `passwordRequired`).
  /// Only after this returns without throwing is the path considered ready to take over the session.
  public static func completeTrustedHandshake(
    connection: any PinnaceConnectionProtocol,
    endpoint: HostEndpoint,
    origin: ConnectionDialOrigin,
    expectedHostKey: String?,
    timeout: Duration?,
    startedAt: ContinuousClock.Instant = .now
  ) async throws -> TrustedHandshakeResult {
    let trimmedExpected = expectedHostKey?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedExpected = (trimmedExpected?.isEmpty == false) ? trimmedExpected : nil

    let peerKey = connection.peerKey().trimmingCharacters(in: .whitespacesAndNewlines)
    guard !peerKey.isEmpty else {
      connection.close()
      throw TrustedHandshakeError.missingPeerKey
    }
    if let resolvedExpected, peerKey != resolvedExpected {
      connection.close()
      throw TrustedHandshakeError.peerKeyMismatch(expected: resolvedExpected, actual: peerKey)
    }

    do {
      let (greeting, bottleText) = try await withNonBlockingTimeout(duration: timeout) {
        var capturedBottle: String?
        while !Task.isCancelled {
          let frame = try await connection.recv()
          switch frame.channel {
          case .bottle:
            capturedBottle = String(data: frame.payload, encoding: .utf8)
          case .control:
            let response = try ControlResponse.decode(frame.payload)
            switch response {
            case .hello, .pairingRequired, .passwordRequired:
              return (response, capturedBottle)
            case .authenticationFailed(let reason):
              let matchedExpected = (resolvedExpected != nil && peerKey == resolvedExpected)
              throw TrustedHandshakeError.authenticationFailed(
                reason: reason,
                matchedExpectedHostKey: matchedExpected
              )
            default:
              throw TrustedHandshakeError.unexpectedGreeting
            }
          default:
            break
          }
        }
        throw CancellationError()
      }

      let elapsedMs = durationToMilliseconds(ContinuousClock.now - startedAt)
      return TrustedHandshakeResult(
        connection: connection,
        endpoint: endpoint,
        origin: origin,
        initialGreeting: greeting,
        bottleMessage: bottleText,
        elapsedMs: elapsedMs
      )
    } catch {
      connection.close()
      throw error
    }
  }

  /// Races all candidate paths concurrently, granting LAN addresses a `lanHeadStart` (50ms) advantage and
  /// system/Surge Tailscale paths a `systemTailscaleHeadStart` (150ms) advantage over embedded Tailnet direct paths.
  public static func race(
    candidates: [ConnectionRaceCandidate],
    expectedHostKey: String?,
    lanHeadStart: Duration = lanHeadStartDuration,
    systemTailscaleHeadStart: Duration = systemTailscaleHeadStartDuration,
    perAttemptTimeout: Duration?,
    greetingTimeout: Duration = .seconds(4.0),
    recorder: ConnectionRaceRecorder? = nil
  ) async throws -> TrustedHandshakeResult {
    guard !candidates.isEmpty else {
      throw TransportError.unreachable
    }

    let lanCount = candidates.filter(\.isLAN).count
    let systemTSCount = candidates.filter { $0.origin == .systemTailscale }.count
    let raceStartedAt = ContinuousClock.now

    let lanDelayMs = (lanCount > 0 && lanHeadStart > .zero) ? durationToMilliseconds(lanHeadStart) : 0
    let systemTSDelayMs = (systemTSCount > 0 && systemTailscaleHeadStart > .zero)
      ? durationToMilliseconds(systemTailscaleHeadStart)
      : 0

    for candidate in candidates {
      let delayMs: Int
      if candidate.isLAN {
        delayMs = 0
      } else if candidate.origin == .embeddedTailnet {
        delayMs = lanDelayMs + systemTSDelayMs
      } else {
        delayMs = lanDelayMs
      }
      recorder?.registerCandidate(candidate, headStartDelayMs: delayMs)
    }

    let state = RaceCoordinatorState(
      totalCount: candidates.count,
      lanCount: lanCount,
      systemTSCount: systemTSCount,
      raceStartedAt: raceStartedAt,
      recorder: recorder
    )

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard state.install(continuation) else { return }
        if Task.isCancelled {
          state.cancelAll()
          return
        }

        var spawned: [Task<Void, Never>] = []
        spawned.reserveCapacity(candidates.count)
        for candidate in candidates {
          let task = Task.detached(priority: .userInitiated) {
            await runCandidate(
              candidate,
              state: state,
              expectedHostKey: expectedHostKey,
              lanHeadStart: lanHeadStart,
              systemTailscaleHeadStart: systemTailscaleHeadStart,
              perAttemptTimeout: perAttemptTimeout,
              greetingTimeout: greetingTimeout,
              raceStartedAt: raceStartedAt,
              recorder: recorder
            )
          }
          spawned.append(task)
        }
        state.registerTasks(spawned)
      }
    } onCancel: {
      state.cancelAll()
    }
  }

  private static func runCandidate(
    _ candidate: ConnectionRaceCandidate,
    state: RaceCoordinatorState,
    expectedHostKey: String?,
    lanHeadStart: Duration,
    systemTailscaleHeadStart: Duration,
    perAttemptTimeout: Duration?,
    greetingTimeout: Duration,
    raceStartedAt: ContinuousClock.Instant,
    recorder: ConnectionRaceRecorder?
  ) async {
    if !candidate.isLAN && lanHeadStart > .zero {
      await state.waitForLANHeadStart(duration: lanHeadStart)
    }
    if !state.isSettled && !Task.isCancelled && candidate.origin == .embeddedTailnet && systemTailscaleHeadStart > .zero {
      await state.waitForSystemTailscaleHeadStart(duration: systemTailscaleHeadStart)
    }

    if state.isSettled || Task.isCancelled {
      recorder?.markCancelledIfPending(
        id: candidate.id,
        elapsedMs: durationToMilliseconds(ContinuousClock.now - raceStartedAt)
      )
      return
    }

    let attemptStartedAt = ContinuousClock.now
    do {
      let dialTimeoutError: @Sendable () -> Error = { TransportError.dead("连接超时") }
      let conn = try await withNonBlockingTimeout(
        duration: perAttemptTimeout,
        timeoutError: dialTimeoutError,
        operation: candidate.dial,
        onLateSuccess: { lateConn in
          lateConn.close()
        }
      )

      guard state.registerConnection(conn, id: candidate.id) else {
        conn.close()
        recorder?.markCancelledIfPending(
          id: candidate.id,
          elapsedMs: durationToMilliseconds(ContinuousClock.now - attemptStartedAt)
        )
        return
      }

      if state.isSettled || Task.isCancelled {
        state.removeAndCloseConnection(id: candidate.id)
        recorder?.markCancelledIfPending(
          id: candidate.id,
          elapsedMs: durationToMilliseconds(ContinuousClock.now - attemptStartedAt)
        )
        return
      }

      let dialElapsed = ContinuousClock.now - attemptStartedAt
      let effectiveGreetingTimeout: Duration
      if let perAttemptTimeout {
        let remaining = perAttemptTimeout - dialElapsed
        effectiveGreetingTimeout = min(greetingTimeout, max(.seconds(2), remaining))
      } else {
        effectiveGreetingTimeout = greetingTimeout
      }

      let handshakeResult = try await completeTrustedHandshake(
        connection: conn,
        endpoint: candidate.endpoint,
        origin: candidate.origin,
        expectedHostKey: expectedHostKey,
        timeout: effectiveGreetingTimeout,
        startedAt: attemptStartedAt
      )

      let won = state.tryWin(attemptID: candidate.id, result: handshakeResult)
      if won {
        racingLog.notice(
          "Race winner endpoint=\(candidate.endpoint.displayString, privacy: .public) category=\(candidate.category.rawValue, privacy: .public) origin=\(candidate.origin.rawValue, privacy: .public) elapsedMs=\(handshakeResult.elapsedMs)"
        )
      }
    } catch {
      state.removeAndCloseConnection(id: candidate.id)
      let elapsedMs = durationToMilliseconds(ContinuousClock.now - attemptStartedAt)
      if error is CancellationError {
        recorder?.markCancelledIfPending(id: candidate.id, elapsedMs: elapsedMs)
      } else {
        recorder?.markFailed(id: candidate.id, reason: error.localizedDescription, elapsedMs: elapsedMs)
        racingLog.notice(
          "Race loser endpoint=\(candidate.endpoint.displayString, privacy: .public) category=\(candidate.category.rawValue, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
        )
      }
      state.recordFailure(error, isLAN: candidate.isLAN, isSystemTailscale: candidate.origin == .systemTailscale)
    }
  }
}

private final class NonBlockingTimeoutBox<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var resolved = false
  private var earlyFailure: Error?
  private var continuation: CheckedContinuation<T, Error>?
  private var workTask: Task<Void, Never>?
  private var timeoutTask: Task<Void, Never>?

  func install(_ continuation: CheckedContinuation<T, Error>) -> Bool {
    lock.lock()
    if resolved {
      let err = earlyFailure ?? CancellationError()
      lock.unlock()
      continuation.resume(throwing: err)
      return false
    }
    self.continuation = continuation
    lock.unlock()
    return true
  }

  func setTasks(work: Task<Void, Never>, timeout: Task<Void, Never>?) {
    lock.lock()
    if resolved {
      lock.unlock()
      work.cancel()
      timeout?.cancel()
      return
    }
    self.workTask = work
    self.timeoutTask = timeout
    lock.unlock()
  }

  func complete(
    with result: Result<T, Error>,
    onLateSuccess: (@Sendable (T) -> Void)? = nil
  ) {
    lock.lock()
    if resolved {
      lock.unlock()
      if case .success(let lateValue) = result {
        onLateSuccess?(lateValue)
      }
      return
    }
    resolved = true
    if continuation == nil, case .failure(let err) = result {
      earlyFailure = err
    }
    let cont = continuation
    continuation = nil
    let work = workTask
    let timeout = timeoutTask
    workTask = nil
    timeoutTask = nil
    lock.unlock()

    work?.cancel()
    timeout?.cancel()
    cont?.resume(with: result)
  }
}

private final class RaceCoordinatorState: @unchecked Sendable {
  private let lock = NSLock()
  private var settled = false
  private var earlyCancelled = false
  private var continuation: CheckedContinuation<TrustedHandshakeResult, Error>?
  private var remainingTotal: Int
  private var remainingLAN: Int
  private var remainingSystemTS: Int
  private var lanGateOpened: Bool
  private var systemTSGateOpened: Bool
  private var lanGateWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  private var lanSleepTasks: [UUID: Task<Void, Never>] = [:]
  private var systemTSGateWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  private var systemTSSleepTasks: [UUID: Task<Void, Never>] = [:]
  private var activeConnections: [UUID: any PinnaceConnectionProtocol] = [:]
  private var tasks: [Task<Void, Never>] = []
  private var bestFailure: Error?
  private let raceStartedAt: ContinuousClock.Instant
  private let recorder: ConnectionRaceRecorder?

  init(
    totalCount: Int,
    lanCount: Int,
    systemTSCount: Int,
    raceStartedAt: ContinuousClock.Instant,
    recorder: ConnectionRaceRecorder?
  ) {
    self.remainingTotal = totalCount
    self.remainingLAN = lanCount
    self.remainingSystemTS = systemTSCount
    self.lanGateOpened = (lanCount == 0)
    self.systemTSGateOpened = (systemTSCount == 0)
    self.raceStartedAt = raceStartedAt
    self.recorder = recorder
  }

  var isSettled: Bool {
    lock.withLock { settled }
  }

  func install(_ continuation: CheckedContinuation<TrustedHandshakeResult, Error>) -> Bool {
    lock.lock()
    if settled {
      let shouldCancel = earlyCancelled
      let err = bestFailure ?? TransportError.unreachable
      lock.unlock()
      continuation.resume(throwing: shouldCancel ? CancellationError() : err)
      return false
    }
    self.continuation = continuation
    lock.unlock()
    return true
  }

  func registerTasks(_ newTasks: [Task<Void, Never>]) {
    lock.lock()
    if settled {
      lock.unlock()
      for task in newTasks {
        task.cancel()
      }
      return
    }
    tasks.append(contentsOf: newTasks)
    lock.unlock()
  }

  func waitForLANHeadStart(duration: Duration) async {
    let waiterID = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        lock.lock()
        if settled || lanGateOpened {
          lock.unlock()
          cont.resume()
          return
        }
        lanGateWaiters[waiterID] = cont
        lock.unlock()

        let sleepTask = Task.detached(priority: .userInitiated) { [weak self] in
          try? await Task.sleep(for: duration)
          self?.wakeLANWaiter(id: waiterID)
        }

        lock.lock()
        if settled || lanGateOpened || lanGateWaiters[waiterID] == nil {
          lock.unlock()
          sleepTask.cancel()
        } else {
          lanSleepTasks[waiterID] = sleepTask
          lock.unlock()
        }
      }
    } onCancel: {
      self.wakeLANWaiter(id: waiterID)
    }
  }

  private func wakeLANWaiter(id: UUID) {
    lock.lock()
    let cont = lanGateWaiters.removeValue(forKey: id)
    let sleep = lanSleepTasks.removeValue(forKey: id)
    lock.unlock()
    sleep?.cancel()
    cont?.resume()
  }

  func waitForSystemTailscaleHeadStart(duration: Duration) async {
    let waiterID = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        lock.lock()
        if settled || systemTSGateOpened {
          lock.unlock()
          cont.resume()
          return
        }
        systemTSGateWaiters[waiterID] = cont
        lock.unlock()

        let sleepTask = Task.detached(priority: .userInitiated) { [weak self] in
          try? await Task.sleep(for: duration)
          self?.wakeSystemTSWaiter(id: waiterID)
        }

        lock.lock()
        if settled || systemTSGateOpened || systemTSGateWaiters[waiterID] == nil {
          lock.unlock()
          sleepTask.cancel()
        } else {
          systemTSSleepTasks[waiterID] = sleepTask
          lock.unlock()
        }
      }
    } onCancel: {
      self.wakeSystemTSWaiter(id: waiterID)
    }
  }

  private func wakeSystemTSWaiter(id: UUID) {
    lock.lock()
    let cont = systemTSGateWaiters.removeValue(forKey: id)
    let sleep = systemTSSleepTasks.removeValue(forKey: id)
    lock.unlock()
    sleep?.cancel()
    cont?.resume()
  }

  func registerConnection(_ connection: any PinnaceConnectionProtocol, id: UUID) -> Bool {
    lock.lock()
    if settled {
      lock.unlock()
      return false
    }
    activeConnections[id] = connection
    lock.unlock()
    return true
  }

  func removeAndCloseConnection(id: UUID) {
    lock.lock()
    let conn = activeConnections.removeValue(forKey: id)
    lock.unlock()
    conn?.close()
  }

  @discardableResult
  func tryWin(attemptID: UUID, result: TrustedHandshakeResult) -> Bool {
    lock.lock()
    if settled {
      let duplicate = activeConnections.removeValue(forKey: attemptID)
      lock.unlock()
      result.connection.close()
      if let duplicate, duplicate !== result.connection {
        duplicate.close()
      }
      return false
    }
    settled = true
    lanGateOpened = true
    systemTSGateOpened = true
    activeConnections.removeValue(forKey: attemptID)
    let losers = Array(activeConnections.values)
    activeConnections.removeAll()
    let tasksToCancel = tasks
    tasks.removeAll()
    let waiters = Array(lanGateWaiters.values) + Array(systemTSGateWaiters.values)
    lanGateWaiters.removeAll()
    systemTSGateWaiters.removeAll()
    let sleeps = Array(lanSleepTasks.values) + Array(systemTSSleepTasks.values)
    lanSleepTasks.removeAll()
    systemTSSleepTasks.removeAll()
    let cont = continuation
    continuation = nil
    lock.unlock()

    recorder?.markWon(
      id: attemptID,
      carrier: result.connection.carrier(),
      pathKind: result.connection.pathKind(),
      peerIP: result.connection.peerIp(),
      elapsedMs: result.elapsedMs
    )
    recorder?.markPendingAsCancelled(
      elapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - raceStartedAt)
    )

    for loser in losers where loser !== result.connection {
      loser.close()
    }
    for task in tasksToCancel {
      task.cancel()
    }
    for sleep in sleeps {
      sleep.cancel()
    }
    for waiter in waiters {
      waiter.resume()
    }
    cont?.resume(returning: result)
    return true
  }

  func recordFailure(_ error: Error, isLAN: Bool, isSystemTailscale: Bool) {
    lock.lock()
    if settled {
      lock.unlock()
      return
    }
    if !(error is CancellationError) {
      if let currentBest = bestFailure {
        if Self.errorPriority(error) > Self.errorPriority(currentBest) {
          bestFailure = error
        }
      } else {
        bestFailure = error
      }
    }
    if isLAN {
      remainingLAN = max(0, remainingLAN - 1)
      if remainingLAN == 0 && !lanGateOpened {
        lanGateOpened = true
      }
    }
    if isSystemTailscale {
      remainingSystemTS = max(0, remainingSystemTS - 1)
      if remainingSystemTS == 0 && !systemTSGateOpened {
        systemTSGateOpened = true
      }
    }
    var waitersToWake: [CheckedContinuation<Void, Never>] = []
    var sleepsToCancel: [Task<Void, Never>] = []
    if lanGateOpened && !lanGateWaiters.isEmpty {
      waitersToWake.append(contentsOf: lanGateWaiters.values)
      sleepsToCancel.append(contentsOf: lanSleepTasks.values)
      lanGateWaiters.removeAll()
      lanSleepTasks.removeAll()
    }
    if systemTSGateOpened && !systemTSGateWaiters.isEmpty {
      waitersToWake.append(contentsOf: systemTSGateWaiters.values)
      sleepsToCancel.append(contentsOf: systemTSSleepTasks.values)
      systemTSGateWaiters.removeAll()
      systemTSSleepTasks.removeAll()
    }

    remainingTotal = max(0, remainingTotal - 1)
    let shouldFinish = (remainingTotal == 0)
    var losers: [any PinnaceConnectionProtocol] = []
    var tasksToCancel: [Task<Void, Never>] = []
    var cont: CheckedContinuation<TrustedHandshakeResult, Error>?
    var finalError: Error = bestFailure ?? TransportError.unreachable
    if shouldFinish {
      settled = true
      losers = Array(activeConnections.values)
      activeConnections.removeAll()
      tasksToCancel = tasks
      tasks.removeAll()
      cont = continuation
      continuation = nil
      if finalError is CancellationError {
        finalError = TransportError.unreachable
      }
    }
    lock.unlock()

    for sleep in sleepsToCancel {
      sleep.cancel()
    }
    for waiter in waitersToWake {
      waiter.resume()
    }
    if shouldFinish {
      recorder?.markPendingAsCancelled(
        elapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - raceStartedAt)
      )
      for loser in losers {
        loser.close()
      }
      for task in tasksToCancel {
        task.cancel()
      }
      cont?.resume(throwing: finalError)
    }
  }

  func cancelAll() {
    lock.lock()
    if settled {
      lock.unlock()
      return
    }
    settled = true
    lanGateOpened = true
    systemTSGateOpened = true
    earlyCancelled = true
    let losers = Array(activeConnections.values)
    activeConnections.removeAll()
    let tasksToCancel = tasks
    tasks.removeAll()
    let waiters = Array(lanGateWaiters.values) + Array(systemTSGateWaiters.values)
    lanGateWaiters.removeAll()
    systemTSGateWaiters.removeAll()
    let sleeps = Array(lanSleepTasks.values) + Array(systemTSSleepTasks.values)
    lanSleepTasks.removeAll()
    systemTSSleepTasks.removeAll()
    let cont = continuation
    continuation = nil
    lock.unlock()

    recorder?.markPendingAsCancelled(
      elapsedMs: ConnectionRacer.durationToMilliseconds(ContinuousClock.now - raceStartedAt)
    )
    for loser in losers {
      loser.close()
    }
    for task in tasksToCancel {
      task.cancel()
    }
    for sleep in sleeps {
      sleep.cancel()
    }
    for waiter in waiters {
      waiter.resume()
    }
    cont?.resume(throwing: CancellationError())
  }

  private static func errorPriority(_ error: Error) -> Int {
    if let handshake = error as? TrustedHandshakeError {
      switch handshake {
      case .authenticationFailed(_, let matchedExpectedHostKey):
        return matchedExpectedHostKey ? 100 : 80
      case .peerKeyMismatch, .missingPeerKey:
        return 70
      case .unexpectedGreeting:
        return 50
      case .timedOut:
        return 20
      }
    }
    if let transport = error as? TransportError {
      switch transport {
      case .identity:
        return 70
      case .protocolViolation, .network, .closed:
        return 40
      case .dead:
        return 20
      case .unreachable:
        return 10
      }
    }
    if let urlError = error as? URLError, urlError.code == .timedOut {
      return 20
    }
    return 35
  }
}
