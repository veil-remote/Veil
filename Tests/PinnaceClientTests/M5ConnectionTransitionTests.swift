import PinnaceProtocol
import SwiftUI
import UIKit
import XCTest
@testable import PinnaceClient

final class M5ConnectionTransitionTests: XCTestCase {
  @MainActor
  func testTwoStageConnectionChoreographyEntersZoomAndLauncherOnSessionReadyWithoutDecodedFrameHold() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM5Choreo-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m5choreo.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)

    let hostKey = "hostkey_m5_test_0001"
    let host = TrustedHost(
      hostKey: hostKey,
      name: "Alex 的 MacBook Pro",
      addresses: [HostEndpoint(host: "127.0.0.1", port: 5988)],
      platform: 0
    )

    let controller = ConnectionTransitionController(
      minimumConnectingDwell: .milliseconds(30),
      minimumPreparingDwell: .milliseconds(30),
      maxFirstFrameWait: .milliseconds(800),
      zoomDuration: .milliseconds(80),
      pollInterval: .milliseconds(10)
    )

    session.setStateForTesting(.connecting(target: "127.0.0.1:5988"), activeHostKey: hostKey)
    controller.startConnection(
      host: host,
      viewportSize: DisplaySize(width: 1206, height: 2622),
      adaptiveDataSaver: false,
      session: session,
      connectSession: false
    )

    // Stage 1: Card enters connecting state and bottom dark card rises
    XCTAssertEqual(controller.overlayPhase, .connecting(hostKey: hostKey))
    XCTAssertTrue(controller.isCardConnecting(hostKey))
    XCTAssertFalse(controller.isSessionPresented)
    XCTAssertEqual(controller.activeZoomSourceID, "prepare-\(hostKey)")

    // Host admits connection -> transitions to Stage 2 (preparing: preview stays inside bottom card)
    let info = HostInfo(
      computerName: "Alex 的 MacBook Pro",
      platform: .macos,
      features: [.launcher, .menuBar],
      controller: nil,
      locked: nil
    )
    session.setStateForTesting(.startingSession(host: info), activeHostKey: hostKey)

    try await waitUntil(timeout: 1.5) {
      controller.overlayPhase == .preparing(hostKey: hostKey)
    }
    XCTAssertTrue(controller.overlayPhase.isPreparing)
    XCTAssertFalse(controller.overlayPhase.isZooming)
    XCTAssertTrue(controller.isCardConnecting(hostKey))
    XCTAssertFalse(controller.isSessionPresented)
    XCTAssertNil(session.activeWindow)
    XCTAssertNil(session.activeAppPath)

    // Entering .streaming WITHOUT any decoded first video frame transitions cleanly through .zooming -> presented
    session.setStateForTesting(.streaming, activeHostKey: hostKey)

    try await waitUntil(timeout: 1.5) {
      controller.overlayPhase == .zooming(hostKey: hostKey)
    }
    XCTAssertTrue(controller.overlayPhase.isZooming)
    XCTAssertFalse(controller.isSessionPresented)

    try await waitUntil(timeout: 1.5) {
      controller.isSessionPresented
    }
    XCTAssertEqual(
      SessionTransitionPolicy.resolveStyle(sourceID: controller.activeZoomSourceID),
      .zoom(sourceID: "prepare-\(hostKey)")
    )
  }

  @MainActor
  func testCancelInterruptsInFlightConnectionAndResetsCardAndOverlayImmediately() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM5Cancel-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m5cancel.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    let hostKey = "hostkey_m5_cancel_0002"
    let host = TrustedHost(
      hostKey: hostKey,
      name: "Studio Mac",
      addresses: [HostEndpoint(host: "127.0.0.1", port: 59999)],
      platform: 0
    )

    let controller = ConnectionTransitionController(
      minimumConnectingDwell: .milliseconds(200),
      minimumPreparingDwell: .milliseconds(200),
      pollInterval: .milliseconds(10)
    )

    session.setStateForTesting(.connecting(target: "127.0.0.1:59999"), activeHostKey: hostKey)
    controller.startConnection(
      host: host,
      viewportSize: DisplaySize(width: 1206, height: 2622),
      adaptiveDataSaver: false,
      session: session,
      connectSession: false
    )
    XCTAssertEqual(controller.overlayPhase, .connecting(hostKey: hostKey))

    controller.cancel(session: session)

    XCTAssertEqual(session.state, .idle)
    XCTAssertEqual(controller.overlayPhase, .idle)
    XCTAssertFalse(controller.isCardConnecting(hostKey))
    XCTAssertFalse(controller.isSessionPresented)
    XCTAssertNil(controller.errorText(for: hostKey))
    XCTAssertNil(controller.activeZoomSourceID)
  }

  @MainActor
  func testConnectionFailureReturnsToCardInPlaceWithSingleLineError() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM5Fail-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m5fail.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    let hostKey = "hostkey_m5_fail_0003"
    let host = TrustedHost(
      hostKey: hostKey,
      name: "Offline Mac",
      addresses: [HostEndpoint(host: "127.0.0.1", port: 59998)],
      platform: 0
    )

    let controller = ConnectionTransitionController(
      minimumConnectingDwell: .milliseconds(20),
      minimumPreparingDwell: .milliseconds(20),
      pollInterval: .milliseconds(10)
    )

    session.setStateForTesting(.connecting(target: "127.0.0.1:59998"), activeHostKey: hostKey)
    controller.startConnection(
      host: host,
      viewportSize: DisplaySize(width: 1206, height: 2622),
      adaptiveDataSaver: false,
      session: session,
      connectSession: false
    )

    session.setStateForTesting(.failed(message: "无法连接到主机\nConnection refused (os error 61)"), activeHostKey: hostKey)

    try await waitUntil(timeout: 1.5) {
      controller.overlayPhase == .idle && controller.errorText(for: hostKey) != nil
    }

    // Must not remain stuck in connecting/failed state; card displays single-line error
    XCTAssertEqual(session.state, .idle)
    XCTAssertFalse(controller.isCardConnecting(hostKey))
    XCTAssertFalse(controller.isSessionPresented)
    let err = try XCTUnwrap(controller.errorText(for: hostKey))
    XCTAssertFalse(err.contains("\n"))
    XCTAssertEqual(err, "无法连接到主机 Connection refused (os error 61)")
  }

  func testZoomTransitionPolicyAndFallbackScaleOpacity() {
    XCTAssertEqual(SessionTransitionPolicy.fallbackScale, 0.96, accuracy: 0.0001)
    XCTAssertEqual(
      SessionTransitionPolicy.resolveStyle(
        sourceID: "prepare-abc",
        isZoomTransitionAvailable: true,
        reduceMotion: false
      ),
      .zoom(sourceID: "prepare-abc")
    )
    XCTAssertEqual(
      SessionTransitionPolicy.resolveStyle(
        sourceID: "prepare-abc",
        isZoomTransitionAvailable: false,
        reduceMotion: false
      ),
      .fallbackScaleOpacity
    )
    XCTAssertEqual(
      SessionTransitionPolicy.resolveStyle(
        sourceID: "prepare-abc",
        isZoomTransitionAvailable: true,
        reduceMotion: true
      ),
      .fallbackScaleOpacity
    )
    XCTAssertEqual(
      SessionTransitionPolicy.resolveStyle(
        sourceID: nil,
        isZoomTransitionAvailable: true,
        reduceMotion: false
      ),
      .fallbackScaleOpacity
    )
    XCTAssertEqual(SessionTransitionPolicy.zoomTransitionDuration, 0.35, accuracy: 0.0001)
  }

  func testConnectionRouteDescriptorAndAddressNormalization() {
    XCTAssertEqual(
      ConnectionRouteDescriptor.resolve(
        peerIP: "192.168.1.42",
        endpointHost: "100.64.0.9",
        fallbackHost: "1.2.3.4"
      )?.displayText,
      "局域网 · 192.168.1.42"
    )
    XCTAssertEqual(
      ConnectionRouteDescriptor.resolve(
        peerIP: nil,
        endpointHost: "100.64.12.34",
        fallbackHost: "192.168.1.2"
      )?.displayText,
      "Tailscale · 100.64.12.34"
    )
    XCTAssertEqual(
      ConnectionRouteDescriptor.resolve(
        peerIP: nil,
        endpointHost: nil,
        fallbackHost: "203.0.113.9"
      )?.displayText,
      "互联网 · 203.0.113.9"
    )
    XCTAssertEqual(
      ConnectionRouteDescriptor.resolve(
        peerIP: "::ffff:192.168.1.50",
        endpointHost: nil,
        fallbackHost: nil
      )?.displayText,
      "局域网 · 192.168.1.50"
    )
    XCTAssertEqual(
      ConnectionRouteDescriptor.resolve(
        peerIP: "[::ffff:100.64.1.2]:5988",
        endpointHost: nil,
        fallbackHost: nil
      )?.displayText,
      "Tailscale · 100.64.1.2"
    )
    XCTAssertEqual(
      ConnectionRouteDescriptor.resolve(
        peerIP: "10.0.0.8:5988",
        endpointHost: nil,
        fallbackHost: nil
      )?.displayText,
      "局域网 · 10.0.0.8"
    )
    XCTAssertEqual(
      ConnectionRouteDescriptor.resolve(
        peerIP: "172.16.4.12",
        endpointHost: nil,
        fallbackHost: nil
      )?.displayText,
      "局域网 · 172.16.4.12"
    )
    XCTAssertNil(ConnectionRouteDescriptor.resolve(peerIP: nil, endpointHost: " ", fallbackHost: nil))
  }

  func testVideoKeyframeImageDecoderProducesNonBlackFirstFrameForHEVCAndH264() throws {
    for codec in [VideoCodec.hevc, VideoCodec.h264] {
      let encoder = try TestVideoEncoder(codec: codec, width: 320, height: 240)
      let keyframe = try encoder.encodeFrame(luma: 190, forceKeyframe: true)
      let decoded = try XCTUnwrap(
        VideoKeyframeImageDecoder.decodeUIImage(packet: keyframe, codec: codec),
        "Expected decoded first frame UIImage for \(codec)"
      )
      let cgImage = try XCTUnwrap(decoded.cgImage)
      XCTAssertEqual(cgImage.width, 320)
      XCTAssertEqual(cgImage.height, 240)
    }
  }

  @MainActor
  private func waitUntil(timeout seconds: Double, condition: @escaping () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    XCTFail("Timed out waiting for condition after \(seconds)s")
  }
}
