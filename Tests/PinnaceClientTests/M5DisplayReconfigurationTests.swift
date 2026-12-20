import AVFoundation
import PinnaceProtocol
import SwiftUI
import UIKit
import XCTest
@testable import PinnaceClient

private final class InMemoryReconfigConnection: PinnaceConnectionProtocol, @unchecked Sendable {
  private let inboundStream: AsyncStream<TransportFrame>
  private let inboundContinuation: AsyncStream<TransportFrame>.Continuation

  init() {
    let (stream, continuation) = AsyncStream.makeStream(of: TransportFrame.self)
    self.inboundStream = stream
    self.inboundContinuation = continuation
  }

  func carrier() -> TransportCarrier { .quic }
  func rttMs() -> UInt32 { 3 }
  func peerKey() -> String { "mock-host-key-m56" }
  func peerIp() -> String { "127.0.0.1" }
  func admit() {}
  func enterSession() {}

  func send(frame: TransportFrame) async throws {
    guard frame.channel == .control,
          let req = try? ControlRequest.decode(frame.payload)
    else { return }

    switch req {
    case .beginSession(let options, _):
      let resolved = options.display
      enqueueControl(.sessionReady(display: resolved, videoCodec: .hevc, audioCodec: .aacELD))
      enqueueControl(.controller(.you, showsWindow: true))
    case .resizeDisplay(let newSize):
      enqueueControl(.display(newSize))
    default:
      break
    }
  }

  func recv() async throws -> TransportFrame {
    for await frame in inboundStream {
      return frame
    }
    throw TransportError.closed
  }

  func enqueueControl(_ response: ControlResponse) {
    guard let payload = try? RelayFrame.controlPayload(response) else { return }
    inboundContinuation.yield(TransportFrame(channel: .control, payload: payload))
  }

  func close() {
    inboundContinuation.finish()
  }
}

private struct InMemoryReconfigTransport: PinnaceTransportProtocol {
  let connection: InMemoryReconfigConnection

  func connect(
    identity _: TransportIdentity,
    host _: String,
    port _: UInt16,
    hostKey _: String?
  ) async throws -> any PinnaceConnectionProtocol {
    let info = HostInfo(
      computerName: "Test MacBook Pro",
      platform: .macos,
      features: [.menuBar, .touchBar],
      controller: nil,
      locked: nil
    )
    connection.enqueueControl(.hello(host: info))
    return connection
  }
}

final class M5DisplayReconfigurationTests: XCTestCase {
  func testViewportInputCoordinateRemappingAcrossPortraitAndLandscape() {
    // 1. @3x full-screen physical pixel remapping: 1206x2622 -> 2622x1206
    let portrait3x = ViewportInputCoordinateMapper(
      viewportBounds: CGRect(x: 0, y: 0, width: 402, height: 874),
      hostDisplaySize: DisplaySize(width: 1206, height: 2622),
      videoDimensions: CGSize(width: 1206, height: 2622),
      scaleMode: .aspectFit
    )
    let portraitViewTap = CGPoint(x: 402 * 0.25, y: 874 * 0.5)
    let portraitNorm = portrait3x.normalizedPoint(fromViewPoint: portraitViewTap)
    XCTAssertEqual(portraitNorm.x, 0.25, accuracy: 0.0001)
    XCTAssertEqual(portraitNorm.y, 0.50, accuracy: 0.0001)
    let portraitHostPx = portrait3x.hostPixelPoint(fromViewPoint: portraitViewTap)
    XCTAssertEqual(portraitHostPx.x, 301.5, accuracy: 0.01)
    XCTAssertEqual(portraitHostPx.y, 1311.0, accuracy: 0.01)

    let landscape3x = ViewportInputCoordinateMapper(
      viewportBounds: CGRect(x: 0, y: 0, width: 874, height: 402),
      hostDisplaySize: DisplaySize(width: 2622, height: 1206),
      videoDimensions: CGSize(width: 2622, height: 1206),
      scaleMode: .aspectFit
    )
    let landscapeViewTap = CGPoint(x: 874 * 0.25, y: 402 * 0.5)
    let landscapeNorm = landscape3x.normalizedPoint(fromViewPoint: landscapeViewTap)
    XCTAssertEqual(landscapeNorm.x, 0.25, accuracy: 0.0001)
    XCTAssertEqual(landscapeNorm.y, 0.50, accuracy: 0.0001)
    let landscapeHostPx = landscape3x.hostPixelPoint(fromViewPoint: landscapeViewTap)
    XCTAssertEqual(landscapeHostPx.x, 655.5, accuracy: 0.01)
    XCTAssertEqual(landscapeHostPx.y, 603.0, accuracy: 0.01)

    // 2. 1x logical display space check (402x874 -> 874x402)
    let landscape1x = ViewportInputCoordinateMapper(
      viewportBounds: CGRect(x: 0, y: 0, width: 874, height: 402),
      hostDisplaySize: DisplaySize(width: 874, height: 402),
      videoDimensions: .zero, // right after swapchain recreate before first frame dimensions arrive
      scaleMode: .aspectFit
    )
    XCTAssertEqual(landscape1x.hostPixelPoint(fromNormalized: CGPoint(x: 0.25, y: 0.5)).x, 218.5, accuracy: 0.01)
    XCTAssertEqual(landscape1x.hostPixelPoint(fromNormalized: CGPoint(x: 0.75, y: 0.5)).x, 655.5, accuracy: 0.01)
  }

  func testSafeAreaAdjacentViewportAndPhysicalPixelSizingNeverEmitsPoints() {
    // Portrait iPhone 17: 402x874, top=62, bottom=34
    let portraitBounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    let portraitSafe = CGRect(x: 0, y: 62, width: 402, height: 778)
    let portraitReserved = SessionBottomBarLayout.reservedBottomViewportHeight(
      screenSize: portraitBounds.size,
      safeAreaBottom: 34
    )
    let portraitVideoFrame = ViewportInputCoordinateMapper.videoContainerFrame(
      in: portraitBounds,
      safeAreaLayoutFrame: portraitSafe,
      reservedBottomHeight: portraitReserved,
      enforceLandscapeSideMargin: true
    )
    let portraitBarBottomPad = SessionBottomBarLayout.bottomPaddingFromScreenEdge(
      safeAreaBottom: 34,
      isLandscape: false
    )
    let portraitBarTopY = portraitBounds.height - portraitBarBottomPad - SessionBottomBarLayout.barHeight
    // Video bottom sits strictly 12pt above the 52pt bottom dock (zero overlap).
    XCTAssertEqual(portraitBarTopY - portraitVideoFrame.maxY, 12, accuracy: 0.5)

    let portraitPixels = ViewportInputCoordinateMapper.physicalDisplaySize(
      forPointSize: portraitVideoFrame.size,
      displayScale: 3.0
    )
    XCTAssertEqual(portraitPixels.width, 1206)
    XCTAssertEqual(portraitPixels.height, 2168)
    XCTAssertEqual(portraitPixels.width % 2, 0)
    XCTAssertEqual(portraitPixels.height % 2, 0)
    XCTAssertGreaterThan(portraitPixels.width, Int(portraitBounds.width))

    // Landscape iPhone 17: 874x402, symmetric left/right side rails reserve 64pt (8pt edge + 48pt button + 8pt gap), 0pt bottom dock reservation
    let landscapeBounds = CGRect(x: 0, y: 0, width: 874, height: 402)
    let landscapeSafe = CGRect(x: 62, y: 0, width: 750, height: 381)
    let landscapeReserved = SessionBottomBarLayout.reservedBottomViewportHeight(
      screenSize: landscapeBounds.size,
      safeAreaBottom: 21
    )
    XCTAssertEqual(landscapeReserved, 0, accuracy: 0.001)
    let landscapeVideoFrame = ViewportInputCoordinateMapper.videoContainerFrame(
      in: landscapeBounds,
      safeAreaLayoutFrame: landscapeSafe,
      reservedBottomHeight: landscapeReserved,
      enforceLandscapeSideMargin: true
    )
    XCTAssertEqual(landscapeVideoFrame.minX, 64, accuracy: 0.5)
    XCTAssertEqual(landscapeBounds.maxX - landscapeVideoFrame.maxX, 64, accuracy: 0.5)
    XCTAssertEqual(landscapeVideoFrame.width, 746, accuracy: 0.5)
    XCTAssertEqual(landscapeVideoFrame.height, 381, accuracy: 0.5)

    let landscapeDockWidth = SessionBottomBarLayout.effectiveDockContainerWidth(
      screenWidth: 874,
      screenHeight: 402,
      safeAreaLeading: 62,
      safeAreaTrailing: 62
    )
    XCTAssertEqual(landscapeDockWidth, 402, accuracy: 0.01)

    let landscapePixels = ViewportInputCoordinateMapper.physicalDisplaySize(
      forPointSize: landscapeVideoFrame.size,
      displayScale: 3.0
    )
    XCTAssertEqual(landscapePixels.width, 2238)
    XCTAssertEqual(landscapePixels.height, 1142)
    XCTAssertEqual(landscapePixels.width % 2, 0)
    XCTAssertEqual(landscapePixels.height % 2, 0)
    XCTAssertGreaterThan(landscapePixels.width, Int(landscapeBounds.width))
  }

  @MainActor
  func testCanvasSwapchainRecreationAndPostReconfigurationFirstTapAccuracy() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    vc.videoScaleMode = .aspectFit
    vc.enforceLandscapeSideSafeArea = true
    vc.autoReserveBottomDockHeight = true
    window.rootViewController = vc
    window.isHidden = false

    let base = window.safeAreaInsets
    vc.additionalSafeAreaInsets = UIEdgeInsets(
      top: 62 - base.top,
      left: -base.left,
      bottom: 34 - base.bottom,
      right: -base.right
    )
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.view.frame = window.bounds
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()

    XCTAssertEqual(vc.videoView.displayLayer.videoGravity, .resizeAspect)
    let initialGeneration = vc.videoView.swapchainGeneration

    // Rotate to landscape 874x402
    window.bounds = CGRect(x: 0, y: 0, width: 874, height: 402)
    vc.view.frame = window.bounds
    let landscapeBase = window.safeAreaInsets
    vc.additionalSafeAreaInsets = UIEdgeInsets(
      top: -landscapeBase.top,
      left: 62 - landscapeBase.left,
      bottom: 21 - landscapeBase.bottom,
      right: 62 - landscapeBase.right
    )
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()

    let committedLandscape = DisplaySize(width: 2238, height: 1142)
    vc.prepareForCommittedDisplayMode(committedLandscape)
    XCTAssertEqual(vc.videoView.swapchainGeneration, initialGeneration + 1)
    XCTAssertEqual(vc.videoView.displayLayer.videoGravity, .resizeAspect)
    XCTAssertEqual(vc.videoView.transform, .identity)
    XCTAssertTrue(vc.viewportResizeMaskView.isUserInteractionEnabled)

    // Lift mask (simulating first-frame gate exit), then verify first tap at (0.25, 0.5) hits exact target.
    vc.setReconfiguringMaskVisible(false)
    XCTAssertFalse(vc.viewportResizeMaskView.isUserInteractionEnabled)

    // First tap right after mask fade-out at (0.25, 0.5) inside the new landscape video container
    var dispatchedPointers: [(x: Double, y: Double, buttons: PointerButtons)] = []
    vc.onPointerEvent = { x, y, buttons in
      dispatchedPointers.append((x, y, buttons))
    }
    let containerFrame = vc.videoContainerView.frame
    let tapInRootView = CGPoint(
      x: containerFrame.minX + containerFrame.width * 0.25,
      y: containerFrame.minY + containerFrame.height * 0.50
    )
    vc.simulateSingleTapHandlerForTesting(atViewPoint: tapInRootView)

    let clickDown = try XCTUnwrap(dispatchedPointers.first(where: { $0.buttons.contains(.left) }))
    XCTAssertEqual(clickDown.x, 0.25, accuracy: 0.002)
    XCTAssertEqual(clickDown.y, 0.50, accuracy: 0.002)

    window.isHidden = true
  }

  @MainActor
  func testReconfiguringStateMachineCoalescingFirstFrameGateAndTimeoutFallback() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM56State-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m56.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let conn = InMemoryReconfigConnection()
    let transport = InMemoryReconfigTransport(connection: conn)
    let session = PinnaceSessionClient(identity: identity, trustedStore: store, transport: transport)

    var sentRequests: [ControlRequest] = []
    var recreatedSwapchains: [DisplaySize] = []
    session.onControlRequestSentForTesting = { req in
      sentRequests.append(req)
    }
    session.onRecreateVideoSwapchain = { size in
      recreatedSwapchains.append(size)
    }

    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: 5988)],
      viewportSize: DisplaySize(width: 1206, height: 2168)
    )

    for _ in 0..<30 where session.state != .streaming {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(session.state, .streaming)
    sentRequests.removeAll()

    // Step 1: Burst of rapid viewport changes must wait for 250ms continuous stability before committing .reconfiguring ONCE.
    let transientLandscape = DisplaySize(width: 2200, height: 980)
    let settledLandscape = DisplaySize(width: 2250, height: 1002)
    session.requestDisplayModeReconfiguration(
      to: transientLandscape,
      reason: "viewWillTransition",
      coalesceWindow: .milliseconds(250),
      firstFrameTimeout: .milliseconds(600)
    )
    // Before 250ms stability elapses, session stays .streaming with zero swapchain teardown.
    XCTAssertEqual(session.state, .streaming)
    XCTAssertTrue(session.isActiveStreamingSession)

    try await Task.sleep(for: .milliseconds(45))
    session.requestDisplayModeReconfiguration(
      to: settledLandscape,
      reason: "viewDidLayoutSubviews",
      coalesceWindow: .milliseconds(250),
      firstFrameTimeout: .milliseconds(600)
    )
    // Duplicate within 250ms window must not reset or double-commit.
    try await Task.sleep(for: .milliseconds(35))
    session.requestDisplayModeReconfiguration(
      to: settledLandscape,
      reason: "viewDidLayoutSubviews",
      coalesceWindow: .milliseconds(250),
      firstFrameTimeout: .milliseconds(600)
    )
    XCTAssertEqual(session.reconfigurationCommitCount, 0)
    XCTAssertTrue(recreatedSwapchains.isEmpty)

    // Wait past the 250ms stability window for commit.
    try await Task.sleep(for: .milliseconds(280))
    XCTAssertEqual(session.reconfigurationCommitCount, 1)
    XCTAssertEqual(recreatedSwapchains, [settledLandscape])
    XCTAssertEqual(session.state, .reconfiguring(display: settledLandscape))
    XCTAssertTrue(session.isReconfiguring)

    let resizeRequests = sentRequests.compactMap { req -> DisplaySize? in
      if case .resizeDisplay(let s) = req { return s }
      return nil
    }
    let keyframeRequests = sentRequests.filter {
      if case .requestKeyframe = $0 { return true }
      return false
    }
    XCTAssertEqual(resizeRequests, [settledLandscape])
    XCTAssertEqual(keyframeRequests.count, 1)

    // Step 2: Stale portrait frame must NOT lift the first-frame gate.
    session.notifyDecodedVideoFrameDimensions(CGSize(width: 1206, height: 2168))
    XCTAssertEqual(session.state, .reconfiguring(display: settledLandscape))
    XCTAssertTrue(session.isReconfiguring)

    // Matching landscape frame immediately exits reconfiguring -> streaming.
    session.notifyDecodedVideoFrameDimensions(CGSize(width: 2250, height: 1002))
    XCTAssertEqual(session.state, .streaming)
    XCTAssertFalse(session.isReconfiguring)
    XCTAssertEqual(session.reconfigurationTimeoutCount, 0)

    // Step 3: 600ms first-frame gate timeout fallback when no matching frame arrives.
    let backToPortrait = DisplaySize(width: 1206, height: 2168)
    session.requestDisplayModeReconfiguration(
      to: backToPortrait,
      reason: "viewWillTransition",
      coalesceWindow: .milliseconds(60),
      firstFrameTimeout: .milliseconds(220)
    )
    try await Task.sleep(for: .milliseconds(90))
    XCTAssertEqual(session.state, .reconfiguring(display: backToPortrait))
    try await Task.sleep(for: .milliseconds(300))

    XCTAssertEqual(session.state, .streaming)
    XCTAssertFalse(session.isReconfiguring)
    XCTAssertEqual(session.reconfigurationCommitCount, 2)
    XCTAssertEqual(session.reconfigurationTimeoutCount, 1)

    session.disconnect()
  }

  @MainActor
  func testHysteresisIgnoresOnePercentAndSubEightPixelJitter() async throws {
    let base = DisplaySize(width: 1206, height: 2168)
    // +1% delta (1218x2188: +12px = 0.995%, +20px = 0.922% -> both < 1.5%)
    let onePercentJitter = DisplaySize(width: 1218, height: 2188)
    XCTAssertFalse(ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: base, to: onePercentJitter))

    // < 8px delta even on smaller display (400x400 -> 406x400: +6px = 1.5%, but < 8px)
    XCTAssertFalse(
      ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(
        from: DisplaySize(width: 400, height: 400),
        to: DisplaySize(width: 406, height: 400)
      )
    )

    // Odd-pixel rounding equivalent (1207x2169 -> even 1206x2168)
    XCTAssertFalse(
      ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(
        from: base,
        to: DisplaySize(width: 1207, height: 2169)
      )
    )

    // >= 1.5% AND >= 8px on at least one axis triggers properly
    XCTAssertTrue(
      ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(
        from: base,
        to: DisplaySize(width: 1206, height: 2120)
      )
    )

    // End-to-end session check: 1% jitter & transient bounce-back within 250ms produce ZERO commits.
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilP0Hyst-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.p0hyst.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let conn = InMemoryReconfigConnection()
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      transport: InMemoryReconfigTransport(connection: conn)
    )

    session.connect(to: [HostEndpoint(host: "127.0.0.1", port: 5988)], viewportSize: base)
    for _ in 0..<30 where session.state != .streaming {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(session.state, .streaming)

    // 1% change is ignored completely
    session.requestDisplayModeReconfiguration(
      to: onePercentJitter,
      reason: "viewDidLayoutSubviews",
      coalesceWindow: .milliseconds(80)
    )
    try await Task.sleep(for: .milliseconds(120))
    XCTAssertEqual(session.reconfigurationCommitCount, 0)
    XCTAssertEqual(session.state, .streaming)

    // Transient big change that bounces back within 1% before 250ms expires is cancelled cleanly
    session.requestDisplayModeReconfiguration(
      to: DisplaySize(width: 1600, height: 2168),
      reason: "viewDidLayoutSubviews",
      coalesceWindow: .milliseconds(160)
    )
    try await Task.sleep(for: .milliseconds(50))
    session.requestDisplayModeReconfiguration(
      to: onePercentJitter,
      reason: "viewDidLayoutSubviews",
      coalesceWindow: .milliseconds(160)
    )
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertEqual(session.reconfigurationCommitCount, 0)
    XCTAssertEqual(session.committedDisplaySize, base)

    session.disconnect()
  }

  @MainActor
  func testCircuitBreakerSuppressesFourthLayoutCommitInFiveSecondsAndRecoversOnRotation() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilP0Breaker-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.p0breaker.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let conn = InMemoryReconfigConnection()
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      transport: InMemoryReconfigTransport(connection: conn)
    )

    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: 5988)],
      viewportSize: DisplaySize(width: 1206, height: 2168)
    )
    for _ in 0..<30 where session.state != .streaming {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(session.state, .streaming)

    let oscillatorySizes = [
      DisplaySize(width: 1206, height: 2040),
      DisplaySize(width: 1206, height: 2168),
      DisplaySize(width: 1206, height: 1960),
      DisplaySize(width: 1206, height: 2168), // 4th layout-driven change within 5s -> MUST BE SUPPRESSED
    ]

    for (idx, target) in oscillatorySizes.enumerated() {
      session.requestDisplayModeReconfiguration(
        to: target,
        reason: "viewDidLayoutSubviews",
        coalesceWindow: .milliseconds(50),
        firstFrameTimeout: .milliseconds(200),
        circuitBreakerWindow: .seconds(5),
        maxCommitsInWindow: 3
      )
      try await Task.sleep(for: .milliseconds(80))
      if idx < 3 {
        session.notifyDecodedVideoFrameDimensions(CGSize(width: target.width, height: target.height))
      }
    }

    // 4 layout changes within 5s -> strictly 3 commits, 1 suppressed, holding 3rd stable size (1206x1960)
    XCTAssertEqual(session.reconfigurationCommitCount, 3)
    XCTAssertEqual(session.reconfigurationSuppressedCount, 1)
    XCTAssertEqual(session.committedDisplaySize, DisplaySize(width: 1206, height: 1960))
    XCTAssertEqual(session.state, .streaming)

    // Genuine rotation (`viewWillTransition`) immediately recovers despite prior circuit breaker suppression
    let landscapeSize = DisplaySize(width: 2250, height: 1002)
    session.requestDisplayModeReconfiguration(
      to: landscapeSize,
      reason: "viewWillTransition",
      coalesceWindow: .milliseconds(50),
      firstFrameTimeout: .milliseconds(200),
      circuitBreakerWindow: .seconds(5),
      maxCommitsInWindow: 3
    )
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(session.reconfigurationCommitCount, 4)
    XCTAssertEqual(session.committedDisplaySize, landscapeSize)
    session.notifyDecodedVideoFrameDimensions(CGSize(width: 2250, height: 1002))
    XCTAssertEqual(session.state, .streaming)

    session.disconnect()
  }

  @MainActor
  func testEvenPixelRoundingAndSingleSourceNeverRecreateSwapchainUnnecessarily() {
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 402, height: 723))
    videoView.setInitialSwapchainDisplaySize(DisplaySize(width: 1206, height: 2168))
    XCTAssertEqual(videoView.swapchainGeneration, 0)
    XCTAssertEqual(videoView.activeSwapchainDisplaySize, DisplaySize(width: 1206, height: 2168))

    // Odd-pixel input 1207x2169 rounds down to even 1206x2168 BEFORE comparing -> zero swapchain rebuild!
    videoView.recreateSwapchain(targetDisplaySize: DisplaySize(width: 1207, height: 2169))
    XCTAssertEqual(videoView.swapchainGeneration, 0)

    // Exact same even dimensions -> zero swapchain rebuild!
    videoView.recreateSwapchain(targetDisplaySize: DisplaySize(width: 1206, height: 2168))
    XCTAssertEqual(videoView.swapchainGeneration, 0)

    // Distinct landscape even dimensions -> swapchain rebuilds exactly once!
    videoView.recreateSwapchain(targetDisplaySize: DisplaySize(width: 2251, height: 1003))
    XCTAssertEqual(videoView.swapchainGeneration, 1)
    XCTAssertEqual(videoView.activeSwapchainDisplaySize, DisplaySize(width: 2250, height: 1002))

    // Single source of truth: when autoReserveBottomDockHeight == true, mutating reservedBottomViewportHeight is ignored.
    let vc = SessionCanvasViewController()
    vc.autoReserveBottomDockHeight = true
    var callbackCount = 0
    vc.onViewportPixelSizeChanged = { _ in callbackCount += 1 }
    vc.reservedBottomViewportHeight = 88
    vc.reservedBottomViewportHeight = 24
    XCTAssertEqual(callbackCount, 0)
  }

  @MainActor
  func testResizeMaskThreeTierDegradationAndTouchAbsorptionWhileVisible() async throws {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
    let sampleIcon = renderer.image { ctx in
      UIColor.systemGreen.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    }

    let maskView = ViewportResizeMaskView(frame: CGRect(x: 0, y: 0, width: 402, height: 723))

    // Tier 1: 有图标 + 名字
    let iconAndName = ResizeMaskPresentationContent.resolve(appName: "微信", icon: sampleIcon)
    maskView.apply(content: iconAndName)
    XCTAssertFalse(maskView.iconSlotContainer.isHidden)
    XCTAssertFalse(maskView.iconImageView.isHidden)
    XCTAssertTrue(maskView.iconImageView.image === sampleIcon)
    XCTAssertTrue(maskView.placeholderBoxView.isHidden)
    XCTAssertFalse(maskView.appNameLabel.isHidden)
    XCTAssertEqual(maskView.appNameLabel.text, "微信")
    XCTAssertEqual(maskView.appNameLabel.font.pointSize, 17, accuracy: 0.01)
    XCTAssertEqual(maskView.statusLabel.text, "正在调整画面…")
    XCTAssertEqual(maskView.statusLabel.font.pointSize, 13, accuracy: 0.01)

    // Tier 2: 只有名字（无缓存图标 -> 圆角方块 + 首字母）
    let nameOnly = ResizeMaskPresentationContent.resolve(appName: "Safari", icon: nil)
    maskView.apply(content: nameOnly)
    XCTAssertFalse(maskView.iconSlotContainer.isHidden)
    XCTAssertTrue(maskView.iconImageView.isHidden)
    XCTAssertFalse(maskView.placeholderBoxView.isHidden)
    XCTAssertEqual(maskView.placeholderGlyphLabel.text, "S")
    XCTAssertFalse(maskView.appNameLabel.isHidden)
    XCTAssertEqual(maskView.appNameLabel.text, "Safari")
    XCTAssertEqual(maskView.statusLabel.text, "正在调整画面…")

    // Tier 3: 都没有（刚连上未拿到 activeAppPath -> 单行「正在调整画面…」且无按钮、不请求宿主）
    let statusOnly = ResizeMaskPresentationContent.resolve(appName: nil, icon: sampleIcon)
    maskView.apply(content: statusOnly)
    XCTAssertTrue(maskView.iconSlotContainer.isHidden)
    XCTAssertTrue(maskView.iconImageView.isHidden)
    XCTAssertTrue(maskView.placeholderBoxView.isHidden)
    XCTAssertTrue(maskView.appNameLabel.isHidden)
    XCTAssertEqual(maskView.statusLabel.text, "正在调整画面…")
    XCTAssertTrue(maskView.subviews.allSatisfy { !($0 is UIButton) })

    // Verify PinnaceSessionClient produces .statusOnly without sending any control request when activeAppPath is nil
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM56b-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m56b.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let iconCache = LauncherIconCache(cacheDirectory: tempDir.appendingPathComponent("Icons", isDirectory: true))
    let conn = InMemoryReconfigConnection()
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      transport: InMemoryReconfigTransport(connection: conn),
      iconCache: iconCache
    )
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { req in
      sentRequests.append(req)
    }

    session.connect(to: [HostEndpoint(host: "127.0.0.1", port: 5988)], viewportSize: DisplaySize(width: 1206, height: 2168))
    for _ in 0..<30 where session.state != .streaming {
      try await Task.sleep(for: .milliseconds(20))
    }
    sentRequests.removeAll()

    // No activeAppPath yet -> statusOnly & zero outbound host queries
    XCTAssertEqual(session.resizeMaskPresentationContent, ResizeMaskPresentationContent(state: .statusOnly))
    XCTAssertTrue(sentRequests.isEmpty)

    // Interaction blocking while mask is visible on SessionCanvasViewController
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    window.rootViewController = vc
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.isHidden = false
    vc.view.frame = window.bounds
    vc.view.layoutIfNeeded()

    var pointerCount = 0
    vc.onPointerEvent = { _, _, _ in pointerCount += 1 }

    vc.updateResizeMaskContent(iconAndName)
    vc.setReconfiguringMaskVisible(true)
    XCTAssertTrue(vc.viewportResizeMaskView.isUserInteractionEnabled)
    XCTAssertFalse(vc.viewportResizeMaskView.isHidden)
    XCTAssertTrue(vc.viewportResizeMaskView.activityIndicator.isAnimating)
    let hit = vc.view.hitTest(CGPoint(x: 200, y: 400), with: nil)
    XCTAssertTrue(hit === vc.viewportResizeMaskView)

    // Mid-rotation tap must be swallowed and NOT dispatched to remote screen
    vc.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: 200, y: 400))
    XCTAssertEqual(pointerCount, 0)

    // Once mask hides, interaction resumes immediately
    vc.setReconfiguringMaskVisible(false)
    XCTAssertFalse(vc.viewportResizeMaskView.isUserInteractionEnabled)
    vc.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: 200, y: 400))
    XCTAssertGreaterThan(pointerCount, 0)

    window.isHidden = true
    session.disconnect()
  }

  @MainActor
  func testBlocker1ResizeMaskAbsoluteWatchdogRestoresGesturesWhenCommitNeverReceivesHostReply() async throws {
    XCTAssertEqual(SessionCanvasViewController.absoluteMaskWatchdogSeconds, 1.5, accuracy: 0.001)

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    window.rootViewController = vc
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.isHidden = false
    vc.view.frame = window.bounds
    vc.view.layoutIfNeeded()

    var dispatchedTapCount = 0
    vc.onPointerEvent = { _, _, buttons in
      if buttons.contains(.left) {
        dispatchedTapCount += 1
      }
    }

    // Simulate a committed resize / reconfiguring mask where the host never sends a reply or matching frame
    vc.syncSessionReconfiguringMask(true)
    vc.prepareForCommittedDisplayMode(DisplaySize(width: 2214, height: 1146))
    XCTAssertTrue(vc.viewportResizeMaskView.isUserInteractionEnabled)
    XCTAssertFalse(vc.viewportResizeMaskView.isHidden)

    // While mask is up (< 1.5s), taps are absorbed
    vc.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: 180, y: 200))
    XCTAssertEqual(dispatchedTapCount, 0)

    // After the unconditional 1.5s watchdog expires (even without syncSessionReconfiguringMask(false) or host reply),
    // the mask MUST dismiss and canvas gesture interaction MUST recover!
    try await Task.sleep(for: .milliseconds(1650))
    XCTAssertFalse(vc.viewportResizeMaskView.isUserInteractionEnabled)

    vc.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: 180, y: 200))
    XCTAssertEqual(dispatchedTapCount, 1)

    window.isHidden = true
  }

  @MainActor
  func testMajor8ResizeMaskReadsMemoryCacheOnlyWithoutMainThreadDiskIOAndPrewarmsAsync() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilMajor8MaskCache-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let iconsRoot = tempDir.appendingPathComponent("Icons", isDirectory: true)
    let appPath = "/Applications/Safari.app"
    let hostKey = "host-major8"

    // Seed disk cache via a separate writer cache instance so the fresh reader cache has 0 in-memory entries (cold NSCache, warm disk)
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
    let pngData = renderer.pngData { ctx in
      UIColor.systemBlue.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    }
    do {
      let writerCache = LauncherIconCache(cacheDirectory: iconsRoot)
      writerCache.storePNG(pngData, forPath: appPath, hostKey: hostKey)
      try await Task.sleep(for: .milliseconds(120))
    }

    let coldMemoryCache = LauncherIconCache(cacheDirectory: iconsRoot)
    XCTAssertNil(coldMemoryCache.cachedImage(forPath: appPath, hostKey: hostKey))

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.major8.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      iconCache: coldMemoryCache
    )
    session.setStateForTesting(.streaming, activeHostKey: hostKey)
    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))
    session.handleControlResponseForTesting(.launcher(contents: LauncherContents(
      windows: [
        LauncherWindow(id: 42, pid: 900, title: "Apple", appName: "Safari", appPath: appPath, width: 1200, height: 800),
      ],
      dock: [],
      apps: [],
      notice: nil
    )))

    // Synchronous main-thread read on cold NSCache MUST return placeholder immediately (zero main-thread disk read)
    let immediateContent = session.resizeMaskPresentationContent
    XCTAssertEqual(immediateContent, .resolve(appName: "Safari", icon: nil))

    // Background diskQueue prewarm populates NSCache asynchronously so subsequent mask read hits memory
    for _ in 0..<25 where coldMemoryCache.cachedImage(forPath: appPath, hostKey: hostKey) == nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(coldMemoryCache.cachedImage(forPath: appPath, hostKey: hostKey))
    if case .iconAndName(_, let name) = session.resizeMaskPresentationContent.state {
      XCTAssertEqual(name, "Safari")
    } else {
      XCTFail("Expected prewarmed NSCache icon to resolve .iconAndName")
    }
  }

  @MainActor
  func testM513FrameEvidenceMaskRequiresTwoConsecutiveFramesStabilityWindowResetsOnSizeJumpAndWatchdogFallback() {
    let machine = MaskDismissalEvidenceMachine()
    let t0 = ContinuousClock.now
    let target = DisplaySize(width: 2214, height: 1142)

    // 1. Begin reconfiguration at t0
    machine.beginReconfiguration(target: target, settleWindowID: 101, now: t0)
    XCTAssertTrue(machine.isActive)

    // Feeding ONLY 1 matching frame at +180ms must NEVER dismiss (even after +400ms, until 1.5s watchdog)
    machine.noteDecodedFrame(width: 2214, height: 1142, now: t0 + .milliseconds(180))
    XCTAssertEqual(machine.consecutiveMatchingFrames, 1)
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(350)).dismissRecord)
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(600)).dismissRecord)

    // Second frame arriving >200ms after first (+420ms -> 240ms gap) resets streak to 1 instead of counting as 2 consecutive!
    machine.noteDecodedFrame(width: 2214, height: 1142, now: t0 + .milliseconds(420))
    XCTAssertEqual(machine.consecutiveMatchingFrames, 1)
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(560)).dismissRecord)

    // Consecutive frame within <=200ms (+500ms -> 80ms gap) reaches streak == 2 and arms 120ms stability window (due at +620ms)
    machine.noteDecodedFrame(width: 2214, height: 1142, now: t0 + .milliseconds(500))
    XCTAssertEqual(machine.consecutiveMatchingFrames, 2)
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(580)).dismissRecord)

    // Dimension jump at +580ms (e.g. display event 2250x1142) MUST reset stability timer and frame streak!
    machine.noteDisplayEvent(DisplaySize(width: 2250, height: 1142), now: t0 + .milliseconds(580))
    XCTAssertEqual(machine.consecutiveMatchingFrames, 0)
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(640)).dismissRecord)

    // Feed 2 consecutive frames of new target 2250x1142 (+650ms and +700ms) -> 120ms stability window dismisses at +820ms with reason=stable
    machine.noteDecodedFrame(width: 2250, height: 1142, now: t0 + .milliseconds(650))
    machine.noteDecodedFrame(width: 2250, height: 1142, now: t0 + .milliseconds(700))
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(810)).dismissRecord)
    let stableRecord = machine.pollDueActions(now: t0 + .milliseconds(820)).dismissRecord
    XCTAssertEqual(stableRecord?.reason, .stable)
    XCTAssertEqual(stableRecord?.elapsedMs, 820)
    XCTAssertFalse(machine.isActive)

    // 2. Minimum 300ms display duration: fast 2 frames at +20ms and +40ms (+120ms = 160ms < 300ms) must hold until +300ms
    machine.beginReconfiguration(target: target, settleWindowID: 102, now: t0)
    machine.noteDecodedFrame(width: 2214, height: 1142, now: t0 + .milliseconds(20))
    machine.noteDecodedFrame(width: 2214, height: 1142, now: t0 + .milliseconds(40))
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(200)).dismissRecord)
    let minDurRecord = machine.pollDueActions(now: t0 + .milliseconds(300)).dismissRecord
    XCTAssertEqual(minDurRecord?.reason, .stable)
    XCTAssertEqual(minDurRecord?.elapsedMs, 300)

    // 3. 1.5s absolute watchdog unconditionally dismisses even if 0 frames arrive
    machine.beginReconfiguration(target: target, settleWindowID: 103, now: t0)
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(1490)).dismissRecord)
    let watchdogRecord = machine.pollDueActions(now: t0 + .milliseconds(1500)).dismissRecord
    XCTAssertEqual(watchdogRecord?.reason, .watchdog)
    XCTAssertEqual(watchdogRecord?.frames, 0)
    XCTAssertEqual(watchdogRecord?.maskLogLine, "[mask] hide frames=0 dt=1500ms reason=watchdog")
  }

  @MainActor
  func testM513LaunchMaskActiveKeyframeRetriesAndFirstFramePlus100msDismissal() {
    let machine = MaskDismissalEvidenceMachine()
    let t0 = ContinuousClock.now

    // Launch starts at t0, host confirms (.launched) at +120ms
    machine.beginWindowLaunch(settleWindowID: 4242, hostConfirmed: false, now: t0)
    machine.markHostLaunchConfirmed(settleWindowID: 4242, now: t0 + .milliseconds(120))

    // No new frames for 400ms after +120ms -> active requestKeyframe at +520ms, +770ms, +1020ms (max 3 retries)
    XCTAssertFalse(machine.pollDueActions(now: t0 + .milliseconds(510)).requestKeyframe)
    XCTAssertTrue(machine.pollDueActions(now: t0 + .milliseconds(520)).requestKeyframe)
    XCTAssertEqual(machine.keyframeRetriesSent, 1)

    XCTAssertFalse(machine.pollDueActions(now: t0 + .milliseconds(760)).requestKeyframe)
    XCTAssertTrue(machine.pollDueActions(now: t0 + .milliseconds(770)).requestKeyframe)
    XCTAssertEqual(machine.keyframeRetriesSent, 2)

    XCTAssertTrue(machine.pollDueActions(now: t0 + .milliseconds(1020)).requestKeyframe)
    XCTAssertEqual(machine.keyframeRetriesSent, 3)

    // 4th interval (+1270ms) does NOT send another requestKeyframe (capped at 3)
    XCTAssertFalse(machine.pollDueActions(now: t0 + .milliseconds(1270)).requestKeyframe)

    // First new decoded frame arrives at +1100ms -> waits 100ms stability window -> dismisses at +1200ms with reason=firstFrame
    machine.noteDecodedFrame(width: 1206, height: 2168, now: t0 + .milliseconds(1100))
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(1190)).dismissRecord)
    let record = machine.pollDueActions(now: t0 + .milliseconds(1200)).dismissRecord
    XCTAssertEqual(record?.reason, .firstFrame)
    XCTAssertEqual(record?.frames, 1)
    XCTAssertEqual(record?.windowID, 4242)
  }

  @MainActor
  func testM513WindowSettledSubscribeOnceUnsubscribedOptOutAndMatchingIDPriorityDismissal() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM513Settled-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m513.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )

    // 1. Unsubscribed session (`optsInWindowSettled = false`): MUST NOT send subscribeWindowSettled and ignores windowSettled
    let connUnsub = InMemoryReconfigConnection()
    let sessionUnsub = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      transport: InMemoryReconfigTransport(connection: connUnsub)
    )
    sessionUnsub.optsInWindowSettled = false
    var unsubSent: [ControlRequest] = []
    sessionUnsub.onControlRequestSentForTesting = { unsubSent.append($0) }

    sessionUnsub.connect(to: [HostEndpoint(host: "127.0.0.1", port: 5988)], viewportSize: DisplaySize(width: 1206, height: 2168))
    for _ in 0..<30 where sessionUnsub.state != .streaming {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(sessionUnsub.hasSubscribedWindowSettled)
    XCTAssertEqual(sessionUnsub.windowSettledSubscribeCount, 0)
    XCTAssertFalse(unsubSent.contains(.subscribeWindowSettled))

    sessionUnsub.handleControlResponseForTesting(.windowSettled(id: 10, width: 1206, height: 2168))
    XCTAssertEqual(sessionUnsub.unsubscribedWindowSettledIgnoredCount, 1)
    XCTAssertTrue(sessionUnsub.receivedWindowSettledEvents.isEmpty)
    sessionUnsub.disconnect()

    // 2. Subscribed session (default): sends subscribeWindowSettled EXACTLY ONCE on sessionReady
    let connSub = InMemoryReconfigConnection()
    let sessionSub = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      transport: InMemoryReconfigTransport(connection: connSub)
    )
    var subSent: [ControlRequest] = []
    sessionSub.onControlRequestSentForTesting = { subSent.append($0) }

    sessionSub.connect(to: [HostEndpoint(host: "127.0.0.1", port: 5988)], viewportSize: DisplaySize(width: 1206, height: 2168))
    for _ in 0..<30 where sessionSub.state != .streaming {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(sessionSub.hasSubscribedWindowSettled)
    XCTAssertEqual(sessionSub.windowSettledSubscribeCount, 1)
    XCTAssertEqual(subSent.filter { $0 == .subscribeWindowSettled }.count, 1)

    // Subsequent controller / display responses must NEVER re-send subscribeWindowSettled
    sessionSub.handleControlResponseForTesting(.controller(.you, showsWindow: true))
    sessionSub.handleControlResponseForTesting(.display(DisplaySize(width: 1206, height: 2168)))
    XCTAssertEqual(subSent.filter { $0 == .subscribeWindowSettled }.count, 1)

    // 3. Matching vs non-matching windowSettled ID & ±2px physical pixel tolerance
    let machine = MaskDismissalEvidenceMachine()
    let t0 = ContinuousClock.now
    machine.beginWindowLaunch(settleWindowID: 777, hostConfirmed: true, now: t0)

    // Mismatched window ID (888 != 777) -> ignored!
    XCTAssertFalse(
      machine.noteHostWindowSettled(
        id: 888,
        width: 1206,
        height: 2168,
        currentDecodedSize: DisplaySize(width: 1206, height: 2168),
        now: t0 + .milliseconds(150)
      )
    )
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(350)).dismissRecord)

    // Out-of-tolerance size (height 2120 vs 2168 -> 48px diff > 2px) -> ignored!
    XCTAssertFalse(
      machine.noteHostWindowSettled(
        id: 777,
        width: 1206,
        height: 2120,
        currentDecodedSize: DisplaySize(width: 1206, height: 2168),
        now: t0 + .milliseconds(180)
      )
    )

    // Matching ID (777) + within ±2px tolerance (1206x2166 vs 1206x2168) at +200ms -> honors >=300ms min duration, dismisses at +300ms with reason=hostSettled!
    XCTAssertTrue(
      machine.noteHostWindowSettled(
        id: 777,
        width: 1206,
        height: 2166,
        currentDecodedSize: DisplaySize(width: 1206, height: 2168),
        now: t0 + .milliseconds(200)
      )
    )
    XCTAssertNil(machine.pollDueActions(now: t0 + .milliseconds(280)).dismissRecord)
    let settledRecord = machine.pollDueActions(now: t0 + .milliseconds(300)).dismissRecord
    XCTAssertEqual(settledRecord?.reason, .hostSettled)
    XCTAssertEqual(settledRecord?.windowID, 777)
    XCTAssertEqual(settledRecord?.settleLogLine, "[settle] hide id=777 frames=0 dt=300ms reason=hostSettled")

    sessionSub.disconnect()
  }

  @MainActor
  func testDrawerOpenDragAndCloseNeverTriggersResizeReconfigurationOrMaskInPortraitAndLandscape() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilDrawerNoResizeMask-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.drawermask.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.setStateForTesting(.streaming, activeHostKey: "host-drawer-mask")
    session.handleControlResponseForTesting(.display(DisplaySize(width: 1206, height: 2168)))

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    defer {
      window.rootViewController = nil
      window.isHidden = true
    }

    let vc = SessionCanvasViewController()
    vc.enforceLandscapeSideSafeArea = true
    vc.autoReserveBottomDockHeight = true
    vc.shouldAutoMatchViewportSize = true
    var requestedViewportResizes: [(DisplaySize, String)] = []
    vc.onViewportPixelSizeChangedWithReason = { pixelSize, reason in
      requestedViewportResizes.append((pixelSize, reason))
      session.requestDisplayModeReconfiguration(to: pixelSize, reason: reason)
    }

    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.rootViewController = vc
    window.isHidden = false
    vc.view.frame = window.bounds
    vc.view.layoutIfNeeded()
    vc.setReconfiguringMaskVisible(false)
    requestedViewportResizes.removeAll()

    // 1. Portrait repeated drawer open / drag / detent switch / close (including transient safeArea jitter while drawer is open/closing)
    for _ in 0..<3 {
      vc.isDrawerPresented = true
      vc.applyViewport(reason: "viewDidLayoutSubviews")
      vc.applyViewport(reason: "viewSafeAreaInsetsDidChange")
      // Even a transient safe-area perturbation during drawer drag must NEVER flash "正在调整画面…" or commit reconfiguration
      vc.additionalSafeAreaInsets = UIEdgeInsets(top: 12, left: 0, bottom: 20, right: 0)
      vc.applyViewport(reason: "viewDidLayoutSubviews")
      vc.additionalSafeAreaInsets = .zero
      vc.isDrawerPresented = false
      vc.applyViewport(reason: "viewDidLayoutSubviews")

      XCTAssertEqual(session.reconfigurationCommitCount, 0)
      XCTAssertFalse(session.isTransitionMaskVisible)
      XCTAssertFalse(session.isReconfiguring)
      XCTAssertFalse(vc.isReconfiguringMaskPresented)
      XCTAssertTrue(requestedViewportResizes.isEmpty)
    }

    // 2. Fixed manual preset (shouldAutoMatchViewportSize == false): prepareForCommittedDisplayMode must NEVER corrupt
    // physical viewport tracking or flash the resize mask on subsequent drawer layout passes.
    vc.shouldAutoMatchViewportSize = false
    vc.prepareForCommittedDisplayMode(DisplaySize(width: 1440, height: 900))
    vc.applyViewport(reason: "viewDidLayoutSubviews")
    XCTAssertEqual(session.reconfigurationCommitCount, 0)
    XCTAssertFalse(session.isTransitionMaskVisible)
    XCTAssertFalse(session.isReconfiguring)
    XCTAssertFalse(vc.isReconfiguringMaskPresented)
    XCTAssertTrue(requestedViewportResizes.isEmpty)

    // 3. Landscape repeated drawer open / drag / close in .matchScreen mode
    vc.shouldAutoMatchViewportSize = true
    window.bounds = CGRect(x: 0, y: 0, width: 874, height: 402)
    vc.view.frame = window.bounds
    vc.applyViewport(reason: "viewWillTransition")
    // Clear the authoritative rotation hold before testing drawer cycles in landscape
    vc.setReconfiguringMaskVisible(false)
    requestedViewportResizes.removeAll()
    session.handleControlResponseForTesting(.display(vc.lastAppliedViewportPixelSize ?? DisplaySize(width: 2238, height: 1146)))

    for _ in 0..<3 {
      vc.isDrawerPresented = true
      vc.applyViewport(reason: "viewDidLayoutSubviews")
      vc.applyViewport(reason: "viewSafeAreaInsetsDidChange")
      vc.isDrawerPresented = false
      vc.applyViewport(reason: "viewDidLayoutSubviews")

      XCTAssertEqual(session.reconfigurationCommitCount, 0)
      XCTAssertFalse(session.isTransitionMaskVisible)
      XCTAssertFalse(session.isReconfiguring)
      XCTAssertFalse(vc.isReconfiguringMaskPresented)
      XCTAssertTrue(requestedViewportResizes.isEmpty)
    }

    // 4. Genuine authoritative rotation while drawer is open STILL triggers viewport reconfiguration cleanly
    vc.isDrawerPresented = true
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.view.frame = window.bounds
    vc.applyViewport(reason: "viewWillTransition")
    XCTAssertTrue(vc.isReconfiguringMaskPresented, "Genuine rotation must still present resize mask cleanly")
    XCTAssertEqual(requestedViewportResizes.count, 1)
    vc.setReconfiguringMaskVisible(false)
  }
}
