import CoreMedia
import CoreVideo
import Foundation
import PinnaceProtocol
import UIKit
import VideoToolbox
@testable import PinnaceClient

/// Synthetic VideoToolbox encoder producing valid HEVC & H.264 `VideoPacket`s for unit and loopback tests.
final class TestVideoEncoder: @unchecked Sendable {
  private let codec: VideoCodec
  private let width: Int
  private let height: Int
  private var session: VTCompressionSession?
  private var sequence: UInt32 = 0

  init(codec: VideoCodec, width: Int = 320, height: Int = 240) throws {
    self.codec = codec
    self.width = width
    self.height = height
    var sessionOut: VTCompressionSession?
    let cmCodec: CMVideoCodecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
    let status = VTCompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      width: Int32(width),
      height: Int32(height),
      codecType: cmCodec,
      encoderSpecification: nil,
      imageBufferAttributes: nil,
      compressedDataAllocator: nil,
      outputCallback: nil,
      refcon: nil,
      compressionSessionOut: &sessionOut
    )
    guard status == noErr, let created = sessionOut else {
      throw NSError(domain: "TestVideoEncoder", code: Int(status))
    }
    VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
    VTSessionSetProperty(
      created,
      key: kVTCompressionPropertyKey_ProfileLevel,
      value: codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel
    )
    VTCompressionSessionPrepareToEncodeFrames(created)
    self.session = created
  }

  deinit {
    if let session {
      VTCompressionSessionInvalidate(session)
    }
  }

  func encodeFrame(luma: UInt8, forceKeyframe: Bool) throws -> VideoPacket {
    guard let session else {
      throw NSError(domain: "TestVideoEncoder", code: -1)
    }
    let pixelBuffer = try makePixelBuffer(luma: luma)

    var resultSample: CMSampleBuffer?
    let props: CFDictionary? = forceKeyframe
      ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
      : nil
    let pts = CMTime(value: Int64(sequence), timescale: 30)
    let status = VTCompressionSessionEncodeFrame(
      session,
      imageBuffer: pixelBuffer,
      presentationTimeStamp: pts,
      duration: CMTime(value: 1, timescale: 30),
      frameProperties: props,
      infoFlagsOut: nil
    ) { status, _, sampleBuffer in
      if status == noErr {
        resultSample = sampleBuffer
      }
    }
    guard status == noErr else {
      throw NSError(domain: "TestVideoEncoder", code: Int(status))
    }
    VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    guard let sample = resultSample, let packet = packetFromSample(sample) else {
      throw NSError(domain: "TestVideoEncoder", code: -2)
    }
    return packet
  }

  private func makePixelBuffer(luma: UInt8) throws -> CVPixelBuffer {
    var pixelBufferOut: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault,
      width,
      height,
      kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
      nil,
      &pixelBufferOut
    )
    guard status == kCVReturnSuccess, let buffer = pixelBufferOut else {
      throw NSError(domain: "TestPixelEncoder", code: Int(status))
    }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

    if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
      let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
      let yRows = CVPixelBufferGetHeightOfPlane(buffer, 0)
      for row in 0..<yRows {
        let pattern: UInt8 = (row / 24) % 2 == 0 ? luma : UInt8(max(16, Int(luma) - 40))
        memset(yBase.advanced(by: row * yStride), Int32(pattern), width)
      }
    }
    if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
      let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
      let uvRows = CVPixelBufferGetHeightOfPlane(buffer, 1)
      memset(uvBase, 128, uvStride * uvRows)
    }
    return buffer
  }

  private func packetFromSample(_ sample: CMSampleBuffer) -> VideoPacket? {
    guard let dataBuffer = sample.dataBuffer,
          let format = sample.formatDescription
    else { return nil }
    var length = 0
    var pointer: UnsafeMutablePointer<Int8>?
    guard CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
          let pointer
    else { return nil }
    let rawData = Data(bytes: pointer, count: length)
    let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
    let isKeyframe = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) != true

    var nalUnits = Data()
    if isKeyframe {
      var count = 0
      if codec == .hevc {
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
          format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
          parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
        )
      } else {
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
          parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
        )
      }
      for index in 0..<count {
        var psPointer: UnsafePointer<UInt8>?
        var psSize = 0
        if codec == .hevc {
          CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            format, parameterSetIndex: index, parameterSetPointerOut: &psPointer, parameterSetSizeOut: &psSize,
            parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
          )
        } else {
          CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: index, parameterSetPointerOut: &psPointer, parameterSetSizeOut: &psSize,
            parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
          )
        }
        guard let psPointer else { continue }
        var bigLen = UInt32(psSize).bigEndian
        Swift.withUnsafeBytes(of: &bigLen) { nalUnits.append(contentsOf: $0) }
        nalUnits.append(psPointer, count: psSize)
      }
    }
    nalUnits.append(rawData)

    let seq = sequence
    sequence &+= 1
    return VideoPacket(
      keyframe: isKeyframe,
      sequence: seq,
      sentAt: clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000,
      nalUnits: nalUnits
    )
  }
}

/// Decodes `CMSampleBuffer` via `VTDecompressionSession` to prove VideoToolbox accepts parsed packets.
final class TestPixelDecoder {
  private var session: VTDecompressionSession?

  init(formatDescription: CMVideoFormatDescription) throws {
    var sessionOut: VTDecompressionSession?
    let attrs: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
    ]
    let status = VTDecompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      formatDescription: formatDescription,
      decoderSpecification: nil,
      imageBufferAttributes: attrs as CFDictionary,
      outputCallback: nil,
      decompressionSessionOut: &sessionOut
    )
    guard status == noErr, let session = sessionOut else {
      throw NSError(domain: "TestPixelDecoder", code: Int(status))
    }
    self.session = session
  }

  deinit {
    if let session {
      VTDecompressionSessionInvalidate(session)
    }
  }

  func decode(_ sampleBuffer: CMSampleBuffer) throws -> CVPixelBuffer {
    guard let session else {
      throw NSError(domain: "TestPixelDecoder", code: -1)
    }
    var decodedBuffer: CVPixelBuffer?
    var flagsOut = VTDecodeInfoFlags()
    let decodeStatus = VTDecompressionSessionDecodeFrame(
      session,
      sampleBuffer: sampleBuffer,
      flags: [],
      infoFlagsOut: &flagsOut
    ) { status, _, imageBuffer, _, _ in
      if status == noErr {
        decodedBuffer = imageBuffer
      }
    }
    guard decodeStatus == noErr else {
      throw NSError(domain: "TestPixelDecoder", code: Int(decodeStatus))
    }
    VTDecompressionSessionWaitForAsynchronousFrames(session)
    guard let decodedBuffer else {
      throw NSError(domain: "TestPixelDecoder", code: -2)
    }
    return decodedBuffer
  }

  static func decode(_ sampleBuffer: CMSampleBuffer) throws -> CVPixelBuffer {
    guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else {
      throw NSError(domain: "TestPixelDecoder", code: -1)
    }
    let decoder = try TestPixelDecoder(formatDescription: format)
    return try decoder.decode(sampleBuffer)
  }
}

/// Real `PinnaceListenerAdapter` loopback host speaking `v0.1.4` pure-Swift CBOR (`RelayFrame.controlPayload` + `ControlRequest.decode`).
actor MockPinnaceHost {
  let identity: TransportIdentity
  let hostKey: String
  let port: UInt16
  let pairingCode: String
  let password: String
  let videoCodec: VideoCodec
  let failAppPaths: [String: String]
  let customLauncherContents: LauncherContents?

  private var listener: PinnaceListenerAdapter?
  private var acceptTask: Task<Void, Never>?
  private var approvedKeys: Set<String> = []
  private var activeConnections: [any PinnaceConnectionProtocol] = []

  private(set) var receivedInputs: [InputEvent] = []
  private(set) var receivedTexts: [String] = []
  private(set) var openedAppPaths: [String] = []
  private(set) var resizedDisplays: [DisplaySize] = []
  private(set) var receivedReports: [ReceiverReport] = []

  init(
    pairingCode: String = "482910",
    password: String = "secret123",
    videoCodec: VideoCodec = .hevc,
    failAppPaths: [String: String] = [:],
    customLauncherContents: LauncherContents? = nil
  ) async throws {
    self.identity = try TransportIdentity.generate()
    self.hostKey = identity.key
    self.pairingCode = pairingCode
    self.password = password
    self.videoCodec = videoCodec
    self.failAppPaths = failAppPaths
    self.customLauncherContents = customLauncherContents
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
          await handleConnection(conn)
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
      let peerKey = conn.peerKey()
      try? await conn.send(frame: TransportFrame(channel: .bottle, payload: Data("BN · MockHost v0.1.4".utf8)))

      var isAdmitted = approvedKeys.contains(peerKey)
      if isAdmitted {
        conn.admit()
        await sendControl(.hello(host: hostInfo()), over: conn)
      } else {
        await sendControl(.pairingRequired, over: conn)
      }

      var currentRound = 0
      var phoneCommitment: Data?
      var hostNonce: Data?
      var codePassed = false
      let encoder = try? TestVideoEncoder(codec: videoCodec, width: 320, height: 240)

      while !Task.isCancelled {
        guard let frame = try? await conn.recv() else { break }
        switch frame.channel {
        case .control:
          guard let req = try? ControlRequest.decode(frame.payload) else { continue }
          switch req {
          case .requestCode:
            await sendControl(.enterCode, over: conn)

          case .passkeyCommit(let round, let commitment):
            guard round == currentRound,
                  let bit = Passkey.bit(round, of: pairingCode)
            else {
              await sendControl(.codeRejected(reason: .wrong), over: conn)
              currentRound = 0
              phoneCommitment = nil
              hostNonce = nil
              continue
            }
            phoneCommitment = commitment
            let nonce = Pairing.random(count: Passkey.nonceLength)
            hostNonce = nonce
            let hostCommit = Passkey.commitment(
              role: .host,
              ownKey: hostKey,
              peerKey: peerKey,
              round: round,
              nonce: nonce,
              bit: bit
            )
            await sendControl(.passkeyCommit(round: round, commitment: hostCommit), over: conn)

          case .passkeyReveal(let round, let nonce):
            guard round == currentRound,
                  let commit = phoneCommitment,
                  let hNonce = hostNonce,
                  let bit = Passkey.bit(round, of: pairingCode),
                  Passkey.opens(
                    commit,
                    by: .phone,
                    ownKey: hostKey,
                    peerKey: peerKey,
                    round: round,
                    nonce: nonce,
                    bit: bit
                  )
            else {
              await sendControl(.codeRejected(reason: .wrong), over: conn)
              currentRound = 0
              phoneCommitment = nil
              hostNonce = nil
              continue
            }
            await sendControl(.passkeyReveal(round: round, nonce: hNonce), over: conn)
            if round + 1 >= Passkey.rounds {
              codePassed = true
              let user = MacUser(name: "Mock User", picture: nil, computerName: "Mock MacBook Pro")
              await sendControl(.passwordRequired(user: user), over: conn)
            } else {
              currentRound += 1
              phoneCommitment = nil
              hostNonce = nil
            }

          case .authenticate(let suppliedPassword, _):
            guard codePassed else { continue }
            if suppliedPassword == password {
              approvedKeys.insert(peerKey)
              isAdmitted = true
              conn.admit()
              await sendControl(.hello(host: hostInfo()), over: conn)
            } else {
              await sendControl(.passwordRejected, over: conn)
            }

          case .fetchPreview:
            guard isAdmitted else { continue }
            let jpeg = Self.makePreviewJPEG()
            try? await conn.send(frame: TransportFrame(channel: .blob, payload: Blob.preview(jpeg: jpeg).encode()))

          case .beginSession(let options, _):
            guard isAdmitted else { continue }
            guard options.videoCodecs.contains(.hevc), options.audioCodecs.contains(.aacELD) else {
              await sendControl(.sessionFailed(message: "Unsupported codecs"), over: conn)
              continue
            }
            conn.enterSession()
            let size = DisplaySize(width: 320, height: 240)
            await sendControl(.sessionReady(display: size, videoCodec: videoCodec, audioCodec: .aacELD), over: conn)
            await sendControl(.controller(.you, showsWindow: false), over: conn)
            if let packet = try? encoder?.encodeFrame(luma: 180, forceKeyframe: true) {
              try? await conn.send(frame: TransportFrame(channel: .video, payload: packet.encode()))
            }

          case .fetchLauncher:
            let contents: LauncherContents
            if let customLauncherContents {
              contents = customLauncherContents
            } else {
              let dock = [
                DockApp(path: "/System/Applications/Notes.app", name: "Notes", isRunning: false, badge: nil),
                DockApp(path: "/Applications/Safari.app", name: "Safari", isRunning: true, badge: nil),
              ]
              contents = LauncherContents(windows: [], dock: dock, apps: [], notice: nil)
            }
            await sendControl(.launcher(contents: contents), over: conn)
            let png = Self.makeIconPNG()
            let firstIconPath = contents.dock.first?.path ?? contents.apps.first?.path ?? "/System/Applications/Notes.app"
            try? await conn.send(
              frame: TransportFrame(
                channel: .blob,
                payload: Blob.appIcon(path: firstIconPath, png: png).encode()
              )
            )

          case .openApp(let path):
            openedAppPaths.append(path)
            if let failReason = failAppPaths[path] {
              await sendControl(.launchFailed(message: failReason), over: conn)
            } else {
              await sendControl(.launched, over: conn)
              if let packet = try? encoder?.encodeFrame(luma: 90, forceKeyframe: true) {
                try? await conn.send(frame: TransportFrame(channel: .video, payload: packet.encode()))
              }
            }

          case .showWindow:
            await sendControl(.launched, over: conn)
            if let packet = try? encoder?.encodeFrame(luma: 90, forceKeyframe: true) {
              try? await conn.send(frame: TransportFrame(channel: .video, payload: packet.encode()))
            }

          case .resizeDisplay(let size):
            resizedDisplays.append(size)
            await sendControl(.display(size), over: conn)

          case .text(let value):
            receivedTexts.append(value)

          case .requestKeyframe:
            if let packet = try? encoder?.encodeFrame(luma: 150, forceKeyframe: true) {
              try? await conn.send(frame: TransportFrame(channel: .video, payload: packet.encode()))
            }

          default:
            break
          }

        case .input:
          if let event = try? InputEvent(frame.payload) {
            receivedInputs.append(event)
          }

        case .report:
          if let report = try? ReceiverReport(frame.payload) {
            receivedReports.append(report)
          }

        default:
          break
        }
      }
    }
  }

  private func hostInfo() -> HostInfo {
    HostInfo(
      computerName: "Mock MacBook Pro",
      platform: .macos,
      features: [.launcher, .textInput, .unlock],
      controller: nil,
      locked: nil
    )
  }

  private static func makeIconPNG() -> Data {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
    return renderer.pngData { ctx in
      UIColor.systemYellow.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    }
  }

  private static func makePreviewJPEG() -> Data {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 200))
    return renderer.jpegData(withCompressionQuality: 0.7) { ctx in
      UIColor.systemBlue.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
    }
  }
}
