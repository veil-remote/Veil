import AudioToolbox
import AVFoundation
import os

private let audioLog = Logger(subsystem: "com.veil.client", category: "Audio")

/// Decodes the host's AAC-ELD access units (48 kHz, stereo, 480 frames per packet) into PCM with `AudioConverter`.
///
/// No `AudioSpecificConfig` magic cookie is needed: the host never sends one, and CoreAudio derives the ELD profile
/// from the stream description alone (verified against host-encoded packets). An empty packet is the host's "the Mac
/// fell silent" marker, so it resets the decoder instead of being fed to `AudioConverter`.
final class AACELDDecoder {
  enum DecoderError: Error, Equatable, CustomStringConvertible {
    case formatUnavailable
    case converterUnavailable(OSStatus)
    case packetTooLarge(Int)
    case decodeFailed(OSStatus)

    var description: String {
      switch self {
      case .formatUnavailable: "无法创建 AAC-ELD 输出格式"
      case .converterUnavailable(let status): "AAC-ELD 解码器创建失败 (\(status))"
      case .packetTooLarge(let count): "AAC-ELD 数据包过大 (\(count) 字节)"
      case .decodeFailed(let status): "AAC-ELD 解码失败 (\(status))"
      }
    }
  }

  static let sampleRate: Double = 48_000
  static let channelCount: AVAudioChannelCount = 2
  static let framesPerPacket: AVAudioFrameCount = 480
  /// The protocol caps an audio frame at 64 KiB; anything larger is a corrupt stream, not sound.
  static let maxPacketBytes = 64 << 10

  /// The PCM shape `AVAudioPlayerNode` consumes: native-endian float32, interleaved.
  ///
  /// Interleaved on purpose: `AudioConverter` answers `paramErr (-50)` when asked to decode AAC-ELD straight
  /// into a non-interleaved (deinterleaved) buffer list, and every player node connection then has to agree.
  static var pcmFormat: AVAudioFormat? {
    AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: sampleRate,
      channels: channelCount,
      interleaved: true
    )
  }

  private static var inputStreamDescription: AudioStreamBasicDescription {
    AudioStreamBasicDescription(
      mSampleRate: sampleRate,
      mFormatID: kAudioFormatMPEG4AAC_ELD,
      mFormatFlags: 0,
      mBytesPerPacket: 0,
      mFramesPerPacket: 480,
      mBytesPerFrame: 0,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 0,
      mReserved: 0
    )
  }

  /// Apple QA1317 non-EOF status telling `AudioConverterFillComplexBuffer` no more packets are queued right now
  /// without flushing decoder priming/overlap history as end-of-stream.
  private static let noMoreDataStatus: OSStatus = 1

  /// Stack-allocated input descriptor handed to CoreAudio synchronously inside `withUnsafeBytes`.
  private struct PacketInputContext {
    let baseAddress: UnsafeRawPointer?
    let byteCount: Int
    var consumed: Bool
    let packetDescription: UnsafeMutablePointer<AudioStreamPacketDescription>
  }

  private var converter: AudioConverterRef?
  private var inputDescription = AACELDDecoder.inputStreamDescription
  private let outputFormat: AVAudioFormat
  private var outputDescription: AudioStreamBasicDescription
  private let packetDescription: UnsafeMutablePointer<AudioStreamPacketDescription>

  init() throws {
    guard let format = Self.pcmFormat else { throw DecoderError.formatUnavailable }
    outputFormat = format
    outputDescription = format.streamDescription.pointee
    packetDescription = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
    packetDescription.initialize(to: AudioStreamPacketDescription(
      mStartOffset: 0,
      mVariableFramesInPacket: AACELDDecoder.framesPerPacket,
      mDataByteSize: 0
    ))

    var created: AudioConverterRef?
    let status = AudioConverterNew(&inputDescription, &outputDescription, &created)
    guard status == noErr, let created else {
      packetDescription.deinitialize(count: 1)
      packetDescription.deallocate()
      throw DecoderError.converterUnavailable(status)
    }
    converter = created
  }

  deinit {
    if let converter {
      AudioConverterDispose(converter)
    }
    packetDescription.deinitialize(count: 1)
    packetDescription.deallocate()
  }

  /// Drops decoder state after silence or a route change so the next packet starts a fresh window.
  func reset() {
    guard let converter else { return }
    AudioConverterReset(converter)
  }

  /// Decodes one access unit into a pre-allocated interleaved float32 `AVAudioPCMBuffer`.
  /// Returns `0` for an empty (silence) packet or when the converter produces no frames.
  @discardableResult
  func decode(_ packet: Data, into buffer: AVAudioPCMBuffer) throws -> AVAudioFrameCount {
    guard !packet.isEmpty else {
      reset()
      buffer.frameLength = 0
      return 0
    }
    guard packet.count <= Self.maxPacketBytes else { throw DecoderError.packetTooLarge(packet.count) }
    guard let converter else { throw DecoderError.converterUnavailable(0) }
    guard buffer.frameCapacity >= Self.framesPerPacket else { throw DecoderError.formatUnavailable }

    // `AVAudioPCMBuffer.audioBufferList` derives each buffer's byte size from `frameLength`, so the capacity has
    // to be advertised here; a zero length makes the converter answer `paramErr`.
    buffer.frameLength = Self.framesPerPacket

    // AAC-ELD packets are variable length, so the callback has to carry a packet description as well: without it
    // CoreAudio decodes 480 frames of silence instead of the access unit.
    packetDescription.pointee = AudioStreamPacketDescription(
      mStartOffset: 0,
      mVariableFramesInPacket: Self.framesPerPacket,
      mDataByteSize: UInt32(packet.count)
    )

    var outputFrames: UInt32 = Self.framesPerPacket
    let status: OSStatus = packet.withUnsafeBytes { raw in
      var context = PacketInputContext(
        baseAddress: raw.baseAddress,
        byteCount: raw.count,
        consumed: false,
        packetDescription: packetDescription
      )
      return withUnsafeMutablePointer(to: &context) { contextPtr in
        AudioConverterFillComplexBuffer(
          converter,
          Self.inputCallback,
          UnsafeMutableRawPointer(contextPtr),
          &outputFrames,
          buffer.mutableAudioBufferList,
          nil
        )
      }
    }
    guard status == noErr || status == Self.noMoreDataStatus else {
      buffer.frameLength = 0
      throw DecoderError.decodeFailed(status)
    }
    buffer.frameLength = outputFrames
    return outputFrames
  }

  /// Decodes one access unit. Returns `nil` for an empty (silence) packet.
  func decode(_ packet: Data) throws -> AVAudioPCMBuffer? {
    guard !packet.isEmpty else {
      reset()
      return nil
    }
    guard packet.count <= Self.maxPacketBytes else { throw DecoderError.packetTooLarge(packet.count) }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: Self.framesPerPacket) else {
      throw DecoderError.formatUnavailable
    }
    let decodedFrames = try decode(packet, into: buffer)
    guard decodedFrames > 0 else { return nil }
    return buffer
  }

  private static let inputCallback: AudioConverterComplexInputDataProc = {
    _, ioPacketCount, ioData, ioDescription, userData in
    guard let userData else {
      ioPacketCount.pointee = 0
      return noErr
    }
    let context = userData.assumingMemoryBound(to: PacketInputContext.self)
    guard !context.pointee.consumed, let base = context.pointee.baseAddress else {
      // Returning zero packets with QA1317 non-EOF status `1` preserves AAC-ELD MDCT overlap state across calls.
      ioPacketCount.pointee = 0
      return AACELDDecoder.noMoreDataStatus
    }
    context.pointee.consumed = true
    ioPacketCount.pointee = 1

    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mNumberChannels = AACELDDecoder.channelCount
    ioData.pointee.mBuffers.mDataByteSize = UInt32(context.pointee.byteCount)
    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: base)
    if let ioDescription {
      ioDescription.pointee = context.pointee.packetDescription
    }
    return noErr
  }
}
