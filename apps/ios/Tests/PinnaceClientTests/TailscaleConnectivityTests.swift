import Foundation
import PinnaceProtocol
import XCTest
@testable import PinnaceClient

private final class TailscaleMockConnection: PinnaceConnectionProtocol, @unchecked Sendable {
  private let lock = NSLock()
  private let _carrier: TransportCarrier
  private let _rttMs: UInt32
  private let _peerKey: String
  private let _peerIp: String
  private let _pathKind: TransportPathKind
  private var closed = false
  private var queue: [TransportFrame]
  private var recvWaiters: [CheckedContinuation<TransportFrame, Error>] = []

  init(
    carrier: TransportCarrier = .quic,
    rttMs: UInt32 = 24,
    peerKey: String,
    peerIp: String,
    pathKind: TransportPathKind = .direct,
    initialFrames: [TransportFrame]
  ) {
    self._carrier = carrier
    self._rttMs = rttMs
    self._peerKey = peerKey
    self._peerIp = peerIp
    self._pathKind = pathKind
    self.queue = initialFrames
  }

  func carrier() -> TransportCarrier { _carrier }
  func rttMs() -> UInt32 { _rttMs }
  func peerKey() -> String { _peerKey }
  func peerIp() -> String { _peerIp }
  func pathKind() -> TransportPathKind { _pathKind }

  func send(frame: TransportFrame) async throws {
    let isClosed = lock.withLock { closed }
    if isClosed { throw TransportError.closed }
  }

  func recv() async throws -> TransportFrame {
    try await withCheckedThrowingContinuation { continuation in
      lock.lock()
      if !queue.isEmpty {
        let next = queue.removeFirst()
        lock.unlock()
        continuation.resume(returning: next)
        return
      }
      if closed {
        lock.unlock()
        continuation.resume(throwing: TransportError.closed)
        return
      }
      recvWaiters.append(continuation)
      lock.unlock()
    }
  }

  func admit() {}
  func enterSession() {}

  func close() {
    let waiters = lock.withLock { () -> [CheckedContinuation<TransportFrame, Error>] in
      guard !closed else { return [] }
      closed = true
      let pending = recvWaiters
      recvWaiters.removeAll()
      return pending
    }
    for waiter in waiters {
      waiter.resume(throwing: TransportError.closed)
    }
  }
}

private final class TailscaleMockTransport: PinnaceTransportProtocol, @unchecked Sendable {
  private let lock = NSLock()
  private var _dialedHosts: [String] = []
  private let hostKey: String
  private let hostName: String

  var dialedHosts: [String] {
    lock.withLock { _dialedHosts }
  }

  init(hostKey: String, hostName: String = "demo-mac") {
    self.hostKey = hostKey
    self.hostName = hostName
  }

  func connect(
    identity: TransportIdentity,
    host: String,
    port: UInt16,
    hostKey: String?
  ) async throws -> any PinnaceConnectionProtocol {
    lock.withLock {
      _dialedHosts.append("\(host):\(port)")
    }
    let helloInfo = HostInfo(
      computerName: hostName,
      platform: .macos,
      features: [.launcher],
      controller: nil,
      locked: nil
    )
    let helloPayload = try RelayFrame.controlPayload(ControlResponse.hello(host: helloInfo))
    let frames = [
      TransportFrame(channel: .bottle, payload: Data("BN · Mock 0.1.4".utf8)),
      TransportFrame(channel: .control, payload: helloPayload),
    ]
    return TailscaleMockConnection(
      carrier: .quic,
      rttMs: 28,
      peerKey: self.hostKey,
      peerIp: host,
      pathKind: .direct,
      initialFrames: frames
    )
  }
}

private final class FlagBox: @unchecked Sendable {
  private let lock = NSLock()
  private var flag = false

  func set() {
    lock.withLock { flag = true }
  }

  var value: Bool {
    lock.withLock { flag }
  }
}

final class TailscaleConnectivityTests: XCTestCase {
  func testFakeIPTunnelDetectionAndSystemTunnelModes() {
    XCTAssertTrue(TailscaleAddressDetector.isFakeIPTunnelIPv4("198.18.0.1"))
    XCTAssertTrue(TailscaleAddressDetector.isFakeIPTunnelIPv4("198.19.255.254"))
    XCTAssertFalse(TailscaleAddressDetector.isFakeIPTunnelIPv4("198.17.255.255"))
    XCTAssertFalse(TailscaleAddressDetector.isFakeIPTunnelIPv4("198.20.0.1"))
    XCTAssertFalse(TailscaleAddressDetector.isFakeIPTunnelIPv4("100.64.0.10"))
    XCTAssertFalse(TailscaleAddressDetector.isFakeIPTunnelIPv4("invalid"))

    let native = TailscaleAddressDetector.SystemTunnelSummary(
      tailnetIPv4: "100.64.0.2",
      tailnetIPv6: nil,
      proxyTunnelInterface: "utun4",
      proxyTunnelIPv4: "198.18.0.1",
      activeUTunInterfaces: ["utun4", "utun5"]
    )
    XCTAssertEqual(native.mode, .nativeTailscale)
    XCTAssertTrue(native.hasNativeTailscale)
    XCTAssertTrue(native.hasProxyVPNTunnel)

    let surgeProxy = TailscaleAddressDetector.SystemTunnelSummary(
      tailnetIPv4: nil,
      tailnetIPv6: nil,
      proxyTunnelInterface: "utun3",
      proxyTunnelIPv4: "198.18.0.1",
      activeUTunInterfaces: ["utun3"]
    )
    XCTAssertEqual(surgeProxy.mode, .proxyVPNTunnel)
    XCTAssertFalse(surgeProxy.hasNativeTailscale)
    XCTAssertTrue(surgeProxy.hasProxyVPNTunnel)

    let genericVPN = TailscaleAddressDetector.SystemTunnelSummary(
      tailnetIPv4: nil,
      tailnetIPv6: nil,
      proxyTunnelInterface: nil,
      proxyTunnelIPv4: nil,
      activeUTunInterfaces: ["utun2"]
    )
    XCTAssertEqual(genericVPN.mode, .genericVPNTunnel)

    XCTAssertEqual(TailscaleAddressDetector.SystemTunnelSummary.empty.mode, .none)
  }

  func testTailnetStateMetadataParsingAndDERPCatalog() {
    let sampleJson = """
    {
      "control_url": "https://controlplane.tailscale.com",
      "hostname": "iphone-veil-pinnace",
      "machine_key_hex": "001122",
      "node_key_hex": "334455",
      "nl_pub_hex": "667788",
      "backend_log_id": "abc",
      "login_name": "user@example.com",
      "tailnet_name": "tailnet.example.ts.net",
      "ipv4": "100.64.0.11",
      "ipv6": "fd7a:115c:a1e0::10:1",
      "host_peers": {
        "hostkey_abc": "100.64.0.12"
      }
    }
    """
    let parsed = TailnetStateMetadata.parse(stateJson: sampleJson)
    XCTAssertEqual(parsed?.hostname, "iphone-veil-pinnace")
    XCTAssertEqual(parsed?.tailnetName, "tailnet.example.ts.net")
    XCTAssertEqual(parsed?.loginName, "user@example.com")
    XCTAssertEqual(parsed?.ipv4, "100.64.0.11")
    XCTAssertEqual(parsed?.ipv6, "fd7a:115c:a1e0::10:1")
    XCTAssertEqual(parsed?.hostPeers["hostkey_abc"], "100.64.0.12")

    XCTAssertEqual(TailscaleDERPRegionCatalog.regionName(for: 7), "Tokyo (tok)")
    XCTAssertEqual(TailscaleDERPRegionCatalog.regionName(for: 20), "Hong Kong (hkg)")
    XCTAssertEqual(TailscaleDERPRegionCatalog.displayLabel(for: 7), "Tokyo (tok) · #7")
    XCTAssertEqual(TailscaleDERPRegionCatalog.displayLabel(for: 900), "自建 DERP (#900)")
    XCTAssertTrue(TailscaleDERPRegionCatalog.isCustomRegion(900))
    XCTAssertFalse(TailscaleDERPRegionCatalog.isCustomRegion(7))
    XCTAssertEqual(TailscaleDERPRegionCatalog.displayLabel(for: nil), "未知")
  }

  @MainActor
  func testTailnetServiceRecognizesSurgeProxyTunnelWithoutNativeTailnetIP() {
    let surgeSummary = TailscaleAddressDetector.SystemTunnelSummary(
      tailnetIPv4: nil,
      tailnetIPv6: nil,
      proxyTunnelInterface: "utun3",
      proxyTunnelIPv4: "198.18.0.1",
      activeUTunInterfaces: ["utun3"]
    )
    let service = TailnetService(startMonitoring: false, systemTunnelProvider: { surgeSummary })

    XCTAssertFalse(service.hasNativeSystemTailscaleInterface)
    XCTAssertTrue(service.hasSystemProxyVPNTunnel)
    XCTAssertTrue(service.isSystemTailscaleActive)
    XCTAssertEqual(service.settingsSummaryText, "代理 VPN · 198.18.0.1")
  }

  @MainActor
  func testSessionConnectsTo100xWhenEmbeddedOffAndNoInterfaceDetected() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilTSConnect-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let expectedKey = String(repeating: "a", count: 64)
    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.ts100x.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let tailnetService = TailnetService(startMonitoring: false, systemTunnelProvider: { .empty })
    let mockTransport = TailscaleMockTransport(hostKey: expectedKey, hostName: "demo-mac")
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: trustStore,
      transport: mockTransport,
      tailnetService: tailnetService
    )
    defer { session.disconnect() }

    session.connect(
      to: [HostEndpoint(host: "100.64.0.10", port: 5988)],
      customName: "Office Mac",
      expectedHostKey: expectedKey,
      viewportSize: DisplaySize(width: 1206, height: 2622)
    )

    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
      if session.routeSource == .systemTailscale {
        break
      }
      try await Task.sleep(for: .milliseconds(15))
    }

    XCTAssertEqual(mockTransport.dialedHosts, ["100.64.0.10:5988"])
    XCTAssertEqual(session.routeSource, .systemTailscale)
    XCTAssertEqual(session.activeEndpoint?.host, "100.64.0.10")
    XCTAssertEqual(session.activePeerIP, "100.64.0.10")
    XCTAssertNotNil(session.lastConnectionRaceReport)
    XCTAssertFalse(session.tailscaleDiagnosticsSnapshot.isRelayed)
    XCTAssertEqual(session.tailscaleDiagnosticsSnapshot.channelKindTitle, "系统 Tailscale 直连")
  }

  func testConnectionRacerPrefersSystemTailscaleOverEmbeddedAndWakesImmediatelyOnFailure() async throws {
    let expectedKey = String(repeating: "b", count: 64)
    let helloPayload = try RelayFrame.controlPayload(
      ControlResponse.hello(
        host: HostInfo(computerName: "demo-mac", platform: .macos, features: [.launcher], controller: nil, locked: nil)
      )
    )

    // Case A: System Tailscale wins within head start; embedded Tailnet is never even dialed.
    let embeddedDialedInCaseA = FlagBox()
    let recorderA = ConnectionRaceRecorder(stage: "Stage 1")
    let sysCandidateA = ConnectionRaceCandidate(
      endpoint: HostEndpoint(host: "100.64.0.10", port: 5988),
      origin: .systemTailscale,
      category: .tailscale
    ) {
      try await Task.sleep(for: .milliseconds(20))
      return TailscaleMockConnection(
        carrier: .quic,
        rttMs: 24,
        peerKey: expectedKey,
        peerIp: "100.64.0.10",
        pathKind: .direct,
        initialFrames: [TransportFrame(channel: .control, payload: helloPayload)]
      )
    }
    let embeddedCandidateA = ConnectionRaceCandidate(
      endpoint: HostEndpoint(host: "100.64.0.12", port: 5988),
      origin: .embeddedTailnet,
      category: .tailscale
    ) {
      embeddedDialedInCaseA.set()
      return TailscaleMockConnection(
        carrier: .quic,
        rttMs: 120,
        peerKey: expectedKey,
        peerIp: "100.64.0.12",
        pathKind: .punched,
        initialFrames: [TransportFrame(channel: .control, payload: helloPayload)]
      )
    }

    let winnerA = try await ConnectionRacer.race(
      candidates: [sysCandidateA, embeddedCandidateA],
      expectedHostKey: expectedKey,
      lanHeadStart: .milliseconds(50),
      systemTailscaleHeadStart: .milliseconds(150),
      perAttemptTimeout: .seconds(2),
      recorder: recorderA
    )
    winnerA.connection.close()

    XCTAssertEqual(winnerA.origin, .systemTailscale)
    XCTAssertFalse(embeddedDialedInCaseA.value)
    let recordsA = recorderA.snapshot()
    XCTAssertEqual(recordsA.count, 2)
    XCTAssertEqual(recordsA[0].headStartDelayMs, 0)
    if case .won(let carrier, _, _) = recordsA[0].outcome {
      XCTAssertEqual(carrier, .quic)
    } else {
      XCTFail("Expected systemTailscale candidate to win")
    }
    XCTAssertEqual(recordsA[1].headStartDelayMs, 150)
    XCTAssertEqual(recordsA[1].outcome, .cancelled)

    // Case B: System Tailscale fails immediately -> embedded candidate wakes immediately without waiting 150ms.
    let recorderB = ConnectionRaceRecorder(stage: "Stage 1")
    let sysCandidateB = ConnectionRaceCandidate(
      endpoint: HostEndpoint(host: "100.64.0.10", port: 5988),
      origin: .systemTailscale,
      category: .tailscale
    ) {
      throw TransportError.unreachable
    }
    let embeddedCandidateB = ConnectionRaceCandidate(
      endpoint: HostEndpoint(host: "100.64.0.12", port: 5988),
      origin: .embeddedTailnet,
      category: .tailscale
    ) {
      TailscaleMockConnection(
        carrier: .quic,
        rttMs: 45,
        peerKey: expectedKey,
        peerIp: "100.64.0.12",
        pathKind: .punched,
        initialFrames: [TransportFrame(channel: .control, payload: helloPayload)]
      )
    }

    let startB = ContinuousClock.now
    let winnerB = try await ConnectionRacer.race(
      candidates: [sysCandidateB, embeddedCandidateB],
      expectedHostKey: expectedKey,
      lanHeadStart: .milliseconds(50),
      systemTailscaleHeadStart: .milliseconds(150),
      perAttemptTimeout: .seconds(2),
      recorder: recorderB
    )
    let elapsedBMs = ConnectionRacer.durationToMilliseconds(ContinuousClock.now - startB)
    winnerB.connection.close()

    XCTAssertEqual(winnerB.origin, .embeddedTailnet)
    XCTAssertLessThan(elapsedBMs, 120)
    let recordsB = recorderB.snapshot()
    XCTAssertEqual(recordsB.count, 2)
    if case .failed = recordsB[0].outcome {
      // Expected
    } else {
      XCTFail("Expected systemTailscale failure to be recorded")
    }
    if case .won = recordsB[1].outcome {
      // Expected
    } else {
      XCTFail("Expected embeddedTailnet to win after immediate gate wakeup")
    }
  }
}
