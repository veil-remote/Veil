import CryptoKit
import Foundation
import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

private final class BatchALockedBox<Value>: @unchecked Sendable {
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

/// Real `PinnaceListenerAdapter` loopback host supporting opt-in Batch A extension probing and client->host `.blob`s.
private actor BatchAMockHost {
  let identity: TransportIdentity
  let hostKey: String
  let port: UInt16
  let advertiseBatchA: Bool

  private var listener: PinnaceListenerAdapter?
  private var acceptTask: Task<Void, Never>?
  private var activeConnections: [any PinnaceConnectionProtocol] = []

  private(set) var receivedBottles: [String] = []
  private(set) var receivedRequests: [ControlRequest] = []
  private(set) var receivedBlobs: [Blob] = []
  private var pendingUploadMeta: [String: FileTransferInfo] = [:]
  private var receivedUploadChunks: [String: [UInt32: Data]] = [:]
  private var offeredFiles: [String: (info: FileTransferInfo, data: Data)] = [:]

  init(advertiseBatchA: Bool) async throws {
    self.identity = try TransportIdentity.generate()
    self.hostKey = identity.key
    self.advertiseBatchA = advertiseBatchA
    let bound = try await PinnaceListenerAdapter.bind(identity: identity, port: 0)
    self.listener = bound
    self.port = bound.port
  }

  func registerOfferedFile(id: String, name: String, data: Data, mime: String? = "application/octet-stream") {
    let info = FileTransferInfo(
      id: id,
      name: name,
      size: UInt64(data.count),
      mime: mime,
      sha256: nil,
      chunkSize: UInt32(Relay.defaultFileChunkSize)
    )
    offeredFiles[id] = (info, data)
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
        computerName: "BatchA Mac",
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
            if advertiseBatchA && text == Relay.extensionProbeText {
              sawExtensionProbe = true
              let extended: [HostFeature] = [.dynamicStreamControl, .richClipboard, .fileTransfer, .windowSettled, .clipboard]
              if !sessionReady {
                let reply = HostFeature.encodeExtensionBottle(extended)
                try? await conn.send(frame: TransportFrame(channel: .bottle, payload: Data(reply.utf8)))
              } else if !sentHostFeatures {
                sentHostFeatures = true
                await sendControl(.hostFeatures(features: HostFeature.baselineV1 + extended), over: conn)
              }
            }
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
            await sendControl(.controller(.you, showsWindow: false), over: conn)
            await sendControl(.screenUnlocked, over: conn)
            if advertiseBatchA && sawExtensionProbe && !sentHostFeatures {
              sentHostFeatures = true
              let extended: [HostFeature] = [.dynamicStreamControl, .richClipboard, .fileTransfer, .windowSettled, .clipboard]
              await sendControl(.hostFeatures(features: HostFeature.baselineV1 + extended), over: conn)
            }

          case .fetchHostFiles:
            let infos = offeredFiles.values.map(\.info)
            await sendControl(.hostFiles(files: infos), over: conn)

          case .requestHostFile(let id):
            if let entry = offeredFiles[id] {
              await sendControl(.fileTransferStart(file: entry.info), over: conn)
              let chunkSize = Int(entry.info.chunkSize)
              var offset = 0
              var index: UInt32 = 0
              var hasher = SHA256()
              while offset < entry.data.count {
                let end = min(entry.data.count, offset + chunkSize)
                let slice = entry.data.subdata(in: offset..<end)
                hasher.update(data: slice)
                try? await conn.send(
                  frame: TransportFrame(
                    channel: .blob,
                    payload: Blob.fileChunk(transferID: id, chunkIndex: index, data: slice).encode()
                  )
                )
                offset = end
                index &+= 1
              }
              let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
              await sendControl(.fileTransferCompleted(id: id, savedPath: nil, sha256: digest), over: conn)
            } else {
              await sendControl(.fileTransferFailed(id: id, reason: "file not available"), over: conn)
            }

          case .fileTransferStart(let file):
            pendingUploadMeta[file.id] = file
            receivedUploadChunks[file.id] = [:]
            await sendControl(.fileTransferAck(id: file.id, accepted: true, reason: nil), over: conn)

          case .fileTransferFinish(let id, _):
            if let meta = pendingUploadMeta.removeValue(forKey: id) {
              let chunks = receivedUploadChunks.removeValue(forKey: id) ?? [:]
              var assembled = Data()
              for idx in chunks.keys.sorted() {
                if let part = chunks[idx] {
                  assembled.append(part)
                }
              }
              let digest = SHA256.hash(data: assembled).map { String(format: "%02x", $0) }.joined()
              await sendControl(
                .fileTransferCompleted(
                  id: id,
                  savedPath: "/Users/test/Downloads/Veil/\(meta.name)",
                  sha256: digest
                ),
                over: conn
              )
            } else {
              await sendControl(.fileTransferFailed(id: id, reason: "unknown transfer"), over: conn)
            }

          case .fileTransferCancel(let id):
            pendingUploadMeta.removeValue(forKey: id)
            receivedUploadChunks.removeValue(forKey: id)
            await sendControl(.fileTransferFailed(id: id, reason: "cancelled"), over: conn)

          default:
            break
          }

        case .blob:
          if let blob = try? Blob(frame.payload) {
            receivedBlobs.append(blob)
            if case .fileChunk(let transferID, let chunkIndex, let data) = blob {
              receivedUploadChunks[transferID, default: [:]][chunkIndex] = data
            }
          }

        default:
          break
        }
      }
    }
  }
}

@MainActor
final class HostProtoBatchATests: XCTestCase {
  private func makeTestSession(
    tempDir: URL,
    clipboardImageAutoSyncEnabled: Bool = false
  ) throws -> (session: PinnaceSessionClient, fileService: FileTransferService) {
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.batcha.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let fileService = FileTransferService(
      stagingDirectory: tempDir.appendingPathComponent("staging", isDirectory: true),
      downloadsDirectory: tempDir.appendingPathComponent("downloads", isDirectory: true)
    )
    let session = PinnaceSessionClient(
      identity: identity,
      trustedStore: store,
      clipboardImageAutoSyncEnabled: clipboardImageAutoSyncEnabled,
      observeClipboardLifecycleNotifications: false,
      fileTransferService: fileService
    )
    return (session, fileService)
  }

  private func makeSolidImage(width: Int, height: Int, color: UIColor = .systemBlue) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
    return renderer.image { ctx in
      color.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
  }

  // MARK: - 1. Opt-in Probe & 0.1.4 Compatibility

  func testOptInProbeAndExtensionDiscoveryAnd014Fallback() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batcha-probe-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let (session, _) = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    var sentBottles: [String] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }
    session.onBottleFrameSentForTesting = { sentBottles.append($0) }

    // 1. Official v0.1.4 hello carries only baselineV1 (0..6). Client sends "veil-ext/1" probe.
    let baselineHello = HostInfo(
      computerName: "Official Mac",
      platform: .macos,
      features: HostFeature.baselineV1,
      controller: nil,
      locked: nil
    )
    session.handleControlResponseForTesting(.hello(host: baselineHello))
    XCTAssertEqual(sentBottles, [Relay.extensionProbeText])
    XCTAssertFalse(session.supportsDynamicStreamControl)
    XCTAssertFalse(session.supportsRichClipboard)
    XCTAssertFalse(session.supportsFileTransfer)

    // 2. sessionReady without extension reply stays 100% v0.1.4 compatible.
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    XCTAssertFalse(session.supportsDynamicStreamControl)
    XCTAssertFalse(session.supportsRichClipboard)
    XCTAssertFalse(session.supportsFileTransfer)
    XCTAssertFalse(session.hasSubscribedClipboardImage)
    XCTAssertFalse(session.hasSubscribedHostFiles)
    XCTAssertFalse(sentRequests.contains(.subscribeClipboardImage))
    XCTAssertFalse(sentRequests.contains(.subscribeHostFiles))

    // 3. Batch A host replies with extension bottle -> merges & auto-subscribes once.
    session.handleBottleMessageForTesting(
      HostFeature.encodeExtensionBottle([.dynamicStreamControl, .richClipboard, .fileTransfer, .windowSettled, .clipboard])
    )
    XCTAssertTrue(session.supportsDynamicStreamControl)
    XCTAssertTrue(session.supportsRichClipboard)
    XCTAssertTrue(session.supportsFileTransfer)
    XCTAssertTrue(session.hasSubscribedClipboardImage)
    XCTAssertTrue(session.hasSubscribedHostFiles)
    XCTAssertEqual(sentRequests.filter { $0 == .subscribeClipboardImage }.count, 1)
    XCTAssertEqual(sentRequests.filter { $0 == .subscribeHostFiles }.count, 1)

    // 4. Authoritative hostFeatures response does not duplicate subscriptions.
    session.handleControlResponseForTesting(
      .hostFeatures(features: HostFeature.baselineV1 + [.dynamicStreamControl, .richClipboard, .fileTransfer])
    )
    XCTAssertEqual(sentRequests.filter { $0 == .subscribeClipboardImage }.count, 1)
    XCTAssertEqual(sentRequests.filter { $0 == .subscribeHostFiles }.count, 1)

    // 5. Host greeting bottle is preserved separately and not treated as extension.
    session.handleBottleMessageForTesting(Relay.bottleText)
    XCTAssertEqual(session.bottleMessage, Relay.bottleText)
  }

  // MARK: - 2. A4 True 1fps PiP & Fallback

  func testPiPDynamicMaxFPSAnd014Fallback() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batcha-pip-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // A. Batch A host with dynamicStreamControl
    let (batchASession, _) = try makeTestSession(tempDir: tempDir)
    var batchARequests: [ControlRequest] = []
    batchASession.onControlRequestSentForTesting = { batchARequests.append($0) }
    batchASession.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "BatchA", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    batchASession.handleBottleMessageForTesting(HostFeature.encodeExtensionBottle([.dynamicStreamControl]))
    batchASession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    batchARequests.removeAll()

    batchASession.setPictureInPicturePowerSave(true)
    XCTAssertTrue(batchARequests.contains(.setMaxBitrate(bitrate: AdaptiveQualityTier.pipPowerSaveBitrateBps)))
    XCTAssertTrue(batchARequests.contains(.setMaxFPS(fps: 1)))

    batchARequests.removeAll()
    batchASession.setPictureInPicturePowerSave(false)
    XCTAssertTrue(batchARequests.contains(.setMaxFPS(fps: 60)))
    XCTAssertTrue(batchARequests.contains(.requestKeyframe))

    // B. Official 0.1.4 host never sends setMaxFPS
    let (legacySession, _) = try makeTestSession(tempDir: tempDir)
    var legacyRequests: [ControlRequest] = []
    legacySession.onControlRequestSentForTesting = { legacyRequests.append($0) }
    legacySession.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "Legacy", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    legacySession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    legacyRequests.removeAll()

    legacySession.setPictureInPicturePowerSave(true)
    XCTAssertTrue(legacyRequests.contains(.setMaxBitrate(bitrate: AdaptiveQualityTier.pipPowerSaveBitrateBps)))
    XCTAssertFalse(legacyRequests.contains(where: { if case .setMaxFPS = $0 { true } else { false } }))

    // C. VideoDisplayView hostControlledFPS skips client P-frame throttling
    let encoder = try TestVideoEncoder(codec: .hevc, width: 320, height: 240)
    let kf = try encoder.encodeFrame(luma: 100, forceKeyframe: true)
    let pf = try encoder.encodeFrame(luma: 120, forceKeyframe: false)

    let hostVideoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
    hostVideoView.enqueue(packet: kf, codec: .hevc)
    hostVideoView.setPictureInPicturePowerSave(true, hostControlledFPS: true)
    hostVideoView.enqueue(packet: pf, codec: .hevc)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertTrue(hostVideoView.isPictureInPicturePowerSaveActive)
    XCTAssertEqual(hostVideoView.pipThrottledFrameCount, 0)

    let legacyVideoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
    legacyVideoView.enqueue(packet: kf, codec: .hevc)
    legacyVideoView.setPictureInPicturePowerSave(true, hostControlledFPS: false)
    legacyVideoView.enqueue(packet: pf, codec: .hevc)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertGreaterThan(legacyVideoView.pipThrottledFrameCount, 0)
  }

  // MARK: - 3. B10 Adaptive Encoding Scale Without Display Resize

  func testAdaptiveScaleControllerAndNoResizeDisplay() {
    XCTAssertEqual(AdaptiveQualityTier.ultra.encodingScale, 1.0)
    XCTAssertEqual(AdaptiveQualityTier.high.encodingScale, 1.0)
    XCTAssertEqual(AdaptiveQualityTier.balanced.encodingScale, 0.85)
    XCTAssertEqual(AdaptiveQualityTier.smooth.encodingScale, 0.70)
    XCTAssertEqual(AdaptiveQualityTier.minimal.encodingScale, 0.55)

    let controller = AdaptiveStreamQualityController(isEnabled: true)
    controller.reset(dataSaverEnabled: false)
    XCTAssertEqual(controller.targetEncodingScale(dataSaverEnabled: false), 1.0)

    let severeSnap = StreamQualitySnapshot(
      rttMs: 260,
      queueDelayMs: 160,
      jitterMs: 80,
      bitrateKbps: 2000,
      decodeFPS: 30,
      packetsInWindow: 20,
      recentDroppedFrames: 5,
      recentNeedsKeyframe: 1,
      recentRendererFlushes: 1,
      totalDroppedFrames: 5,
      totalStutterEvents: 5,
      pipThrottledFrames: 0,
      carrier: .quic,
      hostQuality: nil,
      adaptiveTierName: nil,
      isAdaptiveDegraded: false,
      appliedMaxBitrateBps: nil,
      isPiPPowerSaving: false,
      health: .poor
    )
    let t0 = ContinuousClock.now
    XCTAssertFalse(controller.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t0))
    XCTAssertTrue(controller.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t0 + .seconds(2)))
    // Dropped 2 tiers from .ultra -> .balanced (scale 0.85)
    XCTAssertEqual(controller.currentTier, .balanced)
    XCTAssertEqual(controller.targetEncodingScale(dataSaverEnabled: false), 0.85)

    // Further severe drop after cooldown -> .minimal (scale 0.55)
    let t1 = t0 + .seconds(6)
    XCTAssertFalse(controller.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t1))
    XCTAssertTrue(controller.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t1 + .seconds(2)))
    XCTAssertEqual(controller.currentTier, .minimal)
    XCTAssertEqual(controller.targetEncodingScale(dataSaverEnabled: false), 0.55)

    // Healthy recovery steps back up smoothly
    let healthySnap = StreamQualitySnapshot(
      rttMs: 15,
      queueDelayMs: 5,
      jitterMs: 2,
      bitrateKbps: 15000,
      decodeFPS: 60,
      packetsInWindow: 40,
      recentDroppedFrames: 0,
      recentNeedsKeyframe: 0,
      recentRendererFlushes: 0,
      totalDroppedFrames: 5,
      totalStutterEvents: 5,
      pipThrottledFrames: 0,
      carrier: .quic,
      hostQuality: nil,
      adaptiveTierName: nil,
      isAdaptiveDegraded: true,
      appliedMaxBitrateBps: nil,
      isPiPPowerSaving: false,
      health: .good
    )
    let t2 = t1 + .seconds(4)
    XCTAssertFalse(controller.evaluate(snapshot: healthySnap, dataSaverEnabled: false, now: t2))
    XCTAssertTrue(controller.evaluate(snapshot: healthySnap, dataSaverEnabled: false, now: t2 + .seconds(11)))
    XCTAssertEqual(controller.currentTier, .smooth)
    XCTAssertEqual(controller.targetEncodingScale(dataSaverEnabled: false), 0.70)
  }

  func testAdaptiveQualitySendsScaleOnBatchAAndSkipsOn014() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batcha-scale-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Batch A host: adaptive weak-network degradation sends setScale (never resizeDisplay) and recovers to 1.0
    let (session, _) = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }
    session.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "BatchA", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    session.handleBottleMessageForTesting(HostFeature.encodeExtensionBottle([.dynamicStreamControl]))
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    sentRequests.removeAll()

    let severeSnap = StreamQualitySnapshot(
      rttMs: 260,
      queueDelayMs: 160,
      jitterMs: 80,
      bitrateKbps: 2000,
      decodeFPS: 30,
      packetsInWindow: 20,
      recentDroppedFrames: 5,
      recentNeedsKeyframe: 1,
      recentRendererFlushes: 1,
      totalDroppedFrames: 5,
      totalStutterEvents: 5,
      pipThrottledFrames: 0,
      carrier: .quic,
      hostQuality: nil,
      adaptiveTierName: nil,
      isAdaptiveDegraded: false,
      appliedMaxBitrateBps: nil,
      isPiPPowerSaving: false,
      health: .poor
    )
    let t0 = ContinuousClock.now
    _ = session.adaptiveQualityController.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t0)
    XCTAssertTrue(session.adaptiveQualityController.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t0 + .seconds(2)))
    session.applyEffectiveStreamControlForTesting()
    XCTAssertEqual(session.appliedEncodingScale, 0.85, accuracy: 0.001)
    XCTAssertTrue(sentRequests.contains(.setMaxBitrate(bitrate: AdaptiveQualityTier.balanced.maxBitrateBps)))
    XCTAssertTrue(sentRequests.contains(.setScale(scale: 0.85)))
    XCTAssertFalse(sentRequests.contains(where: { if case .resizeDisplay = $0 { true } else { false } }))

    sentRequests.removeAll()
    let t1 = t0 + .seconds(6)
    _ = session.adaptiveQualityController.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t1)
    XCTAssertTrue(session.adaptiveQualityController.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t1 + .seconds(2)))
    session.applyEffectiveStreamControlForTesting()
    XCTAssertEqual(session.appliedEncodingScale, 0.55, accuracy: 0.001)
    XCTAssertTrue(sentRequests.contains(.setScale(scale: 0.55)))

    let healthySnap = StreamQualitySnapshot(
      rttMs: 12,
      queueDelayMs: 4,
      jitterMs: 2,
      bitrateKbps: 18000,
      decodeFPS: 60,
      packetsInWindow: 40,
      recentDroppedFrames: 0,
      recentNeedsKeyframe: 0,
      recentRendererFlushes: 0,
      totalDroppedFrames: 5,
      totalStutterEvents: 5,
      pipThrottledFrames: 0,
      carrier: .quic,
      hostQuality: nil,
      adaptiveTierName: nil,
      isAdaptiveDegraded: true,
      appliedMaxBitrateBps: nil,
      isPiPPowerSaving: false,
      health: .good
    )
    var recoverAt = t1 + .seconds(4)
    for _ in 0..<4 {
      _ = session.adaptiveQualityController.evaluate(snapshot: healthySnap, dataSaverEnabled: false, now: recoverAt)
      recoverAt += .seconds(11)
      _ = session.adaptiveQualityController.evaluate(snapshot: healthySnap, dataSaverEnabled: false, now: recoverAt)
      recoverAt += .seconds(1)
    }
    session.applyEffectiveStreamControlForTesting()
    XCTAssertEqual(session.appliedEncodingScale, 1.0, accuracy: 0.001)
    XCTAssertTrue(sentRequests.contains(.setScale(scale: 1.0)))
    XCTAssertFalse(sentRequests.contains(where: { if case .resizeDisplay = $0 { true } else { false } }))

    // 2. Official 0.1.4 host: adaptive downgrade sends setMaxBitrate only, NEVER setScale or resizeDisplay
    let (legacySession, _) = try makeTestSession(tempDir: tempDir)
    var legacyRequests: [ControlRequest] = []
    legacySession.onControlRequestSentForTesting = { legacyRequests.append($0) }
    legacySession.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "Legacy", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    legacySession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    legacyRequests.removeAll()
    _ = legacySession.adaptiveQualityController.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t0)
    XCTAssertTrue(legacySession.adaptiveQualityController.evaluate(snapshot: severeSnap, dataSaverEnabled: false, now: t0 + .seconds(2)))
    legacySession.applyEffectiveStreamControlForTesting()
    XCTAssertTrue(legacyRequests.contains(.setMaxBitrate(bitrate: AdaptiveQualityTier.balanced.maxBitrateBps)))
    XCTAssertFalse(legacyRequests.contains(where: { if case .setScale = $0 { true } else { false } }))
    XCTAssertFalse(legacyRequests.contains(where: { if case .resizeDisplay = $0 { true } else { false } }))
  }

  // MARK: - 4. B6 Bidirectional Rich Clipboard Image

  func testRichClipboardImageEncodeSendAndReceive() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batcha-clipimg-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let (session, _) = try makeTestSession(tempDir: tempDir, clipboardImageAutoSyncEnabled: false)
    var sentRequests: [ControlRequest] = []
    var sentBlobs: [Blob] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }
    session.onBlobSentForTesting = { sentBlobs.append($0) }

    // Before richClipboard is advertised, setClipboardImage fails gracefully & fetch returns .unsupported
    session.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "Legacy", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    let unsupportedFetch = await session.fetchClipboardImageResult(timeout: .milliseconds(200))
    XCTAssertEqual(unsupportedFetch, .unsupported)

    let image = makeSolidImage(width: 64, height: 48, color: .systemRed)
    let unsupportedSend = await session.setClipboardImage(image)
    if case .success = unsupportedSend {
      XCTFail("Expected unsupported error on 0.1.4 host")
    }
    XCTAssertTrue(sentBlobs.isEmpty)

    // Enable richClipboard
    session.handleBottleMessageForTesting(HostFeature.encodeExtensionBottle([.richClipboard]))
    sentRequests.removeAll()
    sentBlobs.removeAll()

    // Phone -> Mac image write
    let sendResult = await session.setClipboardImage(image)
    let info = try sendResult.get()
    XCTAssertTrue(TransferID.isValid(info.id))
    XCTAssertLessThanOrEqual(Int(info.size), Relay.clientBlobLimit)
    XCTAssertEqual(sentRequests.first, .setClipboardImage(image: info))
    guard case .clipboardImage(let blobID, let blobData)? = sentBlobs.first else {
      return XCTFail("Expected Blob.clipboardImage to be emitted")
    }
    XCTAssertEqual(blobID, info.id)
    XCTAssertEqual(blobData.count, Int(info.size))

    // Mac -> Phone fetch
    let remotePNG = try XCTUnwrap(makeSolidImage(width: 32, height: 32, color: .systemGreen).pngData())
    let remoteInfo = ClipboardImageInfo(
      id: "mac-img-01",
      mime: "image/png",
      size: UInt32(remotePNG.count),
      width: 32,
      height: 32
    )
    let fetchTask = Task {
      await session.fetchClipboardImageResult(timeout: .seconds(2))
    }
    await Task.yield()
    XCTAssertTrue(sentRequests.contains(.fetchClipboardImage))
    session.handleControlResponseForTesting(.clipboardImage(image: remoteInfo))
    session.handleBlobForTesting(.clipboardImage(id: "mac-img-01", data: remotePNG))
    let fetchOutcome = await fetchTask.value
    guard case .received(let receivedImage?) = fetchOutcome else {
      return XCTFail("Expected received remote clipboard image")
    }
    XCTAssertEqual(receivedImage.info, remoteInfo)
    XCTAssertEqual(receivedImage.data, remotePNG)
    XCTAssertEqual(session.remoteClipboardImage, receivedImage)

    // Nil clipboardImage clears cache
    session.handleControlResponseForTesting(.clipboardImage(image: nil))
    XCTAssertNil(session.remoteClipboardImage)
  }

  // MARK: - 5. B6 Bidirectional File Transfer Unit Lifecycle

  func testUploadAndDownloadLifecycleAndErrorHandling() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batcha-xfer-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let (session, fileService) = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    var sentBlobs: [Blob] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }
    session.onBlobSentForTesting = { sentBlobs.append($0) }

    session.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "BatchA", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    session.handleBottleMessageForTesting(HostFeature.encodeExtensionBottle([.fileTransfer]))
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )

    // Create a ~600 KB local file (> 2 * 256 KiB chunks)
    let payloadSize = (256 << 10) * 2 + 4096
    let sampleBytes = Data((0..<payloadSize).map { UInt8($0 & 0xFF) })
    let expectedSHA = SHA256.hash(data: sampleBytes).map { String(format: "%02x", $0) }.joined()
    let localFileURL = tempDir.appendingPathComponent("archive.bin")
    try sampleBytes.write(to: localFileURL)

    let staged = try fileService.stageImportedFile(from: localFileURL)
    let uploadID = try fileService.startUpload(for: staged, session: session)

    // Wait for fileTransferStart
    try await waitUntil(timeout: 3) {
      sentRequests.contains(where: { if case .fileTransferStart = $0 { true } else { false } })
    }
    session.handleControlResponseForTesting(.fileTransferAck(id: uploadID, accepted: true, reason: nil))

    // Wait for fileTransferFinish
    try await waitUntil(timeout: 3) {
      sentRequests.contains(where: { if case .fileTransferFinish(let id, _) = $0, id == uploadID { true } else { false } })
    }
    XCTAssertEqual(sentBlobs.count, 3)
    session.handleControlResponseForTesting(
      .fileTransferCompleted(id: uploadID, savedPath: "/Users/test/Downloads/Veil/archive.bin", sha256: expectedSHA)
    )

    try await waitUntil(timeout: 3) {
      guard let record = fileService.transfers.first(where: { $0.id == uploadID }) else { return false }
      if case .completed(let savedPath, _, let sha) = record.phase {
        return savedPath == "/Users/test/Downloads/Veil/archive.bin" && sha == expectedSHA
      }
      return false
    }

    // Download failure on checksum mismatch deletes temp file and marks failed
    let badDownloadInfo = FileTransferInfo(
      id: "hf-badsha",
      name: "bad.bin",
      size: 5,
      mime: "application/octet-stream",
      sha256: nil,
      chunkSize: UInt32(Relay.defaultFileChunkSize)
    )
    session.handleControlResponseForTesting(.hostFiles(files: [badDownloadInfo]))
    XCTAssertEqual(fileService.hostFiles, [badDownloadInfo])
    try fileService.requestHostFileDownload(badDownloadInfo, session: session)
    session.handleControlResponseForTesting(.fileTransferStart(file: badDownloadInfo))
    session.handleBlobForTesting(.fileChunk(transferID: "hf-badsha", chunkIndex: 0, data: Data([1, 2, 3, 4, 5])))
    session.handleControlResponseForTesting(
      .fileTransferCompleted(id: "hf-badsha", savedPath: nil, sha256: String(repeating: "0", count: 64))
    )

    try await waitUntil(timeout: 3) {
      guard let record = fileService.transfers.first(where: { $0.id == "hf-badsha" }) else { return false }
      if case .failed = record.phase { return true }
      return false
    }

    // Upload rejection (accepted: false)
    sentRequests.removeAll()
    let rejectedID = try fileService.startUpload(for: staged, session: session)
    try await waitUntil(timeout: 3) {
      sentRequests.contains(where: { if case .fileTransferStart(let f) = $0, f.id == rejectedID { true } else { false } })
    }
    session.handleControlResponseForTesting(
      .fileTransferAck(id: rejectedID, accepted: false, reason: "too many concurrent transfers")
    )
    try await waitUntil(timeout: 3) {
      guard let record = fileService.transfers.first(where: { $0.id == rejectedID }) else { return false }
      if case .failed(let reason) = record.phase {
        return reason.contains("过多")
      }
      return false
    }

    // Mid-upload cancellation emits fileTransferCancel and marks .cancelled
    sentRequests.removeAll()
    let cancelID = try fileService.startUpload(for: staged, session: session)
    try await waitUntil(timeout: 3) {
      sentRequests.contains(where: { if case .fileTransferStart(let f) = $0, f.id == cancelID { true } else { false } })
    }
    fileService.cancelTransfer(id: cancelID, session: session)
    XCTAssertTrue(sentRequests.contains(.fileTransferCancel(id: cancelID)))
    let cancelledRecord = try XCTUnwrap(fileService.transfers.first(where: { $0.id == cancelID }))
    XCTAssertEqual(cancelledRecord.phase, .cancelled)

    // Size limit > 512 MiB rejected cleanly
    let oversizedInfo = FileTransferInfo(
      id: "hf-huge",
      name: "huge.iso",
      size: Relay.maxFileTransferSize + 1,
      chunkSize: UInt32(Relay.defaultFileChunkSize)
    )
    XCTAssertThrowsError(try fileService.requestHostFileDownload(oversizedInfo, session: session))
  }

  // MARK: - 6. Real Loopback PinnaceCore QUIC End-to-End Batch A Test

  func testRealLoopbackQuicBatchAClipboardImageAndBidirectionalFileTransfer() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batcha-quic-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let host = try await BatchAMockHost(advertiseBatchA: true)
    let downloadPayload = Data("hello-from-mac-batch-a-download-stream".utf8)
    let downloadSHA = SHA256.hash(data: downloadPayload).map { String(format: "%02x", $0) }.joined()
    await host.registerOfferedFile(id: "hf-doc-1", name: "notes.txt", data: downloadPayload, mime: "text/plain")
    await host.start()

    let (session, fileService) = try makeTestSession(tempDir: tempDir)
    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.quicbatcha.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    _ = trustStore

    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: host.port)],
      expectedHostKey: host.hostKey,
      viewportSize: DisplaySize(width: 393, height: 852)
    )

    try await waitUntil(timeout: 5) {
      session.state == .streaming
        && session.supportsDynamicStreamControl
        && session.supportsRichClipboard
        && session.supportsFileTransfer
        && session.hasReceivedHostFeaturesExtension
    }

    // 1. Send PiP dynamic FPS over real QUIC
    session.setPictureInPicturePowerSave(true)
    try await waitUntil(timeout: 3) {
      let reqs = await host.receivedRequests
      return reqs.contains(.setMaxFPS(fps: 1))
    }
    session.setPictureInPicturePowerSave(false)

    // 2. Send client -> host Blob.clipboardImage over real QUIC
    let img = makeSolidImage(width: 24, height: 24, color: .systemOrange)
    let imgInfo = try await session.setClipboardImage(img).get()
    try await waitUntil(timeout: 3) {
      let blobs = await host.receivedBlobs
      return blobs.contains(where: {
        if case .clipboardImage(let id, let data) = $0 {
          return id == imgInfo.id && data.count == Int(imgInfo.size)
        }
        return false
      })
    }

    // 3. Upload a >256 KiB file from phone -> Mac over real QUIC
    let uploadData = Data((0..<(300 << 10)).map { UInt8(($0 * 7) & 0xFF) })
    let uploadSHA = SHA256.hash(data: uploadData).map { String(format: "%02x", $0) }.joined()
    let uploadFileURL = tempDir.appendingPathComponent("upload-test.bin")
    try uploadData.write(to: uploadFileURL)
    let staged = try fileService.stageImportedFile(from: uploadFileURL)
    let uploadID = try fileService.startUpload(for: staged, session: session)

    try await waitUntil(timeout: 5) {
      guard let rec = fileService.transfers.first(where: { $0.id == uploadID }) else { return false }
      if case .completed(_, _, let sha) = rec.phase {
        return sha == uploadSHA
      }
      return false
    }

    // 4. Refresh host files and download from Mac -> phone over real QUIC
    session.fetchHostFiles()
    try await waitUntil(timeout: 3) {
      fileService.hostFiles.contains(where: { $0.id == "hf-doc-1" })
    }
    let offered = try XCTUnwrap(fileService.hostFiles.first(where: { $0.id == "hf-doc-1" }))
    try fileService.requestHostFileDownload(offered, session: session)

    try await waitUntil(timeout: 5) {
      guard let rec = fileService.transfers.first(where: { $0.id == "hf-doc-1" }) else { return false }
      if case .completed(_, let localURL?, let sha) = rec.phase {
        let diskData = try? Data(contentsOf: localURL)
        return diskData == downloadPayload && sha == downloadSHA
      }
      return false
    }

    session.disconnect()
    await host.stop()
  }

  func testRealLoopbackQuicOfficial014HostIgnoresBottleAndStaysCompatible() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-batcha-legacy-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let host = try await BatchAMockHost(advertiseBatchA: false)
    await host.start()

    let (session, _) = try makeTestSession(tempDir: tempDir)
    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: host.port)],
      expectedHostKey: host.hostKey,
      viewportSize: DisplaySize(width: 393, height: 852)
    )

    try await waitUntil(timeout: 5) {
      let bottles = await host.receivedBottles
      return session.state == .streaming && bottles.contains(Relay.extensionProbeText)
    }

    XCTAssertFalse(session.supportsDynamicStreamControl)
    XCTAssertFalse(session.supportsRichClipboard)
    XCTAssertFalse(session.supportsFileTransfer)

    session.setPictureInPicturePowerSave(true)
    try await Task.sleep(for: .milliseconds(150))
    let reqs = await host.receivedRequests
    let blobs = await host.receivedBlobs
    XCTAssertTrue(blobs.isEmpty)
    XCTAssertFalse(reqs.contains(where: {
      switch $0 {
      case .setMaxFPS, .setScale, .subscribeClipboardImage, .subscribeHostFiles, .fetchClipboardImage, .fetchHostFiles:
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
