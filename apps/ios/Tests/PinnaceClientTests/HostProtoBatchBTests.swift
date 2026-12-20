import Foundation
import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

/// Real `PinnaceListenerAdapter` loopback host supporting opt-in Batch B extension probing and 23-byte `.stylus` frames.
private actor BatchBMockHost {
  let identity: TransportIdentity
  let hostKey: String
  let port: UInt16
  let advertiseBatchB: Bool

  private var listener: PinnaceListenerAdapter?
  private var acceptTask: Task<Void, Never>?
  private var activeConnections: [any PinnaceConnectionProtocol] = []

  private(set) var receivedBottles: [String] = []
  private(set) var receivedRequests: [ControlRequest] = []
  private(set) var receivedInputEvents: [InputEvent] = []

  init(advertiseBatchB: Bool) async throws {
    self.identity = try TransportIdentity.generate()
    self.hostKey = identity.key
    self.advertiseBatchB = advertiseBatchB
    let bound = try await PinnaceListenerAdapter.bind(identity: identity, port: 0)
    self.listener = bound
    self.port = bound.port
  }

  func start() {
    guard let listener else { return }
    acceptTask = Task {
      while !Task.isCancelled {
        do {
          let conn = try await listener.accept()
          handleConnection(conn)
        } catch {
          break
        }
      }
    }
  }

  func stop() {
    acceptTask?.cancel()
    acceptTask = nil
    listener?.close()
    listener = nil
    for conn in activeConnections {
      conn.close()
    }
    activeConnections.removeAll()
  }

  func pushControl(_ response: ControlResponse) async {
    for conn in activeConnections {
      await sendControl(response, over: conn)
    }
  }

  private func sendControl(_ response: ControlResponse, over conn: any PinnaceConnectionProtocol) async {
    guard let payload = try? RelayFrame.controlPayload(response) else { return }
    try? await conn.send(frame: TransportFrame(channel: .control, payload: payload))
  }

  private func handleConnection(_ conn: any PinnaceConnectionProtocol) {
    activeConnections.append(conn)
    Task { [self] in
      try? await conn.send(frame: TransportFrame(channel: .bottle, payload: Data(Relay.bottleText.utf8)))
      conn.admit()
      let helloInfo = HostInfo(
        computerName: "BatchB Mac",
        platform: .macos,
        features: HostFeature.baselineV1,
        controller: nil,
        locked: nil
      )
      await sendControl(.hello(host: helloInfo), over: conn)

      var sawExtensionProbe = false
      var sentHostFeatures = false
      var sessionReady = false

      while !Task.isCancelled {
        guard let frame = try? await conn.recv() else { break }
        switch frame.channel {
        case .bottle:
          if let text = String(data: frame.payload, encoding: .utf8) {
            receivedBottles.append(text)
            if advertiseBatchB && text == Relay.extensionProbeText {
              sawExtensionProbe = true
              let extended: [HostFeature] = [
                .dynamicStreamControl,
                .richClipboard,
                .fileTransfer,
                .windowSettled,
                .clipboard,
                .stylusPressure,
                .authApproval,
                .processRecovery,
                .cursorShape,
              ]
              if !sessionReady {
                let reply = HostFeature.encodeExtensionBottle(extended)
                try? await conn.send(frame: TransportFrame(channel: .bottle, payload: Data(reply.utf8)))
              } else if !sentHostFeatures {
                sentHostFeatures = true
                await sendControl(.hostFeatures(features: HostFeature.baselineV1 + extended), over: conn)
              }
            }
          }

        case .input:
          if let event = try? InputEvent(frame.payload) {
            receivedInputEvents.append(event)
          }

        case .control:
          guard let req = try? ControlRequest.decode(frame.payload) else { continue }
          receivedRequests.append(req)
          switch req {
          case .beginSession:
            conn.enterSession()
            sessionReady = true
            await sendControl(
              .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD),
              over: conn
            )
            await sendControl(.controller(.you, showsWindow: true), over: conn)
            await sendControl(.screenUnlocked, over: conn)
            if advertiseBatchB && sawExtensionProbe && !sentHostFeatures {
              sentHostFeatures = true
              let extended: [HostFeature] = [
                .dynamicStreamControl,
                .richClipboard,
                .fileTransfer,
                .windowSettled,
                .clipboard,
                .stylusPressure,
                .authApproval,
                .processRecovery,
                .cursorShape,
              ]
              await sendControl(.hostFeatures(features: HostFeature.baselineV1 + extended), over: conn)
            }

          case .subscribeCursorShape:
            await sendControl(.cursorShape(shape: .arrow), over: conn)

          case .authPromptRespond(let id, let approved, let password):
            if approved && (password?.isEmpty ?? true) {
              await sendControl(
                .authPromptResult(id: id, ok: false, reason: "A non-empty password is required."),
                over: conn
              )
            } else {
              await sendControl(.authPromptResult(id: id, ok: true, reason: nil), over: conn)
              await sendControl(.authPromptDismissed(id: id), over: conn)
            }

          case .restartManagedService(let service):
            await sendControl(
              .managedServiceRestarted(
                service: service,
                ok: true,
                message: service == .orca ? "Orca restarted." : "Restarting PinnaceHost."
              ),
              over: conn
            )

          default:
            break
          }

        default:
          break
        }
      }
    }
  }
}

@MainActor
final class HostProtoBatchBTests: XCTestCase {
  private func makeTestSession(tempDir: URL) throws -> PinnaceSessionClient {
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.batchb.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let fileService = FileTransferService(
      stagingDirectory: tempDir.appendingPathComponent("staging", isDirectory: true),
      downloadsDirectory: tempDir.appendingPathComponent("downloads", isDirectory: true)
    )
    return PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      observeClipboardLifecycleNotifications: false,
      fileTransferService: fileService
    )
  }

  // MARK: - 1. Cursor Shape Mapping & Live Sync

  func testCursorShapeAllCasesMappingAndDisconnectReset() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batchb-cursor-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let session = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }

    let hostInfo = HostInfo(
      computerName: "BatchB Mac",
      platform: .macos,
      features: HostFeature.baselineV1 + [.cursorShape],
      controller: nil,
      locked: nil
    )
    session.handleControlResponseForTesting(.hello(host: hostInfo))
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1440, height: 900), videoCodec: .hevc, audioCodec: .aacELD)
    )
    session.handleControlResponseForTesting(.hostFeatures(features: hostInfo.features))

    XCTAssertTrue(session.supportsCursorShape)
    XCTAssertTrue(session.hasSubscribedCursorShape)
    XCTAssertEqual(sentRequests.filter { $0 == .subscribeCursorShape }.count, 1)

    let pairs: [(CursorShape, MacCursorShape)] = [
      (.arrow, .arrow),
      (.iBeam, .iBeam),
      (.pointingHand, .pointingHand),
      (.openHand, .openHand),
      (.closedHand, .closedHand),
      (.crosshair, .crosshair),
      (.resizeLeftRight, .resizeLeftRight),
      (.resizeUpDown, .resizeUpDown),
    ]

    let canvasVC = SessionCanvasViewController()
    for (protoShape, expectedOverlayShape) in pairs {
      session.handleControlResponseForTesting(.cursorShape(shape: protoShape))
      XCTAssertEqual(session.remoteCursorShape, protoShape)
      let mapped = session.remoteCursorShape.map(MacCursorShape.init(protocolShape:))
      XCTAssertEqual(mapped, expectedOverlayShape)
      canvasVC.updateRemoteCursorShape(mapped)
    }

    session.disconnect()
    XCTAssertNil(session.remoteCursorShape)
    XCTAssertFalse(session.hasSubscribedCursorShape)
  }

  // MARK: - 2. Stylus Tilt / Pressure Math & v0.1.4 Downgrade

  func testPencilNormalizedTiltMathAndClamping() {
    // 1. Completely upright (altitude = pi/2) -> zero tilt
    let upright = PencilStrokeSample.normalizedTilt(altitudeAngle: .pi * 0.5, azimuthAngle: 0.9)
    XCTAssertEqual(upright.tiltX, 0, accuracy: 0.0001)
    XCTAssertEqual(upright.tiltY, 0, accuracy: 0.0001)

    // 2. Flat along 4 cardinal azimuth directions
    let right = PencilStrokeSample.normalizedTilt(altitudeAngle: 0, azimuthAngle: 0)
    XCTAssertEqual(right.tiltX, 1.0, accuracy: 0.0001)
    XCTAssertEqual(right.tiltY, 0.0, accuracy: 0.0001)

    let down = PencilStrokeSample.normalizedTilt(altitudeAngle: 0, azimuthAngle: .pi * 0.5)
    XCTAssertEqual(down.tiltX, 0.0, accuracy: 0.0001)
    XCTAssertEqual(down.tiltY, 1.0, accuracy: 0.0001)

    let left = PencilStrokeSample.normalizedTilt(altitudeAngle: 0, azimuthAngle: .pi)
    XCTAssertEqual(left.tiltX, -1.0, accuracy: 0.0001)
    XCTAssertEqual(left.tiltY, 0.0, accuracy: 0.0001)

    let up = PencilStrokeSample.normalizedTilt(altitudeAngle: 0, azimuthAngle: -.pi * 0.5)
    XCTAssertEqual(up.tiltX, 0.0, accuracy: 0.0001)
    XCTAssertEqual(up.tiltY, -1.0, accuracy: 0.0001)

    // 3. 45-degree altitude & 45-degree azimuth -> cos(pi/4)*cos(pi/4) = 0.5
    let diag = PencilStrokeSample.normalizedTilt(altitudeAngle: .pi * 0.25, azimuthAngle: .pi * 0.25)
    XCTAssertEqual(diag.tiltX, 0.5, accuracy: 0.001)
    XCTAssertEqual(diag.tiltY, 0.5, accuracy: 0.001)

    // 4. Non-finite inputs clamp cleanly to (0, 0)
    let nanResult = PencilStrokeSample.normalizedTilt(altitudeAngle: .nan, azimuthAngle: .infinity)
    XCTAssertEqual(nanResult.tiltX, 0)
    XCTAssertEqual(nanResult.tiltY, 0)

    let nonFiniteSample = PencilStrokeSample(
      normalizedPoint: CGPoint(x: 0.5, y: 0.5),
      normalizedForce: .nan,
      supportsForce: true
    )
    XCTAssertEqual(nonFiniteSample.normalizedPressureFloat, 0)

    let noForceSample = PencilStrokeSample(
      normalizedPoint: CGPoint(x: 0.5, y: 0.5),
      normalizedForce: 0.2,
      supportsForce: false
    )
    XCTAssertEqual(noForceSample.normalizedPressureFloat, 1.0)
  }

  func testSendStylusEmits23ByteEventsOnBatchBAndDowngradesToPointerOnLegacy014() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batchb-stylus-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // A. Legacy v0.1.4 session without .stylusPressure
    let legacySession = try makeTestSession(tempDir: tempDir)
    var legacyInputs: [InputEvent] = []
    legacySession.onInputEventSentForTesting = { legacyInputs.append($0) }
    legacySession.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "Legacy", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    legacySession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    XCTAssertFalse(legacySession.supportsStylusPressure)

    legacySession.sendStylus(x: 0.2, y: 0.3, pressure: 0.0, tiltX: 0.1, tiltY: -0.2, buttons: [], phase: .hover)
    legacySession.sendStylus(x: 0.4, y: 0.5, pressure: 0.75, tiltX: 0.3, tiltY: -0.4, buttons: .left, phase: .down)
    legacySession.sendStylus(x: 0.45, y: 0.55, pressure: 0.9, tiltX: 0.3, tiltY: -0.4, buttons: .left, phase: .move)
    legacySession.sendStylus(x: 0.45, y: 0.55, pressure: 0.0, tiltX: 0.0, tiltY: 0.0, buttons: [], phase: .up)
    legacySession.sendStylus(x: 0.45, y: 0.55, pressure: 0.0, tiltX: 0.0, tiltY: 0.0, buttons: [], phase: .exit)

    XCTAssertEqual(legacyInputs, [
      .pointer(x: 0.2, y: 0.3, buttons: 0),
      .pointer(x: 0.4, y: 0.5, buttons: PointerButtons.left.rawValue),
      .pointer(x: 0.45, y: 0.55, buttons: PointerButtons.left.rawValue),
      .pointer(x: 0.45, y: 0.55, buttons: 0),
    ])

    // B. Batch B session with .stylusPressure
    let batchBSession = try makeTestSession(tempDir: tempDir)
    var batchBInputs: [InputEvent] = []
    batchBSession.onInputEventSentForTesting = { batchBInputs.append($0) }
    batchBSession.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "BatchB", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    batchBSession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    batchBSession.handleControlResponseForTesting(
      .hostFeatures(features: HostFeature.baselineV1 + [.stylusPressure])
    )
    XCTAssertTrue(batchBSession.supportsStylusPressure)

    batchBSession.sendStylus(
      x: 1.5,
      y: -0.2,
      pressure: 1.4,
      tiltX: -1.8,
      tiltY: .nan,
      buttons: .left,
      phase: .down
    )
    batchBSession.sendStylus(
      x: 0.6,
      y: 0.7,
      pressure: 0.42,
      tiltX: 0.25,
      tiltY: -0.5,
      buttons: [],
      phase: .exit
    )

    XCTAssertEqual(batchBInputs.count, 2)
    XCTAssertEqual(batchBInputs[0].encode().count, 23)
    XCTAssertEqual(
      batchBInputs[0],
      .stylus(x: 1.0, y: 0.0, pressure: 1.0, tiltX: -1.0, tiltY: 0.0, buttons: PointerButtons.left.rawValue, phase: .down)
    )
    XCTAssertEqual(
      batchBInputs[1],
      .stylus(x: 0.6, y: 0.7, pressure: 0.42, tiltX: 0.25, tiltY: -0.5, buttons: 0, phase: .exit)
    )
  }

  // MARK: - 3. Auth Prompt Lifecycle & Localization

  func testAuthPromptLifecycleAndChineseFailureLocalization() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batchb-auth-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let session = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }

    session.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "BatchB", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    session.handleControlResponseForTesting(
      .hostFeatures(features: HostFeature.baselineV1 + [.authApproval])
    )
    XCTAssertTrue(session.supportsAuthApproval)
    XCTAssertTrue(session.hasSubscribedAuthPrompts)
    XCTAssertEqual(sentRequests.filter { $0 == .subscribeAuthPrompts }.count, 1)

    let prompt = AuthPromptInfo(
      id: "prompt-1",
      kind: .touchID,
      appName: "系统设置",
      bundleID: "com.apple.systempreferences",
      reason: "正在尝试修改安全设置"
    )
    session.handleControlResponseForTesting(.authPromptDetected(prompt: prompt))
    XCTAssertEqual(session.activeAuthPrompt, prompt)

    // Non-controller guard prevents sending authPromptRespond
    session.handleControlResponseForTesting(.controller(.other(name: "Viewer"), showsWindow: true))
    XCTAssertFalse(session.respondToAuthPrompt(id: prompt.id, approved: true, password: "secret"))

    // Become controller and approve
    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))
    XCTAssertTrue(session.respondToAuthPrompt(id: prompt.id, approved: true, password: "secret"))
    XCTAssertTrue(session.isRespondingToAuthPrompt)
    XCTAssertTrue(sentRequests.contains(.authPromptRespond(id: prompt.id, approved: true, password: "secret")))

    // Pure Touch ID prompt error translates to clean Chinese guidance
    let rawReason = "macOS Secure Enclave Touch ID prompt has no 'Use Password' fallback button; Touch ID cannot be approved programmatically."
    session.handleControlResponseForTesting(
      .authPromptResult(id: prompt.id, ok: false, reason: rawReason)
    )
    XCTAssertFalse(session.isRespondingToAuthPrompt)
    XCTAssertEqual(session.latestAuthPromptOutcome?.ok, false)
    XCTAssertTrue(session.latestAuthPromptOutcome?.localizedReason?.contains("纯触控 ID") == true)

    // Dismiss clears active prompt
    session.handleControlResponseForTesting(.authPromptDismissed(id: prompt.id))
    XCTAssertNil(session.activeAuthPrompt)
  }

  // MARK: - 4. Process Recovery & Short-Backoff Policy

  func testProcessRecoveryControlAndPolicyEvaluation() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batchb-recovery-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let session = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }

    // Legacy host capabilities vs Batch B host capabilities
    let legacyCaps = HostRecoveryService.evaluateCapabilities(for: nil, hostInfo: nil, hostFeatures: [])
    if case .unsupportedByProtocol = legacyCaps.first(where: { $0.capability == .hostProcessRestart })?.status {
      // Expected legacy behavior
    } else {
      XCTFail("Expected unsupportedByProtocol without .processRecovery feature")
    }

    let batchBCaps = HostRecoveryService.evaluateCapabilities(
      for: nil,
      hostInfo: nil,
      hostFeatures: [.processRecovery]
    )
    if case .supported = batchBCaps.first(where: { $0.capability == .hostProcessRestart })?.status {
      // Expected Batch B behavior
    } else {
      XCTFail("Expected supported with .processRecovery feature")
    }

    // Short backoff verification for self-restart
    XCTAssertEqual(RebootRecoveryPolicy.hostSelfRestartDelaySeconds(forAttempt: 1), 1.0)
    XCTAssertEqual(RebootRecoveryPolicy.hostSelfRestartDelaySeconds(forAttempt: 3), 1.5)
    XCTAssertEqual(RebootRecoveryPolicy.hostSelfRestartDelaySeconds(forAttempt: 5), 3.0)

    session.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "BatchB", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    session.handleControlResponseForTesting(
      .hostFeatures(features: HostFeature.baselineV1 + [.processRecovery])
    )
    XCTAssertTrue(session.supportsProcessRecovery)

    // Non-controller guard
    session.handleControlResponseForTesting(.controller(.nobody, showsWindow: true))
    XCTAssertFalse(session.restartManagedService(.orca))

    // Controller restarts Orca
    session.handleControlResponseForTesting(.controller(.you, showsWindow: true))
    XCTAssertTrue(session.restartManagedService(.orca))
    XCTAssertEqual(session.restartingManagedService, .orca)
    XCTAssertTrue(sentRequests.contains(.restartManagedService(service: .orca)))

    session.handleControlResponseForTesting(
      .managedServiceRestarted(service: .orca, ok: true, message: "Orca restarted.")
    )
    XCTAssertNil(session.restartingManagedService)
    XCTAssertEqual(session.latestManagedServiceRestartEvent?.service, .orca)
    XCTAssertEqual(session.latestManagedServiceRestartEvent?.ok, true)
    XCTAssertEqual(session.latestManagedServiceRestartEvent?.localizedMessage, "已重启 Mac 上的 Orca")
    XCTAssertEqual(session.latestToastEvent?.message, "已重启 Mac 上的 Orca")

    // Controller restarts Mac Host self
    XCTAssertTrue(session.restartManagedService(.pinnaceHostSelf))
    XCTAssertEqual(session.restartingManagedService, .pinnaceHostSelf)
    session.handleControlResponseForTesting(
      .managedServiceRestarted(service: .pinnaceHostSelf, ok: true, message: "Restarting PinnaceHost.")
    )
    XCTAssertNil(session.restartingManagedService)
    XCTAssertEqual(session.latestManagedServiceRestartEvent?.service, .pinnaceHostSelf)
    XCTAssertEqual(session.latestToastEvent?.message, "正在重启 Mac 宿主，即将自动重连…")
  }

  // MARK: - 5. Real Loopback QUIC End-to-End Batch B & Legacy 0.1.4 Compatibility

  func testRealLoopbackQuicBatchBEndToEnd() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batchb-quic-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let host = try await BatchBMockHost(advertiseBatchB: true)
    await host.start()

    let session = try makeTestSession(tempDir: tempDir)
    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: host.port)],
      expectedHostKey: host.hostKey,
      viewportSize: DisplaySize(width: 393, height: 852)
    )

    try await waitUntil(timeout: 5) {
      session.state == .streaming
        && session.supportsStylusPressure
        && session.supportsAuthApproval
        && session.supportsProcessRecovery
        && session.supportsCursorShape
        && session.hasSubscribedCursorShape
        && session.hasSubscribedAuthPrompts
    }

    // 1. Verify live cursorShape push over QUIC
    await host.pushControl(.cursorShape(shape: .pointingHand))
    try await waitUntil(timeout: 3) {
      session.remoteCursorShape == .pointingHand
    }

    // 2. Verify 23-byte InputEvent.stylus frames over QUIC
    session.sendStylus(x: 0.25, y: 0.35, pressure: 0, tiltX: 0.1, tiltY: -0.2, buttons: [], phase: .hover)
    session.sendStylus(x: 0.30, y: 0.40, pressure: 0.8, tiltX: 0.2, tiltY: -0.3, buttons: .left, phase: .down)
    session.sendStylus(x: 0.35, y: 0.45, pressure: 0.6, tiltX: 0.2, tiltY: -0.3, buttons: .left, phase: .move)
    session.sendStylus(x: 0.35, y: 0.45, pressure: 0, tiltX: 0, tiltY: 0, buttons: [], phase: .up)
    session.sendStylus(x: 0.35, y: 0.45, pressure: 0, tiltX: 0, tiltY: 0, buttons: [], phase: .exit)

    try await waitUntil(timeout: 3) {
      let events = await host.receivedInputEvents
      return events.count >= 5
        && events.contains(where: {
          if case .stylus(let x, let y, let pressure, let tiltX, let tiltY, let buttons, let phase) = $0 {
            return phase == .down
              && buttons == PointerButtons.left.rawValue
              && abs(x - 0.30) < 1e-5
              && abs(y - 0.40) < 1e-5
              && abs(pressure - 0.8) < 1e-5
              && abs(tiltX - 0.2) < 1e-5
              && abs(tiltY - (-0.3)) < 1e-5
          }
          return false
        })
    }

    // 3. Verify auth prompt roundtrip over QUIC
    let prompt = AuthPromptInfo(id: "quic-auth-1", kind: .sudo, appName: "Terminal", reason: "sudo command")
    await host.pushControl(.authPromptDetected(prompt: prompt))
    try await waitUntil(timeout: 3) {
      session.activeAuthPrompt == prompt
    }
    XCTAssertTrue(session.respondToAuthPrompt(id: prompt.id, approved: true, password: "pw"))
    try await waitUntil(timeout: 3) {
      session.activeAuthPrompt == nil && session.latestAuthPromptOutcome?.ok == true
    }

    // 4. Verify process recovery over QUIC
    XCTAssertTrue(session.restartManagedService(.orca))
    try await waitUntil(timeout: 3) {
      session.latestManagedServiceRestartEvent?.service == .orca
        && session.latestManagedServiceRestartEvent?.ok == true
    }

    session.disconnect()
    await host.stop()
  }

  func testRealLoopbackQuicLegacy014NeverSendsBatchBExtensions() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batchb-legacy-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let host = try await BatchBMockHost(advertiseBatchB: false)
    await host.start()

    let session = try makeTestSession(tempDir: tempDir)
    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: host.port)],
      expectedHostKey: host.hostKey,
      viewportSize: DisplaySize(width: 393, height: 852)
    )

    try await waitUntil(timeout: 5) {
      let bottles = await host.receivedBottles
      return session.state == .streaming && bottles.contains(Relay.extensionProbeText)
    }

    XCTAssertFalse(session.supportsStylusPressure)
    XCTAssertFalse(session.supportsAuthApproval)
    XCTAssertFalse(session.supportsProcessRecovery)
    XCTAssertFalse(session.supportsCursorShape)
    XCTAssertNil(session.remoteCursorShape)

    session.sendStylus(x: 0.5, y: 0.5, pressure: 0.7, tiltX: 0.2, tiltY: 0.1, buttons: .left, phase: .down)
    try await waitUntil(timeout: 3) {
      let events = await host.receivedInputEvents
      return events.contains(.pointer(x: 0.5, y: 0.5, buttons: PointerButtons.left.rawValue))
    }

    let events = await host.receivedInputEvents
    XCTAssertFalse(events.contains(where: {
      if case .stylus = $0 { return true }
      return false
    }))

    let reqs = await host.receivedRequests
    XCTAssertFalse(reqs.contains(where: {
      switch $0 {
      case .subscribeCursorShape, .subscribeAuthPrompts, .authPromptRespond, .restartManagedService:
        return true
      default:
        return false
      }
    }))

    session.disconnect()
    await host.stop()
  }

  private func waitUntil(timeout seconds: Double, condition: @escaping () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTFail("Timed out waiting for condition after \(seconds)s")
  }
}
