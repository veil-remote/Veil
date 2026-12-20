import PinnaceProtocol
import XCTest
@testable import PinnaceClient

private final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ initial: Value) {
    self.value = initial
  }

  func withValue<R>(_ body: (inout Value) -> R) -> R {
    lock.withLock { body(&value) }
  }

  var snapshot: Value {
    lock.withLock { value }
  }
}

final class ProtocolEndToEndTests: XCTestCase {
  @MainActor
  func testFullPairingTrustReconnectHEVCStreamingDockAndInputs() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilE2E-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let host = try await MockPinnaceHost(pairingCode: "482910", password: "secret123", videoCodec: .hevc)
    await host.start()

    let clientIdentity = try TransportIdentity.generate()
    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.e2e.\(UUID().uuidString)",
      fallbackDirectory: tempDir,
      previewDirectory: tempDir.appendingPathComponent("previews")
    )
    let session = PinnaceSessionClient(
      identity: clientIdentity,
      trustedStore: trustStore,
      clientDeviceName: "Test iPhone 17",
      clientDeviceKind: .iphone
    )

    let parsedSamples = LockedBox<[(codec: VideoCodec, dims: CGSize)]>([])
    let parser = VideoPacketParser()
    session.onVideoPacket = { packet, codec in
      if case .sample(_, let dims) = parser.parse(packet, codec: codec) {
        parsedSamples.withValue { $0.append((codec, dims)) }
      }
    }

    let endpoint = HostEndpoint(host: "127.0.0.1", port: host.port)
    session.connect(
      to: [endpoint],
      customName: "Lab Mac",
      expectedHostKey: nil,
      viewportSize: DisplaySize(width: 393, height: 852)
    )

    try await waitUntil(timeout: 5) {
      if case .awaitingCodeEntry = session.state { return true }
      return false
    }

    session.submitPairingCode("111111")
    try await waitUntil(timeout: 5) {
      if case .awaitingCodeEntry(_, _, let err) = session.state, err != nil { return true }
      return false
    }

    session.submitPairingCode("482910")
    try await waitUntil(timeout: 5) {
      if case .awaitingPassword = session.state { return true }
      return false
    }

    session.submitPassword("wrongpass")
    try await waitUntil(timeout: 5) {
      if case .awaitingPassword(_, _, _, let err) = session.state, err != nil { return true }
      return false
    }

    session.submitPassword("secret123")
    try await waitUntil(timeout: 5) {
      session.state == .streaming
        && !parsedSamples.snapshot.isEmpty
        && session.launcher != nil
        && !session.appIcons.isEmpty
    }
    let samplesSnapshot = parsedSamples.snapshot
    XCTAssertEqual(samplesSnapshot.first?.codec, .hevc)
    XCTAssertEqual(samplesSnapshot.first?.dims, CGSize(width: 320, height: 240))

    let expectedHostKey = host.hostKey
    let savedHost = try XCTUnwrap(trustStore.host(forKey: expectedHostKey))
    XCTAssertEqual(savedHost.displayName, "Lab Mac")
    XCTAssertEqual(savedHost.addresses, [endpoint])

    let notesApp = try XCTUnwrap(session.launcher?.dock.first { $0.name == "Notes" })
    let framesBeforeLaunch = parsedSamples.snapshot.count
    session.openApp(path: notesApp.path)
    try await waitUntil(timeout: 5) {
      session.showsWindow && parsedSamples.snapshot.count > framesBeforeLaunch
    }

    session.sendPointer(x: 0.25, y: 0.50, buttons: .left)
    session.sendPointer(x: 0.25, y: 0.50, buttons: [])
    session.sendPointer(x: 0.40, y: 0.40, buttons: .left)
    session.sendPointer(x: 0.60, y: 0.65, buttons: .left)
    session.sendPointer(x: 0.60, y: 0.65, buttons: [])
    session.sendScroll(x: 0.5, y: 0.5, dx: 0.0, dy: 0.1, phase: .began)
    session.sendScroll(x: 0.5, y: 0.5, dx: 0.0, dy: -0.08, phase: .changed)
    session.sendScroll(x: 0.5, y: 0.5, dx: 0.0, dy: 0.0, phase: .ended)
    session.sendMagnify(x: 0.5, y: 0.5, amount: 0.15, phase: .changed)
    session.sendKeyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("c").value))
    session.sendText("你好 Veil")
    session.resizeDisplay(to: DisplaySize(width: 1440, height: 900))

    try await waitUntil(timeout: 5) {
      let inputs = await host.receivedInputs
      let texts = await host.receivedTexts
      let resizes = await host.resizedDisplays
      return inputs.count >= 12
        && texts.contains("你好 Veil")
        && resizes.contains(DisplaySize(width: 1440, height: 900))
    }

    session.disconnect()
    try await waitUntil(timeout: 3) { session.state == .idle }

    parsedSamples.withValue { $0.removeAll() }
    session.connect(
      to: savedHost.addresses,
      customName: savedHost.customName,
      expectedHostKey: savedHost.hostKey,
      viewportSize: DisplaySize(width: 393, height: 852)
    )
    try await waitUntil(timeout: 5) {
      session.state == .streaming && !parsedSamples.snapshot.isEmpty
    }

    let prober = HostProber()
    let probe = try await prober.probe(
      endpoint: endpoint,
      identity: clientIdentity,
      expectedHostKey: savedHost.hostKey,
      fetchPreview: true
    )
    XCTAssertTrue(probe.status.isOnline)
    XCTAssertNotNil(probe.previewJPEG)

    session.disconnect()
    await host.stop()
  }

  @MainActor
  func testH264StreamNegotiationAndDecode() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilH264-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let host = try await MockPinnaceHost(pairingCode: "654321", password: "pw", videoCodec: .h264)
    await host.start()

    let clientIdentity = try TransportIdentity.generate()
    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.h264.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: clientIdentity, trustedStore: trustStore)

    let decodedH264Dims = LockedBox<CGSize?>(nil)
    let parser = VideoPacketParser()
    session.onVideoPacket = { packet, codec in
      if codec == .h264, case .sample(let sample, let dims) = parser.parse(packet, codec: .h264) {
        if (try? TestPixelDecoder.decode(sample)) != nil {
          decodedH264Dims.withValue { $0 = dims }
        }
      }
    }

    let endpoint = HostEndpoint(host: "127.0.0.1", port: host.port)
    session.connect(to: [endpoint], expectedHostKey: nil, viewportSize: DisplaySize(width: 393, height: 852))
    try await waitUntil(timeout: 5) {
      if case .awaitingCodeEntry = session.state { return true }
      return false
    }
    session.submitPairingCode("654321")
    try await waitUntil(timeout: 5) {
      if case .awaitingPassword = session.state { return true }
      return false
    }
    session.submitPassword("pw")
    try await waitUntil(timeout: 5) {
      session.state == .streaming && decodedH264Dims.snapshot == CGSize(width: 320, height: 240)
    }

    session.disconnect()
    await host.stop()
  }

  @MainActor
  func testLateVideoSinkAttachmentAfterStreamingReceivesBufferedKeyframe() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilLateSink-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let host = try await MockPinnaceHost(pairingCode: "482910", password: "secret123", videoCodec: .hevc)
    await host.start()

    let clientIdentity = try TransportIdentity.generate()
    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.latesink.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: clientIdentity, trustedStore: trustStore)

    // Intentionally connect BEFORE assigning `session.onVideoPacket` (mirrors SessionContainerView lifecycle).
    let endpoint = HostEndpoint(host: "127.0.0.1", port: host.port)
    session.connect(to: [endpoint], expectedHostKey: nil, viewportSize: DisplaySize(width: 393, height: 852))
    try await waitUntil(timeout: 5) {
      if case .awaitingCodeEntry = session.state { return true }
      return false
    }
    session.submitPairingCode("482910")
    try await waitUntil(timeout: 5) {
      if case .awaitingPassword = session.state { return true }
      return false
    }
    session.submitPassword("secret123")
    try await waitUntil(timeout: 5) {
      session.state == .streaming && session.receivedVideoFrames >= 1
    }

    let snapBeforeAttach = session.telemetry.snapshot()
    XCTAssertGreaterThanOrEqual(snapBeforeAttach.packetsReceived, 1)
    // Launcher fetch must defer until after the first video frame settles so SCStream/replayd isn't contended.
    XCTAssertNil(snapBeforeAttach.launcherRequestedMs)

    let decodedDims = LockedBox<CGSize?>(nil)
    let parser = VideoPacketParser()
    let telemetry = session.telemetry
    session.onVideoPacket = { packet, codec in
      if case .sample(let sample, let dims) = parser.parse(packet, codec: codec) {
        if (try? TestPixelDecoder.decode(sample)) != nil {
          telemetry.recordSampleEnqueued(dimensions: dims)
          decodedDims.withValue { $0 = dims }
        }
      }
    }

    try await waitUntil(timeout: 3) {
      decodedDims.snapshot == CGSize(width: 320, height: 240)
    }

    let snapAfterAttach = session.telemetry.snapshot()
    XCTAssertGreaterThanOrEqual(snapAfterAttach.samplesEnqueued, 1)
    XCTAssertEqual(snapAfterAttach.videoWidth, 320)
    XCTAssertEqual(snapAfterAttach.videoHeight, 240)
    XCTAssertNotNil(snapAfterAttach.transportConnectedMs)
    XCTAssertNotNil(snapAfterAttach.helloReceivedMs)
    XCTAssertNotNil(snapAfterAttach.beginSessionSentMs)
    XCTAssertNotNil(snapAfterAttach.sessionReadyMs)
    XCTAssertNotNil(snapAfterAttach.controllerReceivedMs)
    XCTAssertNotNil(snapAfterAttach.videoSinkAttachedMs)
    XCTAssertNotNil(snapAfterAttach.firstPacketReceivedMs)
    XCTAssertNotNil(snapAfterAttach.firstSampleEnqueuedMs)

    try await waitUntil(timeout: 3) {
      session.launcher != nil
    }
    XCTAssertNotNil(session.telemetry.snapshot().launcherRequestedMs)

    session.disconnect()
    await host.stop()
  }

  @MainActor
  private func waitUntil(timeout seconds: Double, condition: @escaping () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTFail("Timed out waiting for condition after \(seconds)s")
  }
}
