import Network
import PinnaceProtocol
import XCTest
@testable import PinnaceClient

private final class PortProbeGate: @unchecked Sendable {
  private let lock = NSLock()
  private var resumed = false
  private let conn: NWConnection
  private let continuation: CheckedContinuation<Bool, Never>

  init(conn: NWConnection, continuation: CheckedContinuation<Bool, Never>) {
    self.conn = conn
    self.continuation = continuation
  }

  func finish(_ value: Bool) {
    let shouldResume = lock.withLock { () -> Bool in
      guard !resumed else { return false }
      resumed = true
      return true
    }
    guard shouldResume else { return }
    conn.cancel()
    continuation.resume(returning: value)
  }
}

final class LiveHostProbeTests: XCTestCase {
  func testProbeLocalV014HostPort5988() async throws {
    let isListening = await checkPortOpen(host: "127.0.0.1", port: 5988)
    try XCTSkipUnless(isListening, "No PinnaceHost v0.1.4 listening on 127.0.0.1:5988")

    let identity = try TransportIdentity.generate()
    let prober = HostProber()
    let result = try await prober.probe(
      endpoint: HostEndpoint(host: "127.0.0.1", port: Relay.defaultPort),
      identity: identity,
      expectedHostKey: nil,
      fetchPreview: false,
      timeoutSeconds: 5.0
    )

    XCTAssertFalse(result.peerKey.isEmpty)
    print(
      "[LiveHostProbe v0.1.4 local] carrier=\(result.carrier.displayName) rttMs=\(result.rttMs) peerKey=\(result.peerKey.prefix(16))... bottle=\(result.bottle ?? "none") status=\(result.status.summary)"
    )
  }

  func testProbeConfiguredRemoteV014HostIfReachable() async throws {
    let rawHost = ProcessInfo.processInfo.environment["VEIL_LIVE_HOST"]?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    try XCTSkipIf(rawHost.isEmpty, "VEIL_LIVE_HOST environment variable not set")

    guard let endpoint = EndpointInputParser.parseEndpoint(rawHost) else {
      throw XCTSkip("VEIL_LIVE_HOST is not a valid host[:port] endpoint")
    }

    let isListening = await checkPortOpen(host: endpoint.host, port: endpoint.port)
    try XCTSkipUnless(isListening, "VEIL_LIVE_HOST endpoint not reachable from simulator network")

    let identity = try TransportIdentity.generate()
    let prober = HostProber()
    let result = try await prober.probe(
      endpoint: endpoint,
      identity: identity,
      expectedHostKey: nil,
      fetchPreview: false,
      timeoutSeconds: 5.0
    )

    XCTAssertFalse(result.peerKey.isEmpty)
    print(
      "[LiveHostProbe v0.1.4 remote] carrier=\(result.carrier.displayName) rttMs=\(result.rttMs) peerKey=\(result.peerKey.prefix(16))... bottle=\(result.bottle ?? "none") status=\(result.status.summary)"
    )
  }

  private func checkPortOpen(host: String, port: UInt16) async -> Bool {
    await withCheckedContinuation { continuation in
      let nwHost = NWEndpoint.Host(host)
      let nwPort = NWEndpoint.Port(rawValue: port)!
      let conn = NWConnection(host: nwHost, port: nwPort, using: .tcp)
      let gate = PortProbeGate(conn: conn, continuation: continuation)
      conn.stateUpdateHandler = { state in
        switch state {
        case .ready: gate.finish(true)
        case .failed, .cancelled: gate.finish(false)
        default: break
        }
      }
      conn.start(queue: DispatchQueue(label: "com.veil.client.portprobe.\(host)"))
      DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
        gate.finish(false)
      }
    }
  }
}
