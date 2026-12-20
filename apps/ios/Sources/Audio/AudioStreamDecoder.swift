import AudioToolbox
import AVFoundation
import Foundation
import os
import PinnaceProtocol

private let streamDecoderLog = Logger(subsystem: "com.veil.client", category: "AudioDecoder")

/// Unified zero-allocation multi-codec audio decoder supporting:
/// - Framed `AudioPacket` streams (`0x5041` "PA" magic): `.pcmInt16LE` (5 ms 240f / 20 ms 960f, 0 dB direct), `.opus` (10 ms 480f,
///   cookieless CoreAudio `kAudioFormatOpus`), and `.aacELD`, with strict `generation` isolation, `.silence`, and
///   `.discontinuity` state transitions.
/// - Legacy v0.1.4 unframed raw AAC-ELD frames and empty `Data()` silence markers for 100% backward compatibility.
final class AudioStreamDecoder {
  enum DecoderError: Error, Equatable, CustomStringConvertible {
    case formatUnavailable
    case opusConverterUnavailable(OSStatus)
    case opusDecodeFailed(OSStatus)
    case malformedPacket(String)
    case packetTooLarge(Int)
    case frameCountExceedsCapacity(Int)

    var description: String {
      switch self {
      case .formatUnavailable: "无法创建音频解码输出格式"
      case .opusConverterUnavailable(let status): "Opus 解码器创建失败 (\(status))"
      case .opusDecodeFailed(let status): "Opus 解码失败 (\(status))"
      case .malformedPacket(let detail): "音频数据包格式无效：\(detail)"
      case .packetTooLarge(let count): "音频数据包过大 (\(count) 字节)"
      case .frameCountExceedsCapacity(let frames): "音频帧数超出缓冲区容量 (\(frames))"
      }
    }
  }

  enum DecodeOutcome: Equatable {
    case pcm(
      frameCount: Int,
      codec: AudioWireCodec,
      isFramed: Bool,
      sequence: UInt32?,
      sentAtUs: UInt64?,
      captureDelayUs: UInt32?,
      discontinuity: Bool,
      generation: UInt8?
    )
    case silence(isFramed: Bool, sequence: UInt32?, generation: UInt8?)
    case ignoredStaleGeneration(received: UInt8?, expected: UInt8)
    case emptyOutput
  }

  static let sampleRate: Double = 48_000
  static let channelCount: AVAudioChannelCount = 2
  static let maxFrameCapacity: Int = 1920
  static let maxPacketBytes: Int = AACELDDecoder.maxPacketBytes
  /// Apple QA1317 non-EOF status telling `AudioConverterFillComplexBuffer` no further packets are queued right now
  /// without flushing decoder priming/overlap history as end-of-stream.
  private static let noMoreDataStatus: OSStatus = 1

  private struct OpusInputContext {
    let baseAddress: UnsafeRawPointer?
    let byteCount: Int
    var consumed: Bool
    let packetDescription: UnsafeMutablePointer<AudioStreamPacketDescription>
  }

  /// Pre-allocated planar output buffers read directly by `SessionAudioPlayer` and `AdaptiveAudioJitterBuffer`.
  let planarLeft: UnsafeMutablePointer<Float>
  let planarRight: UnsafeMutablePointer<Float>

  private let interleavedScratch: AVAudioPCMBuffer
  private let planarOpusScratch: AVAudioPCMBuffer
  private let opusPacketDescription: UnsafeMutablePointer<AudioStreamPacketDescription>

  private var aacELDDecoder: AACELDDecoder?
  private var opusConverter: AudioConverterRef?
  private var opusUsesPlanarOutput: Bool = false

  private(set) var activeConfig: AudioStreamConfig?
  private(set) var expectedGeneration: UInt8?
  private(set) var activeCodec: AudioWireCodec?
  private var pendingGenerationDiscontinuity: Bool = false

  init() throws {
    guard let interleavedFmt = AACELDDecoder.pcmFormat,
          let interleavedBuf = AVAudioPCMBuffer(
            pcmFormat: interleavedFmt,
            frameCapacity: AVAudioFrameCount(Self.maxFrameCapacity)
          ),
          let planarFmt = AVAudioFormat(
            standardFormatWithSampleRate: Self.sampleRate,
            channels: Self.channelCount
          ),
          let planarBuf = AVAudioPCMBuffer(
            pcmFormat: planarFmt,
            frameCapacity: AVAudioFrameCount(Self.maxFrameCapacity)
          )
    else {
      throw DecoderError.formatUnavailable
    }

    self.interleavedScratch = interleavedBuf
    self.planarOpusScratch = planarBuf
    self.planarLeft = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxFrameCapacity)
    self.planarLeft.initialize(repeating: 0, count: Self.maxFrameCapacity)
    self.planarRight = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxFrameCapacity)
    self.planarRight.initialize(repeating: 0, count: Self.maxFrameCapacity)
    self.opusPacketDescription = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
    self.opusPacketDescription.initialize(to: AudioStreamPacketDescription(
      mStartOffset: 0,
      mVariableFramesInPacket: 480,
      mDataByteSize: 0
    ))
  }

  deinit {
    if let opusConverter {
      AudioConverterDispose(opusConverter)
    }
    opusPacketDescription.deinitialize(count: 1)
    opusPacketDescription.deallocate()
    planarLeft.deinitialize(count: Self.maxFrameCapacity)
    planarLeft.deallocate()
    planarRight.deinitialize(count: Self.maxFrameCapacity)
    planarRight.deallocate()
  }

  func applyConfig(_ config: AudioStreamConfig) {
    let previousCodec = activeCodec ?? activeConfig?.codec
    let previousExpectedGen = expectedGeneration
    activeConfig = config
    expectedGeneration = config.generation
    if previousExpectedGen != config.generation {
      pendingGenerationDiscontinuity = true
    }
    if let previousCodec, previousCodec != config.codec {
      resetConverters()
    }
    activeCodec = config.codec
  }

  /// Updates metadata (e.g. `muteHostAudio`, `capturePath`) on a zero-glitch switch without touching decoder state.
  func updateConfigMetadataWithoutReset(_ config: AudioStreamConfig) {
    let previousExpectedGen = expectedGeneration
    activeConfig = config
    expectedGeneration = config.generation
    if previousExpectedGen != config.generation {
      pendingGenerationDiscontinuity = true
    }
  }

  func clearConfig() {
    activeConfig = nil
    expectedGeneration = nil
    activeCodec = nil
    pendingGenerationDiscontinuity = false
    resetConverters()
  }

  func reset() {
    resetConverters()
  }

  private func resetConverters() {
    aacELDDecoder?.reset()
    if let opusConverter {
      AudioConverterReset(opusConverter)
    }
  }

  func decode(_ rawData: Data) throws -> DecodeOutcome {
    if rawData.isEmpty {
      if let expected = expectedGeneration, activeConfig?.profile != .legacyAACELD {
        return .ignoredStaleGeneration(received: nil, expected: expected)
      }
      aacELDDecoder?.reset()
      return .silence(isFramed: false, sequence: nil, generation: nil)
    }
    guard rawData.count <= Self.maxPacketBytes else {
      throw DecoderError.packetTooLarge(rawData.count)
    }

    if AudioPacket.hasMagicHeader(rawData) {
      let packet: AudioPacket
      do {
        packet = try AudioPacket(rawData)
      } catch {
        throw DecoderError.malformedPacket("AudioPacket 解包失败")
      }

      if let expected = expectedGeneration, packet.generation != expected {
        return .ignoredStaleGeneration(received: packet.generation, expected: expected)
      }

      if packet.flags.contains(.silence) {
        resetConverters()
        return .silence(isFramed: true, sequence: packet.sequence, generation: packet.generation)
      }

      let consumedGenerationDiscontinuity = pendingGenerationDiscontinuity
      pendingGenerationDiscontinuity = false
      let isDiscontinuity = packet.flags.contains(.discontinuity)
        || consumedGenerationDiscontinuity
        || (activeCodec != nil && activeCodec != packet.codec)
      if isDiscontinuity {
        resetConverters()
      }
      activeCodec = packet.codec

      let sampleFrames = Int(packet.sampleFrames)
      guard sampleFrames > 0, sampleFrames <= Self.maxFrameCapacity else {
        throw DecoderError.frameCountExceedsCapacity(sampleFrames)
      }

      let decodedFrames: Int
      switch packet.codec {
      case .pcmInt16LE:
        decodedFrames = try decodePCMInt16LE(
          packet.payload,
          sampleFrames: sampleFrames,
          channels: Int(packet.channels)
        )
      case .opus:
        decodedFrames = try decodeOpus(packet.payload, expectedFrames: sampleFrames)
      case .aacELD:
        decodedFrames = try decodeAACELD(packet.payload)
      }

      guard decodedFrames > 0 else {
        return .emptyOutput
      }
      return .pcm(
        frameCount: decodedFrames,
        codec: packet.codec,
        isFramed: true,
        sequence: packet.sequence,
        sentAtUs: packet.sentAtUs,
        captureDelayUs: packet.captureDelayUs,
        discontinuity: isDiscontinuity,
        generation: packet.generation
      )
    }

    // Legacy v0.1.4 unframed raw AAC-ELD frame.
    if let expected = expectedGeneration, activeConfig?.profile != .legacyAACELD {
      return .ignoredStaleGeneration(received: nil, expected: expected)
    }
    if activeCodec != nil && activeCodec != .aacELD {
      resetConverters()
    }
    activeCodec = .aacELD
    let decodedFrames = try decodeAACELD(rawData)
    guard decodedFrames > 0 else {
      return .emptyOutput
    }
    return .pcm(
      frameCount: decodedFrames,
      codec: .aacELD,
      isFramed: false,
      sequence: nil,
      sentAtUs: nil,
      captureDelayUs: nil,
      discontinuity: false,
      generation: nil
    )
  }

  // MARK: - Codec Implementations

  private func decodePCMInt16LE(_ payload: Data, sampleFrames: Int, channels: Int) throws -> Int {
    guard channels == 1 || channels == 2 else {
      throw DecoderError.malformedPacket("unsupported PCM channel count \(channels)")
    }
    let expectedBytes = sampleFrames * channels * MemoryLayout<Int16>.size
    guard payload.count == expectedBytes else {
      throw DecoderError.malformedPacket("PCM byte length mismatch \(payload.count) != \(expectedBytes)")
    }
    let scale: Float = 1.0 / 32_768.0
    payload.withUnsafeBytes { raw in
      if channels == 2 {
        for frame in 0..<sampleFrames {
          let offset = frame * 4
          let rawL = raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
          let rawR = raw.loadUnaligned(fromByteOffset: offset + 2, as: UInt16.self)
          planarLeft[frame] = Float(Int16(bitPattern: UInt16(littleEndian: rawL))) * scale
          planarRight[frame] = Float(Int16(bitPattern: UInt16(littleEndian: rawR))) * scale
        }
      } else {
        for frame in 0..<sampleFrames {
          let rawSample = raw.loadUnaligned(fromByteOffset: frame * 2, as: UInt16.self)
          let sample = Float(Int16(bitPattern: UInt16(littleEndian: rawSample))) * scale
          planarLeft[frame] = sample
          planarRight[frame] = sample
        }
      }
    }
    return sampleFrames
  }

  private func ensureOpusConverter() throws -> AudioConverterRef {
    if let opusConverter {
      return opusConverter
    }

    var inputASBD = AudioStreamBasicDescription(
      mSampleRate: Self.sampleRate,
      mFormatID: kAudioFormatOpus,
      mFormatFlags: 0,
      mBytesPerPacket: 0,
      mFramesPerPacket: 480,
      mBytesPerFrame: 0,
      mChannelsPerFrame: Self.channelCount,
      mBitsPerChannel: 0,
      mReserved: 0
    )

    var planarASBD = planarOpusScratch.format.streamDescription.pointee
    var created: AudioConverterRef?
    var status = AudioConverterNew(&inputASBD, &planarASBD, &created)
    if status == noErr, let created {
      opusConverter = created
      opusUsesPlanarOutput = true
      streamDecoderLog.notice("Created cookieless kAudioFormatOpus decoder (planar Float32 48kHz)")
      return created
    }

    var interleavedASBD = interleavedScratch.format.streamDescription.pointee
    created = nil
    status = AudioConverterNew(&inputASBD, &interleavedASBD, &created)
    guard status == noErr, let created else {
      throw DecoderError.opusConverterUnavailable(status)
    }
    opusConverter = created
    opusUsesPlanarOutput = false
    streamDecoderLog.notice("Created cookieless kAudioFormatOpus decoder (interleaved Float32 fallback)")
    return created
  }

  private func decodeOpus(_ payload: Data, expectedFrames: Int) throws -> Int {
    guard !payload.isEmpty else { return 0 }
    let converter = try ensureOpusConverter()
    let targetBuf = opusUsesPlanarOutput ? planarOpusScratch : interleavedScratch
    let requestedFrames = min(expectedFrames, Self.maxFrameCapacity)
    targetBuf.frameLength = AVAudioFrameCount(requestedFrames)

    opusPacketDescription.pointee = AudioStreamPacketDescription(
      mStartOffset: 0,
      mVariableFramesInPacket: UInt32(requestedFrames),
      mDataByteSize: UInt32(payload.count)
    )

    var outputFrames = UInt32(requestedFrames)
    let status: OSStatus = payload.withUnsafeBytes { raw in
      var context = OpusInputContext(
        baseAddress: raw.baseAddress,
        byteCount: raw.count,
        consumed: false,
        packetDescription: opusPacketDescription
      )
      return withUnsafeMutablePointer(to: &context) { contextPtr in
        AudioConverterFillComplexBuffer(
          converter,
          Self.opusInputCallback,
          UnsafeMutableRawPointer(contextPtr),
          &outputFrames,
          targetBuf.mutableAudioBufferList,
          nil
        )
      }
    }

    guard status == noErr || status == Self.noMoreDataStatus else {
      targetBuf.frameLength = 0
      throw DecoderError.opusDecodeFailed(status)
    }

    let decodedCount = Int(outputFrames)
    targetBuf.frameLength = outputFrames
    guard decodedCount > 0, let floatData = targetBuf.floatChannelData else {
      return 0
    }

    if opusUsesPlanarOutput {
      planarLeft.update(from: floatData[0], count: decodedCount)
      planarRight.update(from: floatData[1], count: decodedCount)
    } else {
      let interleaved = floatData[0]
      for frame in 0..<decodedCount {
        planarLeft[frame] = interleaved[frame * 2]
        planarRight[frame] = interleaved[frame * 2 + 1]
      }
    }
    return decodedCount
  }

  private func decodeAACELD(_ payload: Data) throws -> Int {
    if aacELDDecoder == nil {
      aacELDDecoder = try AACELDDecoder()
    }
    guard let decoder = aacELDDecoder else { return 0 }
    let decoded = try decoder.decode(payload, into: interleavedScratch)
    let count = Int(decoded)
    guard count > 0, let floatData = interleavedScratch.floatChannelData else {
      return 0
    }
    let interleaved = floatData[0]
    for frame in 0..<count {
      planarLeft[frame] = interleaved[frame * 2]
      planarRight[frame] = interleaved[frame * 2 + 1]
    }
    return count
  }

  private static let opusInputCallback: AudioConverterComplexInputDataProc = {
    _, ioPacketCount, ioData, ioDescription, userData in
    guard let userData else {
      ioPacketCount.pointee = 0
      return noErr
    }
    let context = userData.assumingMemoryBound(to: OpusInputContext.self)
    guard !context.pointee.consumed, let base = context.pointee.baseAddress else {
      ioPacketCount.pointee = 0
      return AudioStreamDecoder.noMoreDataStatus
    }
    context.pointee.consumed = true
    ioPacketCount.pointee = 1

    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mNumberChannels = AudioStreamDecoder.channelCount
    ioData.pointee.mBuffers.mDataByteSize = UInt32(context.pointee.byteCount)
    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: base)
    if let ioDescription {
      ioDescription.pointee = context.pointee.packetDescription
    }
    return noErr
  }
}
