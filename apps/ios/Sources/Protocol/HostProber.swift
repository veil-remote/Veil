import Foundation
import PinnaceProtocol

public struct ProbeResult: Sendable, Equatable {
  public enum AdmissionStatus: Sendable, Equatable {
    case trusted(HostInfo)
    case pairingOpen
    case passwordRequired(MacUser)
    case pairingClosed
    case denied(AuthenticationFailure)

    public var summary: String {
      switch self {
      case .trusted(let info): "在线（已信任 · \(info.computerName)）"
      case .pairingOpen: "可连接（配对窗口已打开）"
      case .passwordRequired(let user): "需要 \(user.name) 登录密码"
      case .pairingClosed: "可达（Mac 配对窗口未打开）"
      case .denied(let reason): "拒绝接入（\(reason)）"
      }
    }

    public var isOnline: Bool {
      switch self {
      case .trusted, .pairingOpen, .passwordRequired: true
      case .pairingClosed, .denied: false
      }
    }
  }

  public let endpoint: HostEndpoint
  public let carrier: TransportCarrier
  public let rttMs: UInt32
  public let peerKey: String
  public let bottle: String?
  public let status: AdmissionStatus
  public let previewJPEG: Data?
}

/// Probes host reachability, admission state, and optional 16:10 desktop preview thumbnail (`v0.1.4` wire format).
public struct HostProber: Sendable {
  private let transport: any PinnaceTransportProtocol

  public init(transport: any PinnaceTransportProtocol = CoreTransport()) {
    self.transport = transport
  }

  public func probe(
    endpoint: HostEndpoint,
    identity: TransportIdentity,
    expectedHostKey: String?,
    fetchPreview: Bool = false,
    timeoutSeconds: Double = 4.5
  ) async throws -> ProbeResult {
    let connBox = ProbeConnectionBox()
    let transportRef = transport
    let trimmedExpected = expectedHostKey?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedExpected = (trimmedExpected?.isEmpty == false) ? trimmedExpected : nil

    do {
      let result = try await ConnectionRacer.withNonBlockingTimeout(
        duration: .seconds(timeoutSeconds),
        timeoutError: { URLError(.timedOut) }
      ) {
        let conn = try await transportRef.connect(
          identity: identity,
          host: endpoint.host,
          port: endpoint.port,
          hostKey: resolvedExpected
        )
        guard connBox.install(conn) else {
          throw CancellationError()
        }
        defer { connBox.closeNow() }
        try Task.checkCancellation()

        let peerKey = conn.peerKey().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !peerKey.isEmpty else {
          throw TrustedHandshakeError.missingPeerKey
        }
        if let resolvedExpected, peerKey != resolvedExpected {
          throw TrustedHandshakeError.peerKeyMismatch(expected: resolvedExpected, actual: peerKey)
        }

        var bottleText: String?
        var greeting: ControlResponse?

        while greeting == nil {
          try Task.checkCancellation()
          let frame = try await conn.recv()
          switch frame.channel {
          case .bottle:
            bottleText = String(data: frame.payload, encoding: .utf8)
          case .control:
            greeting = try ControlResponse.decode(frame.payload)
          default:
            break
          }
        }

        let status: ProbeResult.AdmissionStatus
        var previewJPEG: Data?

        switch greeting! {
        case .hello(let hostInfo):
          status = .trusted(hostInfo)
          if fetchPreview {
            let reqPayload = try RelayFrame.controlPayload(ControlRequest.fetchPreview)
            try await conn.send(frame: TransportFrame(channel: .control, payload: reqPayload))
            while previewJPEG == nil {
              try Task.checkCancellation()
              let frame = try await conn.recv()
              if frame.channel == .blob, let blob = try? Blob(frame.payload), case .preview(let jpeg) = blob {
                previewJPEG = jpeg
                break
              }
            }
          }
        case .pairingRequired:
          status = .pairingOpen
        case .passwordRequired(let user):
          status = .passwordRequired(user)
        case .authenticationFailed(let reason):
          status = reason == .pairingClosed ? .pairingClosed : .denied(reason)
        default:
          status = .pairingClosed
        }

        return ProbeResult(
          endpoint: endpoint,
          carrier: conn.carrier(),
          rttMs: conn.rttMs(),
          peerKey: peerKey,
          bottle: bottleText,
          status: status,
          previewJPEG: previewJPEG
        )
      }
      connBox.closeNow()
      return result
    } catch {
      connBox.closeNow()
      throw error
    }
  }

  /// Probes all deduplicated endpoints in parallel with Happy Eyeballs 50ms LAN head-start.
  /// The first online (`isOnline == true`) result wins immediately and cancels all remaining probes.
  public func probeAll(
    endpoints: [HostEndpoint],
    identity: TransportIdentity,
    expectedHostKey: String?,
    fetchPreview: Bool = false,
    timeoutSeconds: Double = 3.0,
    lanHeadStart: Duration = ConnectionRacer.lanHeadStartDuration
  ) async throws -> ProbeResult {
    let unique = ConnectionAddressClassifier.deduplicateEndpoints(endpoints)
    guard !unique.isEmpty else {
      throw URLError(.cannotFindHost)
    }
    if unique.count == 1 {
      return try await probe(
        endpoint: unique[0],
        identity: identity,
        expectedHostKey: expectedHostKey,
        fetchPreview: fetchPreview,
        timeoutSeconds: timeoutSeconds
      )
    }

    let lanCount = unique.count(where: { ConnectionAddressClassifier.classify($0.host) == .lan })
    let state = ProbeRaceState(totalCount: unique.count, lanCount: lanCount)
    let prober = self

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard state.install(continuation) else { return }
        if Task.isCancelled {
          state.cancelAll()
          return
        }

        var spawned: [Task<Void, Never>] = []
        spawned.reserveCapacity(unique.count)
        for endpoint in unique {
          let isLAN = ConnectionAddressClassifier.classify(endpoint.host) == .lan
          let task = Task.detached(priority: .utility) {
            if !isLAN && lanHeadStart > .zero {
              await state.waitForLANHeadStart(duration: lanHeadStart)
            }
            if state.isSettled || Task.isCancelled {
              return
            }
            do {
              let result = try await prober.probe(
                endpoint: endpoint,
                identity: identity,
                expectedHostKey: expectedHostKey,
                fetchPreview: fetchPreview,
                timeoutSeconds: timeoutSeconds
              )
              if result.status.isOnline {
                state.win(with: result)
              } else {
                state.recordNonOnline(result, isLAN: isLAN)
              }
            } catch {
              state.recordError(error, isLAN: isLAN)
            }
          }
          spawned.append(task)
        }
        state.registerTasks(spawned)
      }
    } onCancel: {
      state.cancelAll()
    }
  }
}

private final class ProbeConnectionBox: @unchecked Sendable {
  private let lock = NSLock()
  private var closed = false
  private var connection: (any PinnaceConnectionProtocol)?

  func install(_ conn: any PinnaceConnectionProtocol) -> Bool {
    lock.lock()
    if closed {
      lock.unlock()
      conn.close()
      return false
    }
    self.connection = conn
    lock.unlock()
    return true
  }

  func closeNow() {
    lock.lock()
    if closed {
      lock.unlock()
      return
    }
    closed = true
    let conn = connection
    connection = nil
    lock.unlock()
    conn?.close()
  }
}

private final class ProbeRaceState: @unchecked Sendable {
  private let lock = NSLock()
  private var settled = false
  private var earlyCancelled = false
  private var continuation: CheckedContinuation<ProbeResult, Error>?
  private var remainingTotal: Int
  private var remainingLAN: Int
  private var lanGateOpened: Bool
  private var lanGateWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  private var lanSleepTasks: [UUID: Task<Void, Never>] = [:]
  private var tasks: [Task<Void, Never>] = []
  private var fallbackResult: ProbeResult?
  private var lastError: Error?

  init(totalCount: Int, lanCount: Int) {
    self.remainingTotal = totalCount
    self.remainingLAN = lanCount
    self.lanGateOpened = (lanCount == 0)
  }

  var isSettled: Bool {
    lock.withLock { settled }
  }

  func install(_ continuation: CheckedContinuation<ProbeResult, Error>) -> Bool {
    lock.lock()
    if settled {
      let shouldCancel = earlyCancelled
      let err = lastError ?? URLError(.cannotConnectToHost)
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

        let sleepTask = Task.detached(priority: .utility) { [weak self] in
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

  func win(with result: ProbeResult) {
    lock.lock()
    if settled {
      lock.unlock()
      return
    }
    settled = true
    lanGateOpened = true
    let tasksToCancel = tasks
    tasks.removeAll()
    let waiters = Array(lanGateWaiters.values)
    lanGateWaiters.removeAll()
    let sleeps = Array(lanSleepTasks.values)
    lanSleepTasks.removeAll()
    let cont = continuation
    continuation = nil
    lock.unlock()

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
  }

  func recordNonOnline(_ result: ProbeResult, isLAN: Bool) {
    lock.lock()
    if settled {
      lock.unlock()
      return
    }
    if fallbackResult == nil {
      fallbackResult = result
    }
    finishOneLocked(isLAN: isLAN)
  }

  func recordError(_ error: Error, isLAN: Bool) {
    lock.lock()
    if settled {
      lock.unlock()
      return
    }
    if !(error is CancellationError) {
      if lastError == nil || isTimeoutError(lastError!) && !isTimeoutError(error) {
        lastError = error
      }
    }
    finishOneLocked(isLAN: isLAN)
  }

  private func finishOneLocked(isLAN: Bool) {
    if isLAN {
      remainingLAN = max(0, remainingLAN - 1)
      if remainingLAN == 0 && !lanGateOpened {
        lanGateOpened = true
      }
    }
    let shouldWakeWaiters = lanGateOpened && !lanGateWaiters.isEmpty
    let waitersToWake = shouldWakeWaiters ? Array(lanGateWaiters.values) : []
    let sleepsToCancel = shouldWakeWaiters ? Array(lanSleepTasks.values) : []
    if shouldWakeWaiters {
      lanGateWaiters.removeAll()
      lanSleepTasks.removeAll()
    }

    remainingTotal = max(0, remainingTotal - 1)
    let shouldFinish = (remainingTotal == 0)
    var tasksToCancel: [Task<Void, Never>] = []
    var cont: CheckedContinuation<ProbeResult, Error>?
    let resolvedFallback = fallbackResult
    let resolvedError = lastError ?? URLError(.cannotConnectToHost)
    if shouldFinish {
      settled = true
      tasksToCancel = tasks
      tasks.removeAll()
      cont = continuation
      continuation = nil
    }
    lock.unlock()

    for sleep in sleepsToCancel {
      sleep.cancel()
    }
    for waiter in waitersToWake {
      waiter.resume()
    }
    if shouldFinish {
      for task in tasksToCancel {
        task.cancel()
      }
      if let resolvedFallback {
        cont?.resume(returning: resolvedFallback)
      } else {
        cont?.resume(throwing: resolvedError)
      }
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
    earlyCancelled = true
    let tasksToCancel = tasks
    tasks.removeAll()
    let waiters = Array(lanGateWaiters.values)
    lanGateWaiters.removeAll()
    let sleeps = Array(lanSleepTasks.values)
    lanSleepTasks.removeAll()
    let cont = continuation
    continuation = nil
    lock.unlock()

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

  private func isTimeoutError(_ error: Error) -> Bool {
    if let urlErr = error as? URLError, urlErr.code == .timedOut {
      return true
    }
    if case .dead = error as? TransportError {
      return true
    }
    if case .timedOut = error as? TrustedHandshakeError {
      return true
    }
    return false
  }
}
