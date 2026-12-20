import AVFoundation
import Foundation
import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

// MARK: - Local Deterministic Test Doubles

private final class MockTLAProtocolConnection: PinnaceConnectionProtocol, @unchecked Sendable {
  private let lock = NSLock()
  private let _carrier: TransportCarrier
  private let _rttMs: UInt32
  private let _peerKey: String
  private let _peerIp: String
  private let _pathKind: TransportPathKind
  private var inboundQueue: [TransportFrame]
  private var recvWaiters: [CheckedContinuation<TransportFrame, Error>] = []
  private var _sentFrames: [TransportFrame] = []
  private var _closed = false
  private var _sendError: Error?

  var isClosed: Bool { lock.withLock { _closed } }
  var sentFrames: [TransportFrame] { lock.withLock { _sentFrames } }

  init(
    carrier: TransportCarrier = .quic,
    rttMs: UInt32 = 12,
    peerKey: String,
    peerIp: String = "192.168.1.50",
    pathKind: TransportPathKind = .lan,
    initialFrames: [TransportFrame] = []
  ) {
    self._carrier = carrier
    self._rttMs = rttMs
    self._peerKey = peerKey
    self._peerIp = peerIp
    self._pathKind = pathKind
    self.inboundQueue = initialFrames
  }

  func carrier() -> TransportCarrier { _carrier }
  func rttMs() -> UInt32 { _rttMs }
  func peerKey() -> String { _peerKey }
  func peerIp() -> String { _peerIp }
  func pathKind() -> TransportPathKind { _pathKind }

  func setSendError(_ error: Error?) {
    lock.withLock { _sendError = error }
  }

  func pushInbound(_ frame: TransportFrame) {
    let waiter: CheckedContinuation<TransportFrame, Error>? = lock.withLock {
      guard !_closed else { return nil }
      if !recvWaiters.isEmpty {
        return recvWaiters.removeFirst()
      }
      inboundQueue.append(frame)
      return nil
    }
    waiter?.resume(returning: frame)
  }

  func failRecv(with error: Error) {
    let waiters: [CheckedContinuation<TransportFrame, Error>] = lock.withLock {
      _closed = true
      let pending = recvWaiters
      recvWaiters.removeAll()
      return pending
    }
    for waiter in waiters {
      waiter.resume(throwing: error)
    }
  }

  func send(frame: TransportFrame) async throws {
    let errorToThrow: Error? = lock.withLock {
      if _closed { return TransportError.closed }
      if let _sendError { return _sendError }
      _sentFrames.append(frame)
      return nil
    }
    if let errorToThrow {
      throw errorToThrow
    }
  }

  func recv() async throws -> TransportFrame {
    try await withCheckedThrowingContinuation { continuation in
      lock.lock()
      if !inboundQueue.isEmpty {
        let next = inboundQueue.removeFirst()
        lock.unlock()
        continuation.resume(returning: next)
        return
      }
      if _closed {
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
    let waiters: [CheckedContinuation<TransportFrame, Error>] = lock.withLock {
      guard !_closed else { return [] }
      _closed = true
      let pending = recvWaiters
      recvWaiters.removeAll()
      return pending
    }
    for waiter in waiters {
      waiter.resume(throwing: TransportError.closed)
    }
  }
}

private final class MockTLATransport: PinnaceTransportProtocol, @unchecked Sendable {
  private let lock = NSLock()
  private var steps: [@Sendable () async throws -> any PinnaceConnectionProtocol] = []
  private var _connectCalls = 0

  var connectCalls: Int { lock.withLock { _connectCalls } }

  func enqueueStep(_ step: @escaping @Sendable () async throws -> any PinnaceConnectionProtocol) {
    lock.withLock {
      steps.append(step)
    }
  }

  func connect(
    identity: TransportIdentity,
    host: String,
    port: UInt16,
    hostKey: String?
  ) async throws -> any PinnaceConnectionProtocol {
    let step: (@Sendable () async throws -> any PinnaceConnectionProtocol)? = lock.withLock {
      _connectCalls += 1
      return steps.isEmpty ? nil : steps.removeFirst()
    }
    guard let step else {
      throw TransportError.unreachable
    }
    return try await step()
  }
}

private final class MockTLAPullRenderer: PullAudioRendering, @unchecked Sendable {
  var isRunning = false
  var volume: Float = 1
  var onConfigurationChange: (() -> Void)?
  var attachedBuffer: AdaptiveAudioJitterBuffer?
  var startCount = 0
  var stopCount = 0

  func attachJitterBuffer(_ jitterBuffer: AdaptiveAudioJitterBuffer) {
    attachedBuffer = jitterBuffer
  }

  func start(sampleRate: Double, channels: AVAudioChannelCount) throws {
    startCount += 1
    isRunning = true
  }

  func stop() {
    stopCount += 1
    isRunning = false
  }

  func schedule(_ buffer: AVAudioPCMBuffer) {}
}

private final class MockTLAAudioSession: AudioSessionManaging, @unchecked Sendable {
  var isActive = false
  var activateCount = 0
  var deactivateCount = 0
  var onInterruption: ((AudioSessionInterruptionEvent) -> Void)?
  var onRouteChange: (() -> Void)?

  func activateForPlayback() throws {
    activateCount += 1
    isActive = true
  }

  func deactivate() throws {
    deactivateCount += 1
    isActive = false
  }
}

@MainActor
private final class MockTLAPiPController: PictureInPictureControlling {
  var isSupported = true
  var isPossible = true
  var isActive = false
  var isStopping = false
  var isSystemActive: Bool { isActive }
  var isTransitioningOutOfPiP: Bool { isStopping }
  var isPlaybackPaused = false
  var isAutoStartEnabled = true

  var onWillStart: (() -> Void)?
  var onBegan: (() -> Void)?
  var onWillStop: (() -> Void)?
  var onEnded: ((Bool) -> Void)?
  var onDidStop: (() -> Void)?
  var onPossibleChanged: ((Bool) -> Void)?
  var onPlaybackPausedChanged: ((Bool) -> Void)?
  var onFailedToStart: ((String) -> Void)?

  func start() -> Bool { true }
  func stop() {
    if isActive { isStopping = true }
  }
  func invalidatePlaybackState() {}

  func simulateBegan() {
    isActive = true
    isStopping = false
    onBegan?()
  }

  func simulateEnded(restored: Bool) {
    isActive = false
    isStopping = true
    onEnded?(restored)
  }
}

private final class TLAAudioDeliveryRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var _packets: [Data] = []
  var packets: [Data] { lock.withLock { _packets } }

  func append(_ data: Data) {
    lock.withLock { _packets.append(data) }
  }
}

// MARK: - TLA+ / TLC Formal Verification Regression Suite (SM1 + SM2)

@MainActor
final class TLAFormalVerificationRegressionTests: XCTestCase {
  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilTLARegression-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    super.tearDown()
  }

  private func makeClient(
    transport: any PinnaceTransportProtocol = CoreTransport()
  ) throws -> PinnaceSessionClient {
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.tla.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let files = FileTransferService(
      stagingDirectory: tempDir.appendingPathComponent("staging", isDirectory: true),
      downloadsDirectory: tempDir.appendingPathComponent("downloads", isDirectory: true)
    )
    return PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      transport: transport,
      observeClipboardLifecycleNotifications: false,
      fileTransferService: files
    )
  }

  private func seedStreamingFullDesktopSession(_ session: PinnaceSessionClient) {
    session.handleControlResponseForTesting(.hello(host: HostInfo(
      computerName: "TLA Host",
      platform: .macos,
      features: HostFeature.baselineV1 + [.fullDesktop],
      controller: nil,
      locked: nil
    )))
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1178, height: 2556), videoCodec: .hevc, audioCodec: .aacELD)
    )
    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))
  }

  private func makeAdmissionFrames(
    hostKey: String,
    computerName: String = "TLA Mac",
    features: [HostFeature] = HostFeature.baselineV1,
    extensionBottle: String? = nil,
    includeSessionReady: Bool = true
  ) throws -> [TransportFrame] {
    let hello = ControlResponse.hello(host: HostInfo(
      computerName: computerName,
      platform: .macos,
      features: features,
      controller: nil,
      locked: nil
    ))
    var frames: [TransportFrame] = [
      TransportFrame(channel: .bottle, payload: Data("BN · TLA Mock".utf8)),
      TransportFrame(channel: .control, payload: try RelayFrame.controlPayload(hello)),
    ]
    if let extensionBottle {
      frames.append(TransportFrame(channel: .bottle, payload: Data(extensionBottle.utf8)))
    }
    if includeSessionReady {
      let ready = ControlResponse.sessionReady(
        display: DisplaySize(width: 1280, height: 800),
        videoCodec: .hevc,
        audioCodec: .aacELD
      )
      frames.append(TransportFrame(channel: .control, payload: try RelayFrame.controlPayload(ready)))
    }
    return frames
  }

  private func makePCM16Packet(
    frames: Int,
    generation: UInt8,
    sequence: UInt32,
    flags: AudioPacketFlags = [],
    amplitude: Int16 = 12_000
  ) -> AudioPacket {
    var payload = Data(count: frames * 2 * MemoryLayout<Int16>.size)
    payload.withUnsafeMutableBytes { raw in
      for frame in 0..<frames {
        let sample = Int16(Double(amplitude) * sin(2.0 * .pi * Double(frame) / 48.0)).littleEndian
        withUnsafeBytes(of: sample) { bytes in
          raw[frame * 4] = bytes[0]
          raw[frame * 4 + 1] = bytes[1]
          raw[frame * 4 + 2] = bytes[0]
          raw[frame * 4 + 3] = bytes[1]
        }
      }
    }
    return AudioPacket(
      flags: flags,
      codec: .pcmInt16LE,
      generation: generation,
      channels: 2,
      sampleFrames: UInt16(frames),
      sequence: sequence,
      sentAtUs: 1_000_000 + UInt64(sequence) * 20_000,
      captureDelayUs: 2_000,
      payload: payload
    )
  }

  private func pullPlanar(_ buffer: AdaptiveAudioJitterBuffer, frameCount: Int) -> Bool {
    var left = [Float](repeating: 0, count: frameCount)
    var right = [Float](repeating: 0, count: frameCount)
    var isSilence = true
    let ablSize = MemoryLayout<AudioBufferList>.size + MemoryLayout<AudioBuffer>.size
    let rawABL = UnsafeMutableRawPointer.allocate(
      byteCount: ablSize,
      alignment: MemoryLayout<AudioBufferList>.alignment
    )
    defer { rawABL.deallocate() }
    let ablPtr = rawABL.assumingMemoryBound(to: AudioBufferList.self)
    ablPtr.pointee.mNumberBuffers = 2
    let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
    left.withUnsafeMutableBytes { leftRaw in
      right.withUnsafeMutableBytes { rightRaw in
        buffers[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(leftRaw.count), mData: leftRaw.baseAddress)
        buffers[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rightRaw.count), mData: rightRaw.baseAddress)
        isSilence = buffer.render(into: ablPtr, frameCount: frameCount)
      }
    }
    return isSilence
  }

  private func waitUntil(
    timeoutSeconds: TimeInterval = 3.0,
    condition: @MainActor () -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  // MARK: - SM1 Bug A1

  func testBugA1_StaleDesktopModeReplyDoesNotClobberPendingIntent() throws {
    let session = try makeClient()
    var sentModes: [DesktopMode] = []
    session.onControlRequestSentForTesting = { req in
      if case .setDesktopMode(let mode, _) = req {
        sentModes.append(mode)
      }
    }
    seedStreamingFullDesktopSession(session)

    let fhd = DisplaySize(width: 1920, height: 1080)
    let phone = DisplaySize(width: 1178, height: 2556)

    // Direction 1 (SM1_DesktopMode_BugA1): Plug external -> switch to built-in -> late dmFull arrives -> resume external.
    XCTAssertTrue(session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: true, targetDisplaySize: fhd))
    XCTAssertTrue(session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: false, targetDisplaySize: phone))
    XCTAssertEqual(sentModes, [.fullDesktop, .singleApp])

    // Late .desktopMode(.fullDesktop) from Req1 must NOT overwrite lastRequestedDesktopMode back to .fullDesktop.
    session.handleControlResponseForTesting(.desktopMode(mode: .fullDesktop, display: fhd))
    XCTAssertEqual(session.activeDesktopMode, .fullDesktop)

    XCTAssertTrue(
      session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: true, targetDisplaySize: fhd),
      "Resuming external display must send .fullDesktop even after a stale .fullDesktop reply"
    )
    XCTAssertEqual(sentModes, [.fullDesktop, .singleApp, .fullDesktop])

    // Direction 2: Late .desktopMode(.singleApp) after requesting .fullDesktop must NOT suppress unplug .singleApp.
    session.handleControlResponseForTesting(.desktopMode(mode: .singleApp, display: phone))
    XCTAssertTrue(
      session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: false, targetDisplaySize: phone),
      "Unplugging must still emit .singleApp even after a stale .singleApp reply"
    )
    XCTAssertEqual(sentModes, [.fullDesktop, .singleApp, .fullDesktop, .singleApp])
  }

  // MARK: - SM1 Bug A2

  func testBugA2_UnsolicitedFullDesktopOnReconnectRestoresSingleAppOnBuiltInDisplay() throws {
    let session = try makeClient()
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }
    seedStreamingFullDesktopSession(session)

    let fhd = DisplaySize(width: 1920, height: 1080)
    let phone = DisplaySize(width: 1178, height: 2556)

    // Immediately after sessionReady (lastRequestedDesktopMode == nil) while on built-in display,
    // no setDesktopMode has been sent yet.
    XCTAssertFalse(session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: false, targetDisplaySize: phone))
    XCTAssertTrue(sentRequests.filter { if case .setDesktopMode = $0 { return true }; return false }.isEmpty)

    // Host inherited fullDesktop from half-open prior session and broadcasts .desktopMode(.fullDesktop).
    // SessionContainerView's .onChange(of: session.activeDesktopMode) calls syncExternalDisplayDesktopModeIfNeeded().
    session.handleControlResponseForTesting(.desktopMode(mode: .fullDesktop, display: fhd))
    XCTAssertEqual(session.activeDesktopMode, .fullDesktop)
    XCTAssertTrue(
      session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: false, targetDisplaySize: phone),
      "Built-in display must reconcile unsolicited Host fullDesktop back to singleApp"
    )
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .singleApp, display: phone))

    // Conversely, when outputting to external display and already aligned on fullDesktop, no duplicate request is sent.
    let sessionExt = try makeClient()
    var extModes: [DesktopMode] = []
    sessionExt.onControlRequestSentForTesting = { req in
      if case .setDesktopMode(let mode, _) = req { extModes.append(mode) }
    }
    seedStreamingFullDesktopSession(sessionExt)
    XCTAssertTrue(sessionExt.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: true, targetDisplaySize: fhd))
    sessionExt.handleControlResponseForTesting(.desktopMode(mode: .fullDesktop, display: fhd))
    XCTAssertFalse(sessionExt.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: true, targetDisplaySize: fhd))
    XCTAssertEqual(extModes, [.fullDesktop])
  }

  // MARK: - SM1 Bug A5 & SM2 Bug 1a

  func testBugA5_1a_StaleSenderOnErrorDoesNotTearDownReconnectedWinner() async throws {
    let transport = MockTLATransport()
    let session = try makeClient(transport: transport)
    let hostKey = "host-key-bug1a"

    let conn1 = MockTLAProtocolConnection(
      peerKey: hostKey,
      initialFrames: try makeAdmissionFrames(hostKey: hostKey)
    )
    let conn2 = MockTLAProtocolConnection(
      peerKey: hostKey,
      initialFrames: try makeAdmissionFrames(hostKey: hostKey)
    )
    transport.enqueueStep { conn1 }
    transport.enqueueStep { conn2 }

    session.connect(
      to: [HostEndpoint(host: "192.168.1.50", port: 9999)],
      expectedHostKey: hostKey,
      viewportSize: DisplaySize(width: 1280, height: 800)
    )

    let firstStreaming = await waitUntil { session.state == .streaming }
    XCTAssertTrue(firstStreaming)
    let staleTransportEpoch = session.currentTransportEpochForTesting

    // Conn1 drops -> enters .reconnecting (reuses sessionEpoch, increments transportEpoch).
    conn1.failRecv(with: TransportError.dead("conn1 drop"))
    let enteredReconnecting = await waitUntil {
      if case .reconnecting = session.state { return true }
      return false
    }
    XCTAssertTrue(enteredReconnecting)
    let epochAfterDrop = session.currentSessionEpochForTesting
    XCTAssertGreaterThan(session.currentTransportEpochForTesting, staleTransportEpoch)

    // Reconnect wins with conn2 -> streaming.
    session.triggerImmediateRecoveryProbe()
    let reconnected = await waitUntil {
      session.state == .streaming && session.activeConnectionForTesting === conn2
    }
    XCTAssertTrue(reconnected)
    XCTAssertEqual(session.currentSessionEpochForTesting, epochAfterDrop, "auto-reconnect shares sessionEpoch")
    XCTAssertGreaterThan(session.currentTransportEpochForTesting, staleTransportEpoch)

    // Delayed conn1 sender onError arrives with stale transportEpoch snapshot -> MUST be ignored!
    session.triggerHandleTransportEndedForTesting(
      error: TransportError.dead("stale conn1 write failure"),
      epoch: epochAfterDrop,
      transportEpoch: staleTransportEpoch
    )

    XCTAssertEqual(session.state, .streaming)
    XCTAssertTrue(session.activeConnectionForTesting === conn2)
    XCTAssertFalse(conn2.isClosed)
    session.disconnect()
  }

  // MARK: - SM1 Bug A5 & SM2 Bug 1b

  func testBugA5_1b_DelayedSenderDetachCannotLobotomizeReconnectedSender() async throws {
    // Part 1: Direct OrderedFrameSender verification matching SM1 Bug A5 / SM2 Bug 1b trace.
    let sender = OrderedFrameSender()
    let conn1 = MockTLAProtocolConnection(peerKey: "k1")
    let conn2 = MockTLAProtocolConnection(peerKey: "k2")

    XCTAssertTrue(sender.attach(connection: conn1, epoch: 1) { _ in })
    XCTAssertTrue(sender.attach(connection: conn2, epoch: 2) { _ in })

    // Delayed detach(maxEpoch: 1) from conn1 teardown must NOT detach conn2 (attachedEpoch == 2 > 1).
    sender.detach(maxEpoch: 1)
    let testPayload = try RelayFrame.controlPayload(ControlRequest.requestKeyframe)
    sender.enqueue(TransportFrame(channel: .control, payload: testPayload))

    let delivered = await waitUntil { !conn2.sentFrames.isEmpty }
    XCTAssertTrue(delivered, "Delayed detach(maxEpoch: 1) must not kill epoch 2 sender")
    XCTAssertFalse(conn2.isClosed)
    sender.detach(maxEpoch: 2)

    // Part 2: End-to-end PinnaceSessionClient reconnect + verify subsequent control frame reaches conn2.
    let transport = MockTLATransport()
    let session = try makeClient(transport: transport)
    let hostKey = "host-key-bug1b"
    let firstConn = MockTLAProtocolConnection(
      peerKey: hostKey,
      initialFrames: try makeAdmissionFrames(hostKey: hostKey)
    )
    let secondConn = MockTLAProtocolConnection(
      peerKey: hostKey,
      initialFrames: try makeAdmissionFrames(hostKey: hostKey)
    )
    transport.enqueueStep { firstConn }
    transport.enqueueStep { secondConn }

    session.connect(
      to: [HostEndpoint(host: "192.168.1.50", port: 9999)],
      expectedHostKey: hostKey,
      viewportSize: DisplaySize(width: 1280, height: 800)
    )
    let reachedFirstStreaming = await waitUntil { session.state == .streaming }
    XCTAssertTrue(reachedFirstStreaming)

    firstConn.failRecv(with: TransportError.closed)
    let enteredReconnecting = await waitUntil {
      if case .reconnecting = session.state { return true }
      return false
    }
    XCTAssertTrue(enteredReconnecting)

    session.triggerImmediateRecoveryProbe()
    let reachedSecondStreaming = await waitUntil {
      session.state == .streaming && session.activeConnectionForTesting === secondConn
    }
    XCTAssertTrue(reachedSecondStreaming)

    let priorFrameCount = secondConn.sentFrames.count
    session.requestKeyframe()
    let sentAfterReconnect = await waitUntil { secondConn.sentFrames.count > priorFrameCount }
    XCTAssertTrue(sentAfterReconnect, "Controls after reconnect must still be delivered on the new connection")
    session.disconnect()
  }

  // MARK: - SM2 Bug 8

  func testBug8_OutOfOrderStaleSenderAttachDoesNotClobberNewerConnectionSender() async throws {
    let sender = OrderedFrameSender()
    let connOld = MockTLAProtocolConnection(peerKey: "old")
    let connNew = MockTLAProtocolConnection(peerKey: "new")

    // Newer connection (epoch 2) attaches first.
    XCTAssertTrue(sender.attach(connection: connNew, epoch: 2) { _ in })

    // Out-of-order stale connection (epoch 1) tries to attach late -> rejected atomically without detaching connNew.
    XCTAssertFalse(sender.attach(connection: connOld, epoch: 1) { _ in })

    // Verify connNew's sender stays alive and attachedEpoch was NOT downgraded to 1.
    sender.detach(maxEpoch: 1)
    let payload = try RelayFrame.controlPayload(ControlRequest.requestKeyframe)
    sender.enqueue(TransportFrame(channel: .control, payload: payload))

    let reachedNew = await waitUntil { !connNew.sentFrames.isEmpty }
    XCTAssertTrue(reachedNew, "Stale attach must leave newer connection's sender alive")
    XCTAssertTrue(connOld.sentFrames.isEmpty)

    // After detach(maxEpoch: 2), a stale attach with epoch <= 2 is also rejected.
    sender.detach(maxEpoch: 2)
    XCTAssertFalse(sender.attach(connection: connOld, epoch: 2) { _ in })
  }

  // MARK: - SM1 Bug B1

  func testBugB1_BindSessionReplacesCanvasWithoutLeakingPreviousViewsOnExternalHost() {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()

    let c1 = SessionCanvasViewController()
    c1.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    c1.loadViewIfNeeded()

    let c2 = SessionCanvasViewController()
    c2.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    c2.loadViewIfNeeded()

    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 2560, height: 1440)
    )

    coordinator.bindSession(canvas: c1, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)
    XCTAssertTrue(c1.isVideoRoutedToExternalDisplay)
    XCTAssertTrue(c1.videoView.superview === rootVC.videoHostView)
    XCTAssertTrue(c1.macCursorOverlayViewForTesting.superview === rootVC.videoHostView)

    // SwiftUI creates c2 and invokes bindSession(c2) BEFORE dismantling c1.
    coordinator.bindSession(canvas: c2, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)

    // c1 must already be restored back to its built-in container, never orphaned on rootVC.
    XCTAssertFalse(c1.isVideoRoutedToExternalDisplay)
    XCTAssertTrue(c1.videoView.superview === c1.videoContainerView)
    XCTAssertTrue(c1.macCursorOverlayViewForTesting.superview === c1.view)

    // c2 is cleanly mounted on external host.
    XCTAssertTrue(c2.isVideoRoutedToExternalDisplay)
    XCTAssertTrue(c2.videoView.superview === rootVC.videoHostView)
    XCTAssertTrue(c2.macCursorOverlayViewForTesting.superview === rootVC.videoHostView)
    XCTAssertEqual(rootVC.videoHostView.subviews.count, 2)

    // Late dismantleUIViewController(c1) -> detachSession(c1) must NOT disrupt c2 or leave orphans.
    coordinator.detachSession(canvas: c1)
    XCTAssertTrue(c2.isVideoRoutedToExternalDisplay)
    XCTAssertTrue(c2.videoView.superview === rootVC.videoHostView)
    XCTAssertEqual(rootVC.videoHostView.subviews.count, 2)
  }

  // MARK: - SM1 Bug B2

  func testBugB2_BindSessionWithStreamingAndUnlockedFalseReclaimsExternalVideo() {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()

    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 1920, height: 1080)
    )
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFit)
    XCTAssertTrue(coordinator.isOutputtingToExternalDisplay)
    XCTAssertTrue(canvas.videoView.superview === rootVC.videoHostView)

    // SessionContainerView calls bindSession(..., isStreamingAndUnlocked: false) on Mac lock or .reconnecting.
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: false, builtInScaleMode: .aspectFit)

    XCTAssertFalse(coordinator.isOutputtingToExternalDisplay)
    XCTAssertFalse(canvas.isVideoRoutedToExternalDisplay)
    XCTAssertTrue(canvas.videoView.superview === canvas.videoContainerView)
    XCTAssertTrue(rootVC.videoHostView.isHidden)
    XCTAssertEqual(rootVC.standbyTitleText, "Veil")
  }

  // MARK: - SM1 Bug C1a & C1b

  func testBugC1a_ReplacingPiPControllerClearsRestoringFlagAndSyncsBackgroundSuspension() throws {
    let session = try makeClient()
    let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let audio = AudioSessionController(session: MockTLAAudioSession())
    let player = SessionAudioPlayer(renderer: MockTLAPullRenderer())
    let pip = MockTLAPiPController()
    let coordinator = SessionLifecycleCoordinator(
      session: session,
      videoView: video,
      audioSession: audio,
      player: player,
      pictureInPicture: pip
    )
    coordinator.start()
    defer { coordinator.teardown() }

    session.setStateForTesting(.streaming, activeHostKey: "mac-c1a")
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    pip.simulateBegan()
    pip.simulateEnded(restored: true)
    XCTAssertTrue(coordinator.machine.state.isPiPRestoring)
    XCTAssertFalse(video.isPlaybackSuspended)

    // Replace PiP controller while still backgrounded (e.g. external display swapchain rebuild).
    let replacement = MockTLAPiPController()
    coordinator.replacePictureInPictureController(replacement)

    XCTAssertFalse(coordinator.machine.state.isPiPRestoring)
    XCTAssertFalse(coordinator.machine.state.isPiPActive)
    XCTAssertTrue(coordinator.machine.state.isVideoSuspended)
    XCTAssertTrue(video.isPlaybackSuspended)
  }

  func testBugC1b_PrepareForWindowSceneTransferPreservesBackgroundSuspension() {
    let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    video.setPlaybackSuspended(true)
    XCTAssertTrue(video.isPlaybackSuspended)

    video.prepareForWindowSceneTransfer(
      targetDisplaySize: DisplaySize(width: 1920, height: 1080),
      updateActiveSwapchainSize: true,
      requestKeyframe: true
    )
    video.refreshExternalDisplaySurfaceLayoutIfNeeded(requestKeyframeIfNoFrames: true)

    XCTAssertTrue(video.isPlaybackSuspended, "Window scene transfer in background must NOT clear background suspension")

    // When NOT background-suspended, transfer keeps pipeline active.
    video.setPlaybackSuspended(false)
    video.prepareForWindowSceneTransfer(
      targetDisplaySize: DisplaySize(width: 1920, height: 1080),
      updateActiveSwapchainSize: true,
      requestKeyframe: true
    )
    XCTAssertFalse(video.isPlaybackSuspended)
  }

  // MARK: - SM1 Bug C2 & SM2 Bug 2

  func testBugC2_2_ResumeAfterBackgroundPlusImmediateProbeLeavesSingleActiveConnection() async throws {
    let transport = MockTLATransport()
    let session = try makeClient(transport: transport)
    let hostKey = "host-key-c2"

    let conn1 = MockTLAProtocolConnection(
      peerKey: hostKey,
      initialFrames: try makeAdmissionFrames(hostKey: hostKey)
    )
    let conn2 = MockTLAProtocolConnection(
      peerKey: hostKey,
      initialFrames: try makeAdmissionFrames(hostKey: hostKey)
    )
    let conn3 = MockTLAProtocolConnection(
      peerKey: hostKey,
      initialFrames: try makeAdmissionFrames(hostKey: hostKey)
    )

    let audioRecorder = TLAAudioDeliveryRecorder()
    session.onAudioPacket = { payload in
      audioRecorder.append(payload)
    }

    let dial2StartedGate = AsyncGate()
    let dial2Gate = AsyncGate()
    let dial3Gate = AsyncGate()

    transport.enqueueStep { conn1 }
    transport.enqueueStep {
      await dial2StartedGate.open()
      await dial2Gate.wait()
      return conn2
    }
    transport.enqueueStep {
      await dial3Gate.wait()
      return conn3
    }

    session.connect(
      to: [HostEndpoint(host: "192.168.1.50", port: 9999)],
      expectedHostKey: hostKey,
      viewportSize: DisplaySize(width: 1280, height: 800)
    )
    let firstConnected = await waitUntil { session.state == .streaming }
    XCTAssertTrue(firstConnected)

    conn1.failRecv(with: TransportError.closed)
    let enteredReconnecting = await waitUntil {
      if case .reconnecting = session.state { return true }
      return false
    }
    XCTAssertTrue(enteredReconnecting)

    // Fire resumeAfterBackground (must track its Task in reconnectTask), wait until dial2 is genuinely
    // in-flight inside transport.connect, then immediately invoke triggerImmediateRecoveryProbe.
    session.resumeAfterBackground()
    await dial2StartedGate.wait()
    session.triggerImmediateRecoveryProbe()

    // Let dial3 win first, then release dial2 — dial2 must be cancelled/closed and never overwrite conn3.
    await dial3Gate.open()
    let connectedConn3 = await waitUntil {
      session.state == .streaming && session.activeConnectionForTesting === conn3
    }
    XCTAssertTrue(connectedConn3)

    await dial2Gate.open()
    let staleConn2Closed = await waitUntil { conn2.isClosed }

    XCTAssertTrue(session.activeConnectionForTesting === conn3, "Only conn3 may stay attached")
    XCTAssertFalse(conn3.isClosed)
    XCTAssertTrue(staleConn2Closed, "Stale dial2 winner must be closed")

    // Stale audio delivered into cancelled/closed conn2 or conn1 must never reach audioBox.
    let staleAudio = Data([0xAA, 0xBB, 0xCC])
    conn2.pushInbound(TransportFrame(channel: .audio, payload: staleAudio))
    try? await Task.sleep(for: .milliseconds(40))
    XCTAssertFalse(audioRecorder.packets.contains(staleAudio))

    session.disconnect()
  }

  // MARK: - SM1 Bug C3

  func testBugC3_IdleAndFatalFailedInInactiveOrBackgroundNeverTriggerReconnectOrResurrectAutoReconnect() async throws {
    // Subcase C3a: Explicit disconnect (.idle) while backgrounded must NOT emit .connectionLostInBackground.
    do {
      let session = try makeClient()
      let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      let coordinator = SessionLifecycleCoordinator(
        session: session,
        videoView: video,
        audioSession: AudioSessionController(session: MockTLAAudioSession()),
        player: SessionAudioPlayer(renderer: MockTLAPullRenderer())
      )
      var reconnectCount = 0
      coordinator.onRequestReconnect = { _ in
        reconnectCount += 1
        session.resumeAfterBackground(forceReconnect: true)
      }
      coordinator.start()
      defer { coordinator.teardown() }

      session.setStateForTesting(.streaming, activeHostKey: "mac-c3a")
      NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
      session.setStateForTesting(.idle, activeHostKey: nil)
      NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
      NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)

      XCTAssertEqual(reconnectCount, 0)
      XCTAssertFalse(coordinator.machine.state.lostConnectionInBackground)
      XCTAssertEqual(coordinator.machine.state.transport, .idle)
    }

    // Subcase C3b: Fatal .sessionFailed while .inactive must NOT set lostConnectionInBackground or flip autoReconnect = true.
    do {
      let transport = MockTLATransport()
      let session = try makeClient(transport: transport)
      let hostKey = "host-key-c3b"
      let conn = MockTLAProtocolConnection(
        peerKey: hostKey,
        initialFrames: try makeAdmissionFrames(hostKey: hostKey)
      )
      transport.enqueueStep { conn }

      let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      let coordinator = SessionLifecycleCoordinator(
        session: session,
        videoView: video,
        audioSession: AudioSessionController(session: MockTLAAudioSession()),
        player: SessionAudioPlayer(renderer: MockTLAPullRenderer())
      )
      var reconnectCount = 0
      coordinator.onRequestReconnect = { _ in
        reconnectCount += 1
        session.resumeAfterBackground(forceReconnect: true)
      }
      coordinator.start()
      defer { coordinator.teardown() }

      session.connect(
        to: [HostEndpoint(host: "192.168.1.50", port: 9999)],
        expectedHostKey: hostKey,
        viewportSize: DisplaySize(width: 1280, height: 800)
      )
      let connected = await waitUntil { session.state == .streaming }
      XCTAssertTrue(connected)

      NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: nil)
      session.handleControlResponseForTesting(.sessionFailed(message: "致命会话错误"))

      XCTAssertEqual(session.state, .failed(message: "致命会话错误"))
      XCTAssertFalse(session.autoReconnectEnabledForTesting)
      XCTAssertFalse(coordinator.machine.state.lostConnectionInBackground)
      XCTAssertEqual(coordinator.machine.state.transport, .failed)

      NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
      // Also invoke resumeAfterBackground(forceReconnect: true) directly to verify it refuses fatal failures.
      session.resumeAfterBackground(forceReconnect: true)

      XCTAssertEqual(reconnectCount, 0)
      XCTAssertFalse(session.autoReconnectEnabledForTesting)
      XCTAssertEqual(session.state, .failed(message: "致命会话错误"))
      session.disconnect()
    }

    // Subcase C3c: Real .reconnecting in background DOES record lostConnectionInBackground and clears on recovery.
    do {
      let session = try makeClient()
      let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      let coordinator = SessionLifecycleCoordinator(
        session: session,
        videoView: video,
        audioSession: AudioSessionController(session: MockTLAAudioSession()),
        player: SessionAudioPlayer(renderer: MockTLAPullRenderer())
      )
      var reconnectCount = 0
      coordinator.onRequestReconnect = { _ in reconnectCount += 1 }
      coordinator.start()
      defer { coordinator.teardown() }

      session.setStateForTesting(.streaming, activeHostKey: "mac-c3c")
      NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
      session.setStateForTesting(.reconnecting(attempt: 1, reason: "network"))
      XCTAssertTrue(coordinator.machine.state.lostConnectionInBackground)

      // If reconnect finishes while still backgrounded, .streaming clears lostConnectionInBackground.
      session.setStateForTesting(.streaming)
      XCTAssertFalse(coordinator.machine.state.lostConnectionInBackground)

      // Drop again in background, then foreground triggers exactly one reconnect request.
      session.setStateForTesting(.reconnecting(attempt: 1, reason: "network"))
      XCTAssertTrue(coordinator.machine.state.lostConnectionInBackground)
      NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
      XCTAssertEqual(reconnectCount, 1)
      XCTAssertFalse(coordinator.machine.state.lostConnectionInBackground)
    }
  }

  // MARK: - SM2 Bug 3

  func testBug3_GenerationHotSwitchReorderingDoesNotDropInitialReliableFrames() throws {
    let renderer = MockTLAPullRenderer()
    let player = SessionAudioPlayer(renderer: renderer)

    let gen1Config = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 5,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1,
      deliveryMode: .lowLatency
    )
    player.applyAudioConfig(gen1Config)
    XCTAssertTrue(player.start())
    player.flush()

    // Advance gen 1 sequence baseline past 50.
    for seq in 0...50 {
      let pkt = makePCM16Packet(
        frames: 240,
        generation: 1,
        sequence: UInt32(seq),
        flags: seq == 0 ? .discontinuity : []
      )
      player.enqueue(packet: pkt.encode())
    }
    player.flush()
    let decodedAfterGen1 = player.packetsDecoded
    XCTAssertEqual(decodedAfterGen1, 51)

    // Cross-channel race: (gen=2, seq=0, .discontinuity) arrives BEFORE audioConfigApplied(gen=2) and is dropped.
    let earlyGen2Seq0 = makePCM16Packet(frames: 960, generation: 2, sequence: 0, flags: .discontinuity)
    player.enqueue(packet: earlyGen2Seq0.encode())
    player.flush()
    XCTAssertEqual(player.packetsDecoded, decodedAfterGen1, "Early gen2 packet must be dropped by gen1 guard")

    // Now control frame audioConfigApplied(gen=2, qualityPriority) arrives on @MainActor.
    let gen2Config = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 20,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 2,
      deliveryMode: .qualityPriority
    )
    player.applyAudioConfig(gen2Config)
    player.flush()

    // Subsequent reliable packets seq=1..10 have flags: [] (NO .discontinuity flag).
    for seq in 1...10 {
      let pkt = makePCM16Packet(frames: 960, generation: 2, sequence: UInt32(seq), flags: [])
      player.enqueue(packet: pkt.encode())
    }
    player.flush()

    XCTAssertEqual(player.packetsDecoded, decodedAfterGen1 + 10)
    XCTAssertEqual(player.jitterStats.outOfOrderPacketCount, 0)
    XCTAssertGreaterThan(player.jitterStats.bufferedMs, 100.0)
    // Drain through prebuffering threshold and verify non-silent audio renders.
    XCTAssertFalse(pullPlanar(player.jitterBuffer, frameCount: 480))
    player.stop()
  }

  // MARK: - SM2 Bug 4

  func testBug4_AudioRouteChangePreservesActiveAudioConfigAndExpectedGeneration() throws {
    let session = try makeClient()
    let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let audioSession = MockTLAAudioSession()
    let audioController = AudioSessionController(session: audioSession)
    let renderer = MockTLAPullRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    let coordinator = SessionLifecycleCoordinator(
      session: session,
      videoView: video,
      audioSession: audioController,
      player: player
    )
    coordinator.start()
    defer { coordinator.teardown() }

    session.handleControlResponseForTesting(.hello(host: HostInfo(
      computerName: "Route Mac",
      platform: .macos,
      features: HostFeature.baselineV1 + [.highFidelityAudio],
      controller: nil,
      locked: nil
    )))
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )

    let gen2Config = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 20,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 2,
      deliveryMode: .qualityPriority
    )
    session.handleControlResponseForTesting(.audioConfigApplied(config: gen2Config))
    player.flush()
    XCTAssertEqual(player.expectedGenerationForTesting, 2)
    XCTAssertEqual(player.lastAutoAppliedCodecForTesting, .pcmInt16LE)

    // Route change stops and restarts the player; activeAudioConfig MUST be re-applied before start().
    audioSession.onRouteChange?()
    player.flush()

    XCTAssertEqual(renderer.stopCount, 1)
    XCTAssertEqual(renderer.startCount, 2)
    XCTAssertEqual(player.expectedGenerationForTesting, 2)
    XCTAssertEqual(player.lastAutoAppliedCodecForTesting, .pcmInt16LE)

    // Stale gen 0 framed packet and legacy empty silence packet MUST be rejected, without regressing codec!
    let staleGen0 = makePCM16Packet(frames: 960, generation: 0, sequence: 0, flags: .discontinuity)
    session.onAudioPacket?(staleGen0.encode())
    session.onAudioPacket?(Data())
    player.flush()
    XCTAssertEqual(player.packetsDecoded, 0)
    XCTAssertEqual(player.silenceResets, 0)
    XCTAssertEqual(player.lastAutoAppliedCodecForTesting, .pcmInt16LE)

    // Interruption recovery also preserves activeAudioConfig & expectedGeneration.
    audioSession.onInterruption?(.began)
    audioSession.onInterruption?(.ended(shouldResume: true))
    player.flush()
    XCTAssertEqual(player.expectedGenerationForTesting, 2)

    // Valid gen 2 PCM decodes cleanly after route change & interruption recovery.
    let validGen2 = makePCM16Packet(frames: 960, generation: 2, sequence: 5, flags: [])
    session.onAudioPacket?(validGen2.encode())
    player.flush()
    XCTAssertEqual(player.packetsDecoded, 1)
  }

  // MARK: - SM2 Bug 5

  func testBug5_LegacyEmptySilencePacketDroppedAfterSwitchingToFramedPCM() throws {
    let decoder = try AudioStreamDecoder()
    XCTAssertEqual(
      try decoder.decode(Data()),
      .silence(isFramed: false, sequence: nil, generation: nil),
      "Legacy mode without expectedGeneration still treats Data() as silence"
    )

    let pcmConfig = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 20,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1,
      deliveryMode: .qualityPriority
    )
    decoder.applyConfig(pcmConfig)

    XCTAssertEqual(
      try decoder.decode(Data()),
      .ignoredStaleGeneration(received: nil, expected: 1),
      "Late empty Data() silence from legacy mode must be dropped in framed PCM mode"
    )

    let renderer = MockTLAPullRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    player.applyAudioConfig(pcmConfig)
    XCTAssertTrue(player.start())
    player.enqueue(packet: Data())
    player.flush()
    XCTAssertEqual(player.silenceResets, 0)
    XCTAssertEqual(player.jitterStats.hostSilenceMarkerCount, 0)
    player.stop()
  }

  // MARK: - SM2 Bug 6

  func testBug6_RapidSequentialSetAudioConfigPreservesFIFOOrderOnWire() async throws {
    let transport = MockTLATransport()
    let session = try makeClient(transport: transport)
    let hostKey = "host-key-bug6"

    let extBottle = HostFeature.encodeExtensionBottle([.highFidelityAudio])
    let conn = MockTLAProtocolConnection(
      peerKey: hostKey,
      initialFrames: try makeAdmissionFrames(
        hostKey: hostKey,
        features: HostFeature.baselineV1 + [.highFidelityAudio],
        extensionBottle: extBottle
      )
    )
    transport.enqueueStep { conn }

    session.connect(
      to: [HostEndpoint(host: "192.168.1.50", port: 9999)],
      expectedHostKey: hostKey,
      viewportSize: DisplaySize(width: 1280, height: 800)
    )
    let readyForHiFi = await waitUntil { session.state == .streaming && session.supportsHighFidelityAudio }
    XCTAssertTrue(readyForHiFi)

    // Wait for initial capability probes/subscriptions to drain on wire before testing rapid toggles.
    try? await Task.sleep(for: .milliseconds(40))
    let baselineSentCount = conn.sentFrames.count

    var expectedSequence: [(AudioDeliveryMode, Bool)] = []
    for index in 0..<20 {
      let mode: AudioDeliveryMode = index.isMultiple(of: 2) ? .lowLatency : .qualityPriority
      let muteMac = index.isMultiple(of: 3)
      expectedSequence.append((mode, muteMac))
      XCTAssertTrue(session.setAudioConfig(deliveryMode: mode, muteHostAudio: muteMac))
    }

    let gotAll20 = await waitUntil {
      let decoded = conn.sentFrames.dropFirst(baselineSentCount).compactMap { frame -> (AudioDeliveryMode, Bool)? in
        guard frame.channel == .control,
              let req = try? ControlRequest.decode(frame.payload),
              case .setAudioConfig(_, _, let deliveryMode, let muteHostAudio) = req,
              let deliveryMode,
              let muteHostAudio
        else { return nil }
        return (deliveryMode, muteHostAudio)
      }
      return decoded.count == 20
    }
    XCTAssertTrue(gotAll20)

    let wireAudioConfigs = conn.sentFrames.dropFirst(baselineSentCount).compactMap { frame -> (AudioDeliveryMode, Bool)? in
      guard frame.channel == .control,
            let req = try? ControlRequest.decode(frame.payload),
            case .setAudioConfig(_, _, let deliveryMode, let muteHostAudio) = req,
            let deliveryMode,
            let muteHostAudio
      else { return nil }
      return (deliveryMode, muteHostAudio)
    }

    XCTAssertEqual(wireAudioConfigs.count, 20)
    for (idx, actual) in wireAudioConfigs.enumerated() {
      XCTAssertEqual(actual.0, expectedSequence[idx].0, "Mismatch deliveryMode at index \(idx)")
      XCTAssertEqual(actual.1, expectedSequence[idx].1, "Mismatch muteHostAudio at index \(idx)")
    }
    XCTAssertEqual(wireAudioConfigs.last?.0, session.preferredAudioDeliveryMode)
    XCTAssertEqual(wireAudioConfigs.last?.1, session.preferredMuteHostAudio)
    session.disconnect()
  }

  // MARK: - Built-in Full Desktop SM1 Verification

  func testBuiltInFullDesktopModeToggleReconnectAndExternalDisplayPreservesSM1Invariants() throws {
    let session = try makeClient()
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { req in
      if case .setDesktopMode = req {
        sentRequests.append(req)
      }
    }
    var callbackEvents: [(DesktopMode, DisplaySize)] = []
    session.onDesktopModeDisplayChanged = { mode, size in
      callbackEvents.append((mode, size))
    }
    seedStreamingFullDesktopSession(session)

    let singlePhone = DisplaySize(width: 1178, height: 2556)
    let builtInFull = BuiltInFullDesktopDisplayPolicy.targetDisplaySize(
      containerSize: CGSize(width: 402, height: 874),
      scale: 3.0,
      isPad: false
    )
    let extFHD = DisplaySize(width: 1920, height: 1080)

    // Policy: orientation-invariant landscape sizing capped at 2560px long edge for iPhone.
    let builtInFullLandscape = BuiltInFullDesktopDisplayPolicy.targetDisplaySize(
      containerSize: CGSize(width: 874, height: 402),
      scale: 3.0,
      isPad: false
    )
    XCTAssertEqual(builtInFull, builtInFullLandscape)
    XCTAssertEqual(builtInFull.width, BuiltInFullDesktopDisplayPolicy.maxBuiltInPhoneLongEdgePixels)
    XCTAssertEqual(builtInFull.width % 2, 0)
    XCTAssertEqual(builtInFull.height % 2, 0)
    XCTAssertEqual(
      BuiltInFullDesktopDisplayPolicy.effectiveVideoScaleMode(
        userScaleMode: .aspectFill,
        isExternalDisplayOutputting: false,
        activeDesktopMode: .fullDesktop,
        containerSize: CGSize(width: 402, height: 874)
      ),
      .aspectFit
    )
    XCTAssertEqual(
      BuiltInFullDesktopDisplayPolicy.effectiveVideoScaleMode(
        userScaleMode: .aspectFill,
        isExternalDisplayOutputting: false,
        activeDesktopMode: .fullDesktop,
        containerSize: CGSize(width: 874, height: 402)
      ),
      .aspectFill
    )

    // 1. Toggle built-in screen to fullDesktop; stale singleApp reply must NOT clobber intent (SM1 A1).
    XCTAssertTrue(
      session.setBuiltInDesktopMode(
        .fullDesktop,
        targetDisplaySize: builtInFull,
        isOutputtingToExternalDisplay: false
      )
    )
    XCTAssertEqual(session.preferredBuiltInDesktopMode, .fullDesktop)
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .fullDesktop, display: builtInFull))

    session.handleControlResponseForTesting(.desktopMode(mode: .singleApp, display: singlePhone))
    XCTAssertEqual(session.activeDesktopMode, .singleApp)
    // Identical mode + committedDisplaySize must not emit a spurious swapchain change callback.
    XCTAssertTrue(callbackEvents.isEmpty)
    // Repeating sync on built-in fullDesktop must remain idempotent (no duplicate send).
    XCTAssertFalse(
      session.syncDesktopModeForExternalDisplay(
        isOutputtingToExternalDisplay: false,
        targetDisplaySize: builtInFull,
        builtInPreferredMode: session.preferredBuiltInDesktopMode
      )
    )

    // 2. TLC counterexample regression: plugging external display while built-in fullDesktop is active
    // MUST re-send .setDesktopMode(.fullDesktop, display: extFHD).
    XCTAssertTrue(
      session.syncDesktopModeForExternalDisplay(
        isOutputtingToExternalDisplay: true,
        targetDisplaySize: extFHD,
        builtInPreferredMode: session.preferredBuiltInDesktopMode
      )
    )
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .fullDesktop, display: extFHD))

    // 3. Unplugging external display while preferredBuiltInDesktopMode == .fullDesktop MUST re-send
    // built-in fullDesktop size (never downgrading to singleApp).
    XCTAssertTrue(
      session.syncDesktopModeForExternalDisplay(
        isOutputtingToExternalDisplay: false,
        targetDisplaySize: builtInFull,
        builtInPreferredMode: session.preferredBuiltInDesktopMode
      )
    )
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .fullDesktop, display: builtInFull))

    // 4. Mid-session auto-reconnect preserves preferredBuiltInDesktopMode and re-syncs it;
    // explicit disconnect resets preferredBuiltInDesktopMode to .singleApp.
    let sentBeforeDisconnect = sentRequests.count
    session.handleControlResponseForTesting(.desktopMode(mode: .fullDesktop, display: builtInFull))
    XCTAssertEqual(session.activeDesktopMode, .fullDesktop)
    XCTAssertEqual(callbackEvents.last?.0, .fullDesktop)

    // Toggle back to singleApp explicitly restores singleApp.
    XCTAssertTrue(
      session.setBuiltInDesktopMode(
        .singleApp,
        targetDisplaySize: singlePhone,
        isOutputtingToExternalDisplay: false
      )
    )
    XCTAssertEqual(session.preferredBuiltInDesktopMode, .singleApp)
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .singleApp, display: singlePhone))
    XCTAssertGreaterThan(sentRequests.count, sentBeforeDisconnect)

    session.disconnect()
    XCTAssertEqual(session.preferredBuiltInDesktopMode, .singleApp)
  }
}

private actor AsyncGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { continuation in
      waiters.append(continuation)
    }
  }

  func open() {
    guard !isOpen else { return }
    isOpen = true
    let pending = waiters
    waiters.removeAll()
    for waiter in pending {
      waiter.resume()
    }
  }
}
