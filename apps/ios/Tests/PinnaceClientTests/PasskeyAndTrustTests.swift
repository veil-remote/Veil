import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

final class PasskeyAndTrustTests: XCTestCase {
  func testV014ProtocolVectors() throws {
    let takeControl = try RelayFrame.controlPayload(ControlRequest.takeControl)
    XCTAssertEqual(takeControl.map { String(format: "%02x", $0) }.joined(), "a107a0")

    let resize = try RelayFrame.controlPayload(
      ControlRequest.resizeDisplay(DisplaySize(width: 1180, height: 2556))
    )
    XCTAssertEqual(resize.map { String(format: "%02x", $0) }.joined(), "a108a100a20019049c011909fc")

    let controller = try RelayFrame.controlPayload(
      ControlResponse.controller(.other(name: "iPad"), showsWindow: false)
    )
    XCTAssertEqual(controller.map { String(format: "%02x", $0) }.joined(), "a10aa200a101a100646950616401f4")

    XCTAssertEqual(Relay.preamble, Data([0x42, 0x4E, 0x01, 0x00]))
    XCTAssertEqual(Relay.alpn, "pinnace/1")
  }

  func testPasskey20RoundsMatchAndRejectWrongCode() throws {
    let clientKey = String(repeating: "a", count: 64)
    let hostKey = String(repeating: "b", count: 64)
    let code = "042917"

    var exchange = try PasskeyExchange(code: code, ownKey: clientKey, peerKey: hostKey)
    var nextReq = try exchange.startRequest()

    for expectedRound in 0..<Passkey.rounds {
      guard case .passkeyCommit(let r, let clientCommit) = nextReq else {
        return XCTFail("Expected passkeyCommit at round \(expectedRound)")
      }
      XCTAssertEqual(r, expectedRound)
      let bit = try XCTUnwrap(Passkey.bit(expectedRound, of: code))
      let hostNonce = Pairing.random(count: Passkey.nonceLength)
      let hostCommit = Passkey.commitment(
        role: .host,
        ownKey: hostKey,
        peerKey: clientKey,
        round: expectedRound,
        nonce: hostNonce,
        bit: bit
      )

      let commitStep = try exchange.handle(.passkeyCommit(round: expectedRound, commitment: hostCommit))
      guard case .send(.passkeyReveal(let revealRound, let clientNonce)) = commitStep else {
        return XCTFail("Expected passkeyReveal at round \(expectedRound)")
      }
      XCTAssertEqual(revealRound, expectedRound)
      XCTAssertTrue(
        Passkey.opens(
          clientCommit,
          by: .phone,
          ownKey: hostKey,
          peerKey: clientKey,
          round: expectedRound,
          nonce: clientNonce,
          bit: bit
        )
      )

      let revealStep = try exchange.handle(.passkeyReveal(round: expectedRound, nonce: hostNonce))
      if expectedRound == Passkey.rounds - 1 {
        XCTAssertEqual(revealStep, .passed)
      } else {
        guard case .send(let req) = revealStep else {
          return XCTFail("Expected next passkeyCommit")
        }
        nextReq = req
      }
    }

    var badExchange = try PasskeyExchange(code: "123456", ownKey: clientKey, peerKey: hostKey)
    _ = try badExchange.startRequest()
    let wrongBit: UInt8 = (Passkey.bit(0, of: "123456") ?? 0) ^ 1
    let badNonce = Pairing.random(count: Passkey.nonceLength)
    let badCommit = Passkey.commitment(
      role: .host,
      ownKey: hostKey,
      peerKey: clientKey,
      round: 0,
      nonce: badNonce,
      bit: wrongBit
    )
    _ = try badExchange.handle(.passkeyCommit(round: 0, commitment: badCommit))
    XCTAssertThrowsError(try badExchange.handle(.passkeyReveal(round: 0, nonce: badNonce)))
  }

  func testIdentityAndTrustedHostStoreRoundTrip() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilClientTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let idStore = IdentityStore(
      service: "com.veil.client.test.identity.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let first = try idStore.loadOrCreate()
    let second = try idStore.loadOrCreate()
    XCTAssertEqual(first.key, second.key)

    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.trust.\(UUID().uuidString)",
      fallbackDirectory: tempDir,
      previewDirectory: tempDir.appendingPathComponent("previews")
    )

    let host = TrustedHost(
      hostKey: "deadbeef12345678",
      name: "Test Mac",
      addresses: [HostEndpoint(host: "127.0.0.1", port: 5988)],
      platform: 0
    )
    try trustStore.upsert(host)
    XCTAssertEqual(trustStore.all().count, 1)
    XCTAssertEqual(trustStore.host(forKey: "deadbeef12345678")?.displayName, "Test Mac")

    try trustStore.rename(hostKey: "deadbeef12345678", customName: "Studio")
    XCTAssertEqual(trustStore.host(forKey: "deadbeef12345678")?.displayName, "Studio")

    let previewBytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
    trustStore.savePreview(previewBytes, for: "deadbeef12345678")
    XCTAssertEqual(trustStore.loadPreview(for: "deadbeef12345678"), previewBytes)

    try trustStore.remove(hostKey: "deadbeef12345678")
    XCTAssertTrue(trustStore.all().isEmpty)
    XCTAssertNil(trustStore.loadPreview(for: "deadbeef12345678"))
  }

  func testKeysymMapperAndReceiverMetrics() {
    XCTAssertEqual(KeysymMapper.keysym(for: .keyboardEscape), Keysym.escape)
    XCTAssertEqual(KeysymMapper.keysym(for: .keyboardReturnOrEnter), Keysym.returnKey)
    XCTAssertEqual(KeysymMapper.keysym(for: .keypadEnter), Keysym.returnKey)
    XCTAssertEqual(KeysymMapper.keysym(for: .keyboardLeftArrow), Keysym.left)
    XCTAssertEqual(KeysymMapper.keysym(for: .keyboardLeftGUI), Keysym.commandLeft)
    XCTAssertEqual(Keysym.forScalar("中"), 0x0100_0000 | UnicodeScalar("中").value)

    let metrics = ReceiverMetrics()
    metrics.recordVideoPacket(sentAtUs: 1_000_000, payloadByteCount: 20_000, tookUs: 2_000, nowUs: 1_005_000)
    metrics.recordVideoPacket(sentAtUs: 1_020_000, payloadByteCount: 24_000, tookUs: 3_000, nowUs: 1_045_000)
    let report = metrics.drainReport(nowUs: 1_255_000)
    XCTAssertNotNil(report)
    XCTAssertEqual(report?.bytes, 44_000)
    XCTAssertEqual(report?.queueDelay, 20)
    XCTAssertNotNil(report?.capacity)
  }

  func testCompactHostNameFormatting() {
    XCTAssertEqual(SessionHUDFormatting.compactHostName("Alex的MacBook Pro"), "Alex的 MBP")
    XCTAssertEqual(SessionHUDFormatting.compactHostName("Alex 的 MacBook Air"), "Alex 的 MBA")
    XCTAssertEqual(SessionHUDFormatting.compactHostName("Mac Studio"), "Studio")
    XCTAssertEqual(SessionHUDFormatting.compactHostName("Mac mini"), "Mini")
    XCTAssertEqual(SessionHUDFormatting.compactHostName(nil), "Mac")
    XCTAssertEqual(SessionHUDFormatting.compactHostName("   "), "Mac")
  }

  func testStreamTelemetryStartupStepMilestones() throws {
    let telemetry = StreamTelemetry()
    telemetry.resetAndMarkConnectStart()
    telemetry.markTransportConnected(carrier: "QUIC", rttMs: 2)
    telemetry.markHelloReceived()
    telemetry.markBeginSessionSent()
    telemetry.markSessionReady(codec: "hevc", carrier: "QUIC")
    telemetry.markControllerReceived()
    telemetry.markQualityReceived()
    telemetry.markVideoSinkAttached()
    telemetry.recordPacketReceived(bytes: 3600, rttMs: 2)
    telemetry.recordSampleEnqueued(dimensions: CGSize(width: 1206, height: 2622), parseEnqueueUs: 1200)
    telemetry.markLauncherRequested()

    let snap = telemetry.snapshot()
    XCTAssertNotNil(snap.transportConnectedMs)
    XCTAssertNotNil(snap.helloReceivedMs)
    XCTAssertNotNil(snap.controllerReceivedMs)
    XCTAssertNotNil(snap.qualityReceivedMs)
    XCTAssertNotNil(snap.videoSinkAttachedMs)
    XCTAssertNotNil(snap.launcherRequestedMs)
    XCTAssertNotNil(snap.connectToTransportMs)
    XCTAssertNotNil(snap.transportToHelloMs)
    XCTAssertNotNil(snap.beginSessionToSessionReadyMs)
    XCTAssertNotNil(snap.sessionReadyToFirstPacketMs)
    XCTAssertNotNil(snap.firstPacketToFirstSampleMs)

    let encoded = try JSONEncoder().encode(snap)
    let decoded = try JSONDecoder().decode(StreamTelemetry.Snapshot.self, from: encoded)
    XCTAssertEqual(decoded.carrier, "QUIC")
    XCTAssertEqual(decoded.codec, "hevc")
  }

  @MainActor
  func testSessionCanvasHUDToggleGesturesDoNotSendPointerEvents() {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()

    let tapGestures = vc.registeredGestureRecognizersForTesting.compactMap { $0 as? UITapGestureRecognizer }
    XCTAssertTrue(tapGestures.contains { $0.numberOfTouchesRequired == 1 && $0.numberOfTapsRequired == 1 })
    XCTAssertTrue(tapGestures.contains { $0.numberOfTouchesRequired == 2 && $0.numberOfTapsRequired == 1 })
    XCTAssertTrue(tapGestures.contains { $0.numberOfTouchesRequired == 2 && $0.numberOfTapsRequired == 2 })
    XCTAssertTrue(tapGestures.contains { $0.numberOfTouchesRequired == 3 && $0.numberOfTapsRequired == 1 })

    var pointerEvents: [(Double, Double, PointerButtons)] = []
    var toggleCount = 0
    vc.onPointerEvent = { x, y, buttons in
      pointerEvents.append((x, y, buttons))
    }
    vc.onToggleHUD = {
      toggleCount += 1
    }

    vc.invokeHUDToggleForTesting()
    XCTAssertEqual(toggleCount, 1)
    XCTAssertTrue(pointerEvents.isEmpty)
  }
}
