import AudioToolbox
import AVFoundation
import Foundation
import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

// MARK: - Test Audio Encoders (Opus & AAC-ELD)

private enum HiFiTestEncoders {
  private final class PCMFeed {
    let frames: Int
    let samples: UnsafeMutablePointer<Float>
    var served = false

    init(frames: Int, sample: (Int) -> Float) {
      self.frames = frames
      self.samples = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
      for frame in 0..<frames {
        let value = sample(frame)
        samples[frame * 2] = value
        samples[frame * 2 + 1] = value
      }
    }

    deinit {
      samples.deallocate()
    }
  }

  static func encodePackets(
    formatID: AudioFormatID,
    framesPerPacket: Int,
    bitrate: UInt32,
    count: Int,
    frequencyHz: Double = 440.0,
    amplitude: Float = 0.4
  ) throws -> [Data] {
    var source = AudioStreamBasicDescription(
      mSampleRate: 48_000,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 8,
      mFramesPerPacket: 1,
      mBytesPerFrame: 8,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 32,
      mReserved: 0
    )
    var destination = AudioStreamBasicDescription(
      mSampleRate: 48_000,
      mFormatID: formatID,
      mFormatFlags: 0,
      mBytesPerPacket: 0,
      mFramesPerPacket: UInt32(framesPerPacket),
      mBytesPerFrame: 0,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 0,
      mReserved: 0
    )
    var converter: AudioConverterRef?
    let status = AudioConverterNew(&source, &destination, &converter)
    guard status == noErr, let converter else {
      throw NSError(domain: "HiFiTestEncoders", code: Int(status))
    }
    defer { AudioConverterDispose(converter) }

    var rate = bitrate
    _ = AudioConverterSetProperty(
      converter,
      kAudioConverterEncodeBitRate,
      UInt32(MemoryLayout<UInt32>.size),
      &rate
    )

    var outPackets: [Data] = []
    for packetIndex in 0..<count {
      let feed = PCMFeed(frames: framesPerPacket) { frame in
        let phase = 2.0 * Double.pi * frequencyHz * Double(packetIndex * framesPerPacket + frame) / 48_000.0
        return Float(sin(phase)) * amplitude
      }
      var payload = Data(count: 2048)
      var outputCount: UInt32 = 1
      let produced = payload.withUnsafeMutableBytes { raw -> Int in
        var bufferList = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: UInt32(raw.count),
            mData: raw.baseAddress
          )
        )
        let encodeStatus = AudioConverterFillComplexBuffer(
          converter,
          { _, packetCount, ioData, _, userData in
            guard let userData else { return -50 }
            let feed = Unmanaged<PCMFeed>.fromOpaque(userData).takeUnretainedValue()
            guard !feed.served else {
              packetCount.pointee = 0
              return 1
            }
            feed.served = true
            ioData.pointee.mNumberBuffers = 1
            ioData.pointee.mBuffers = AudioBuffer(
              mNumberChannels: 2,
              mDataByteSize: UInt32(feed.frames * 8),
              mData: UnsafeMutableRawPointer(feed.samples)
            )
            packetCount.pointee = UInt32(feed.frames)
            return noErr
          },
          Unmanaged.passUnretained(feed).toOpaque(),
          &outputCount,
          &bufferList,
          nil
        )
        guard encodeStatus == noErr || encodeStatus == 1 else { return 0 }
        return Int(bufferList.mBuffers.mDataByteSize)
      }
      guard produced > 0 else {
        throw NSError(domain: "HiFiTestEncoders", code: -2)
      }
      outPackets.append(payload.prefix(produced))
    }
    return outPackets
  }
}

private final class CaptureAudioRenderer: PullAudioRendering, @unchecked Sendable {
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

// MARK: - High-Fidelity Audio & Full Desktop Mode Tests

@MainActor
final class HighFidelityAudioAndFullDesktopTests: XCTestCase {
  private func makeTestSession(tempDir: URL) throws -> PinnaceSessionClient {
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.hifi.\(UUID().uuidString)",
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

  private func makePCM16Packet(
    frames: Int = 240,
    generation: UInt8 = 1,
    sequence: UInt32 = 0,
    flags: AudioPacketFlags = [],
    sampleGenerator: (Int, Int) -> Int16
  ) -> AudioPacket {
    var payload = Data(count: frames * 2 * MemoryLayout<Int16>.size)
    payload.withUnsafeMutableBytes { raw in
      for frame in 0..<frames {
        let l = sampleGenerator(frame, 0).littleEndian
        let r = sampleGenerator(frame, 1).littleEndian
        withUnsafeBytes(of: l) { bytes in
          raw[frame * 4] = bytes[0]
          raw[frame * 4 + 1] = bytes[1]
        }
        withUnsafeBytes(of: r) { bytes in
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
      sentAtUs: 1_000_000 + UInt64(sequence) * 5_000,
      captureDelayUs: 2_500,
      payload: payload
    )
  }

  private func pullPlanar(
    _ buffer: AdaptiveAudioJitterBuffer,
    frameCount: Int
  ) -> (left: [Float], right: [Float], isSilence: Bool) {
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
        buffers[0] = AudioBuffer(
          mNumberChannels: 1,
          mDataByteSize: UInt32(leftRaw.count),
          mData: leftRaw.baseAddress
        )
        buffers[1] = AudioBuffer(
          mNumberChannels: 1,
          mDataByteSize: UInt32(rightRaw.count),
          mData: rightRaw.baseAddress
        )
        isSilence = buffer.render(into: ablPtr, frameCount: frameCount)
      }
    }
    return (left, right, isSilence)
  }

  // MARK: - 1. Multi-Codec Decoding & Generation Isolation

  func testAudioStreamDecoderPCM16LosslessExact0dBAndSNR() throws {
    let decoder = try AudioStreamDecoder()
    let config = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 5,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1
    )
    decoder.applyConfig(config)

    // Verify exact endpoints (-32768 -> -1.0, 16384 -> +0.5) and 1 kHz sine SNR > 85 dB.
    var expectedRef = [Float](repeating: 0, count: 240)
    let pkt = makePCM16Packet(frames: 240, generation: 1, sequence: 0, flags: .discontinuity) { frame, ch in
      if frame == 0 { return ch == 0 ? Int16.min : 16_384 }
      let phase = 2.0 * Double.pi * 1000.0 * Double(frame) / 48_000.0
      let floatVal = sin(phase) * 0.9
      let quantized = Int16((floatVal * 32_767.0).rounded())
      if ch == 0 { expectedRef[frame] = Float(quantized) / 32_768.0 }
      return quantized
    }

    let outcome = try decoder.decode(pkt.encode())
    guard case .pcm(let frames, let codec, let isFramed, let seq, _, let capDelay, let discont, let gen) = outcome else {
      return XCTFail("Expected .pcm outcome, got \(outcome)")
    }
    XCTAssertEqual(frames, 240)
    XCTAssertEqual(codec, .pcmInt16LE)
    XCTAssertTrue(isFramed)
    XCTAssertEqual(seq, 0)
    XCTAssertEqual(capDelay, 2_500)
    XCTAssertTrue(discont)
    XCTAssertEqual(gen, 1)

    XCTAssertEqual(decoder.planarLeft[0], -1.0, accuracy: 1e-6)
    XCTAssertEqual(decoder.planarRight[0], 0.5, accuracy: 1e-6)

    var sigPower = 0.0
    var errPower = 0.0
    for f in 1..<240 {
      let decoded = Double(decoder.planarLeft[f])
      let ref = Double(expectedRef[f])
      sigPower += ref * ref
      errPower += (decoded - ref) * (decoded - ref)
    }
    XCTAssertEqual(errPower, 0.0, accuracy: 1e-12)
    let snrDb = errPower > 0 ? 10.0 * log10(sigPower / errPower) : 120.0
    XCTAssertGreaterThan(snrDb, 85.0)
  }

  func testAudioStreamDecoderCookielessOpusRoundTrip() throws {
    let decoder = try AudioStreamDecoder()
    let config = AudioStreamConfig(
      profile: .opusHigh,
      codec: .opus,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 10,
      bitrate: 192_000,
      primingFrames: 312,
      generation: 2
    )
    decoder.applyConfig(config)

    let opusPayloads = try HiFiTestEncoders.encodePackets(
      formatID: kAudioFormatOpus,
      framesPerPacket: 480,
      bitrate: 192_000,
      count: 4,
      frequencyHz: 440.0,
      amplitude: 0.45
    )

    var maxPeak: Float = 0
    for (idx, opusData) in opusPayloads.enumerated() {
      let pkt = AudioPacket(
        flags: idx == 0 ? .discontinuity : [],
        codec: .opus,
        generation: 2,
        channels: 2,
        sampleFrames: 480,
        sequence: UInt32(idx),
        sentAtUs: 2_000_000 + UInt64(idx) * 10_000,
        captureDelayUs: 4_000,
        payload: opusData
      )
      let outcome = try decoder.decode(pkt.encode())
      guard case .pcm(let frames, let codec, let isFramed, _, _, _, _, _) = outcome else {
        return XCTFail("Expected .pcm outcome for Opus packet \(idx)")
      }
      if idx == 0 {
        // CoreAudio kAudioFormatOpus trims encoder priming on the very first access unit (e.g. 360 frames).
        XCTAssertGreaterThan(frames, 0)
        XCTAssertLessThanOrEqual(frames, 480)
      } else {
        XCTAssertEqual(frames, 480)
      }
      XCTAssertEqual(codec, .opus)
      XCTAssertTrue(isFramed)
      for f in 0..<frames {
        maxPeak = max(maxPeak, abs(decoder.planarLeft[f]))
      }
    }
    XCTAssertGreaterThan(maxPeak, 0.15)
  }

  func testAudioStreamDecoderGenerationIsolationSilenceDiscontinuityAndLegacyFallback() throws {
    let decoder = try AudioStreamDecoder()

    // 1. Legacy v0.1.4 unframed AAC-ELD + empty Data() silence works out of the box.
    let legacyFrames = try HiFiTestEncoders.encodePackets(
      formatID: kAudioFormatMPEG4AAC_ELD,
      framesPerPacket: 480,
      bitrate: 128_000,
      count: 2
    )
    let legacyOutcome = try decoder.decode(legacyFrames[1])
    guard case .pcm(let legacyCount, let legacyCodec, let legacyFramed, _, _, _, _, _) = legacyOutcome else {
      return XCTFail("Expected legacy AAC-ELD decode")
    }
    XCTAssertEqual(legacyCount, 480)
    XCTAssertEqual(legacyCodec, .aacELD)
    XCTAssertFalse(legacyFramed)
    XCTAssertEqual(try decoder.decode(Data()), .silence(isFramed: false, sequence: nil, generation: nil))

    // 2. Switch to generation 3 PCM16: stale gen 1/2 and stale unframed packets must be dropped cleanly.
    decoder.applyConfig(AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 5,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 3
    ))

    let staleGenPkt = makePCM16Packet(frames: 240, generation: 2, sequence: 99) { _, _ in 12_000 }
    XCTAssertEqual(
      try decoder.decode(staleGenPkt.encode()),
      .ignoredStaleGeneration(received: 2, expected: 3)
    )
    XCTAssertEqual(
      try decoder.decode(legacyFrames[0]),
      .ignoredStaleGeneration(received: nil, expected: 3)
    )

    // 3. Valid gen 3 silence packet & valid gen 3 discontinuity PCM packet succeed.
    let silencePkt = AudioPacket(
      flags: .silence,
      codec: .pcmInt16LE,
      generation: 3,
      channels: 2,
      sampleFrames: 0,
      sequence: 1,
      sentAtUs: 10_000,
      captureDelayUs: 1_000,
      payload: Data()
    )
    XCTAssertEqual(
      try decoder.decode(silencePkt.encode()),
      .silence(isFramed: true, sequence: 1, generation: 3)
    )

    let validGenPkt = makePCM16Packet(frames: 240, generation: 3, sequence: 2, flags: .discontinuity) { _, _ in 8_192 }
    guard case .pcm(let frames, .pcmInt16LE, true, 2, _, _, true, 3) = try decoder.decode(validGenPkt.encode()) else {
      return XCTFail("Expected gen 3 PCM decode")
    }
    XCTAssertEqual(frames, 240)
  }

  // MARK: - 2. Jitter Buffer Quality, Kaiser-Sinc, 0 dB Passthrough & Sequence Loss

  func testUnityPassthrough0dBLoudnessAndKaiserSincMicroResampler() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: 48_000, channels: 2, configuration: .lanPCM16)
    XCTAssertEqual(jb.config.initialTargetMs, 25.0)
    XCTAssertEqual(jb.config.minTargetMs, 20.0)
    XCTAssertEqual(jb.config.maxTargetMs, 80.0)
    XCTAssertEqual(jb.config.hardMaxBufferMs, 120.0)
    XCTAssertEqual(jb.config.minResampleRatio, 0.9990, accuracy: 1e-7)
    XCTAssertEqual(jb.config.maxResampleRatio, 1.0010, accuracy: 1e-7)
    XCTAssertEqual(jb.config.piDeadbandMs, 8.0, accuracy: 1e-7)
    XCTAssertEqual(jb.config.resampleMaxSlewPerSec, 0.0002, accuracy: 1e-7)

    // Feed 6 x 5 ms packets (30 ms, within 25 ± 8 ms deadband) with full-scale 0 dB values (> 0.98) and non-finite guards.
    var time = 1.0
    var cursor = 0
    for seq in 0..<6 {
      var left = [Float](repeating: 0, count: 240)
      var right = [Float](repeating: 0, count: 240)
      for f in 0..<240 {
        if seq == 2 && f == 0 {
          left[f] = 0.995
          right[f] = -1.0
        } else if seq == 2 && f == 1 {
          left[f] = 1.0
          right[f] = 0.999
        } else if seq == 2 && f == 2 {
          left[f] = .nan
          right[f] = 1.5
        } else {
          let phase = 2.0 * Double.pi * 1000.0 * Double(cursor + f) / 48_000.0
          let val = Float(sin(phase)) * 0.99
          left[f] = val
          right[f] = val
        }
      }
      left.withUnsafeBufferPointer { lPtr in
        right.withUnsafeBufferPointer { rPtr in
          jb.pushPlanar(
            lPtr.baseAddress!,
            rPtr.baseAddress!,
            frameCount: 240,
            arrivalTimeSec: time,
            wireBytes: 984,
            sequence: UInt32(seq),
            sentAtUs: 100_000 + UInt64(seq) * 5_000,
            captureDelayUs: 2_000
          )
        }
      }
      cursor += 240
      time += 0.005
    }

    // Pull first 240 frames (handles 5 ms fade-in), verify unity passthrough active.
    let firstPull = pullPlanar(jb, frameCount: 240)
    XCTAssertFalse(firstPull.isSilence)
    XCTAssertTrue(jb.stats.isUnityPassthrough)

    // Pull seq 1 & seq 2: verify exact 0 dB passthrough (no 0.98 tanhf compression!).
    _ = pullPlanar(jb, frameCount: 240)
    let fullScalePull = pullPlanar(jb, frameCount: 240)
    XCTAssertTrue(jb.stats.isUnityPassthrough)
    XCTAssertEqual(fullScalePull.left[0], 0.995, accuracy: 1e-6)
    XCTAssertEqual(fullScalePull.right[0], -1.0, accuracy: 1e-6)
    XCTAssertEqual(fullScalePull.left[1], 1.0, accuracy: 1e-6)
    XCTAssertEqual(fullScalePull.right[1], 0.999, accuracy: 1e-6)
    XCTAssertEqual(fullScalePull.left[2], 0.0, accuracy: 1e-6)
    XCTAssertEqual(fullScalePull.right[2], 1.0, accuracy: 1e-6)

    // Check bit-exact 1.000x sine preservation (post fade-in).
    let expectedSample3 = Float(sin(2.0 * Double.pi * 1000.0 * Double(480 + 3) / 48_000.0)) * 0.99
    XCTAssertEqual(fullScalePull.left[3], expectedSample3, accuracy: 1e-6)

    // Engage 16-tap Kaiser-Sinc micro-resampler at 1.0008x on continuous 0.99-amplitude 1000 Hz sine frames:
    // verify continuous smooth waveform with zero clicks/NaNs and high fidelity.
    for seq in 6..<20 {
      var left = [Float](repeating: 0, count: 240)
      var right = [Float](repeating: 0, count: 240)
      for f in 0..<240 {
        let phase = 2.0 * Double.pi * 1000.0 * Double(cursor + f) / 48_000.0
        let val = Float(sin(phase)) * 0.99
        left[f] = val
        right[f] = val
      }
      left.withUnsafeBufferPointer { lPtr in
        right.withUnsafeBufferPointer { rPtr in
          jb.pushPlanar(lPtr.baseAddress!, rPtr.baseAddress!, frameCount: 240, arrivalTimeSec: time, sequence: UInt32(seq))
        }
      }
      cursor += 240
      time += 0.005
    }
    jb.setResampleRatioForTesting(1.0008)
    let resampledOut = pullPlanar(jb, frameCount: 480)
    XCTAssertFalse(resampledOut.isSilence)
    XCTAssertFalse(jb.stats.isUnityPassthrough)
    var peakDiff: Float = 0
    for f in 1..<480 {
      XCTAssertTrue(resampledOut.left[f].isFinite)
      peakDiff = max(peakDiff, abs(resampledOut.left[f] - resampledOut.left[f - 1]))
    }
    // Ideal max step for 0.99-amplitude 1 kHz sine @ 48 kHz * 1.0008x is ~0.1296; check smooth < 0.14.
    XCTAssertLessThan(peakDiff, 0.14)
  }

  func testNoMidPlaybackViolentTrimInLanModeAndSequenceLossOOOWithWSOLA() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: 48_000, channels: 2, configuration: .lanPCM16)
    var time = 1.0
    var cursor = 0

    // Prebuffer 30 ms (6 x 5ms packets), pull 1 packet to enter playing.
    for seq in 0..<6 {
      var buf = [Float](repeating: 0, count: 240)
      for f in 0..<240 {
        buf[f] = Float(sin(2.0 * Double.pi * 440.0 * Double(cursor + f) / 48_000.0)) * 0.4
      }
      buf.withUnsafeBufferPointer { ptr in
        jb.pushPlanar(
          ptr.baseAddress!,
          ptr.baseAddress!,
          frameCount: 240,
          arrivalTimeSec: time,
          wireBytes: 984,
          sequence: UInt32(seq),
          sentAtUs: 5_000_000 + UInt64(seq) * 5_000,
          captureDelayUs: 2_000
        )
      }
      cursor += 240
      time += 0.005
    }
    _ = pullPlanar(jb, frameCount: 240)
    XCTAssertFalse(jb.stats.isPrebuffering)

    // Surge up to ~95 ms (below 120 ms hardMaxBufferMs): must NOT trim mid-playback!
    for seq in 6..<20 {
      var buf = [Float](repeating: 0, count: 240)
      for f in 0..<240 {
        buf[f] = Float(sin(2.0 * Double.pi * 440.0 * Double(cursor + f) / 48_000.0)) * 0.4
      }
      buf.withUnsafeBufferPointer { ptr in
        jb.pushPlanar(
          ptr.baseAddress!,
          ptr.baseAddress!,
          frameCount: 240,
          arrivalTimeSec: time,
          wireBytes: 984,
          sequence: UInt32(seq),
          sentAtUs: 5_000_000 + UInt64(seq) * 5_000,
          captureDelayUs: 2_000
        )
      }
      cursor += 240
      time += 0.0005
    }
    XCTAssertEqual(jb.stats.overflowTrimCount, 0)
    XCTAssertGreaterThanOrEqual(jb.stats.bufferedMs, 90.0)

    // Send seq 22 (skipping 20, 21 -> 2 real lost packets) -> triggers sequence loss + proactive WSOLA PLC!
    var seq22 = [Float](repeating: 0, count: 240)
    for f in 0..<240 {
      seq22[f] = Float(sin(2.0 * Double.pi * 440.0 * Double(cursor + 480 + f) / 48_000.0)) * 0.4
    }
    seq22.withUnsafeBufferPointer { ptr in
      jb.pushPlanar(
        ptr.baseAddress!,
        ptr.baseAddress!,
        frameCount: 240,
        arrivalTimeSec: time + 0.015,
        wireBytes: 984,
        sequence: 22,
        sentAtUs: 5_000_000 + 22 * 5_000,
        captureDelayUs: 2_000
      )
    }

    // Send late out-of-order seq 20 -> must increment outOfOrderPacketCount and drop cleanly.
    seq22.withUnsafeBufferPointer { ptr in
      jb.pushPlanar(
        ptr.baseAddress!,
        ptr.baseAddress!,
        frameCount: 240,
        arrivalTimeSec: time + 0.016,
        wireBytes: 984,
        sequence: 20,
        sentAtUs: 5_000_000 + 20 * 5_000,
        captureDelayUs: 2_000
      )
    }

    let lossStats = jb.stats
    XCTAssertTrue(lossStats.isFramedStream)
    XCTAssertGreaterThan(lossStats.sequenceLossPct, 5.0)
    XCTAssertEqual(lossStats.outOfOrderPacketCount, 1)
    XCTAssertGreaterThanOrEqual(lossStats.plcFramesMs, 9.5)

    // Push past 120 ms hardMaxBufferMs -> triggers clean emergency fade-out reposition!
    for seq in 23..<32 {
      seq22.withUnsafeBufferPointer { ptr in
        jb.pushPlanar(
          ptr.baseAddress!,
          ptr.baseAddress!,
          frameCount: 240,
          arrivalTimeSec: time + 0.020,
          wireBytes: 984,
          sequence: UInt32(seq)
        )
      }
    }
    XCTAssertGreaterThanOrEqual(jb.stats.overflowTrimCount, 1)
    XCTAssertLessThanOrEqual(jb.stats.bufferedMs, 100.0)
    // Pull through the fade-out reposition and confirm playback resumes cleanly.
    for _ in 0..<4 {
      let out = pullPlanar(jb, frameCount: 240)
      XCTAssertFalse(out.isSilence)
    }
  }

  func testAudioJitterStatsBitrateHardwareRateMismatchAndAVSyncCalculation() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: 48_000, channels: 2, configuration: .lanPCM16)
    jb.updateStreamMetadata(config: AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 5,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1
    ))
    jb.updateHardwareAudioInfo(sampleRateHz: 44_100, outputLatencyMs: 6.0)

    let tone = [Float](repeating: 0.25, count: 240)
    let baseTime = AdaptiveAudioJitterBuffer.monotonicNowSeconds()
    for seq in 0..<210 {
      tone.withUnsafeBufferPointer { ptr in
        jb.pushPlanar(
          ptr.baseAddress!,
          ptr.baseAddress!,
          frameCount: 240,
          arrivalTimeSec: baseTime + Double(seq) * 0.005,
          wireBytes: 984,
          sequence: UInt32(seq),
          sentAtUs: 10_000_000 + UInt64(seq) * 5_000,
          captureDelayUs: 3_000
        )
      }
      if seq >= 6 {
        _ = pullPlanar(jb, frameCount: 240)
      }
    }

    let nowLocalUs = AdaptiveAudioJitterBuffer.monotonicNowMicroseconds()
    // Video packet from same host clock `10_000_000 + 209*5000 = 11_045_000`, arriving right around now with 12 ms wait.
    let videoRef = (
      sentAtUs: UInt64(10_000_000 + 209 * 5_000),
      arrivalLocalUs: nowLocalUs,
      pipelineWaitUs: UInt64(12_000)
    )

    let stats = jb.stats(rttMs: 4.0, videoReference: videoRef)
    XCTAssertEqual(stats.codec, .pcmInt16LE)
    XCTAssertEqual(stats.codecDisplayLabel, "PCM 48k")
    XCTAssertTrue(stats.isHardwareSampleRateMismatched)
    XCTAssertEqual(stats.measuredBitrateKbps, 1574.4, accuracy: 80.0)
    XCTAssertGreaterThan(stats.endToEndLatencyMs, 20.0)
    XCTAssertLessThan(stats.endToEndLatencyMs, 80.0)
    XCTAssertNotNil(stats.avSyncOffsetMs)
    XCTAssertTrue(stats.compactOverlayLine.contains("PCM 48k"))
    XCTAssertTrue(stats.compactOverlayLine.contains("HW 44.1k!"))
    XCTAssertTrue(stats.compactOverlayLine.contains("E2E "))
    XCTAssertTrue(stats.compactOverlayLine.contains("A/V "))
  }

  // MARK: - 3. Session Negotiation & Lifecycle Wiring

  func testHighFidelityAudioNegotiationSwitchAndLegacyDegradation() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-hifi-session-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // A. Old Host without `.highFidelityAudio` must never receive `setAudioConfig`.
    let legacySession = try makeTestSession(tempDir: tempDir)
    var legacyRequests: [ControlRequest] = []
    legacySession.onControlRequestSentForTesting = { legacyRequests.append($0) }
    legacySession.handleControlResponseForTesting(.hello(host: HostInfo(
      computerName: "Old Mac",
      platform: .macos,
      features: HostFeature.baselineV1,
      controller: nil,
      locked: nil
    )))
    legacySession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    XCTAssertFalse(legacySession.supportsHighFidelityAudio)
    XCTAssertFalse(legacySession.setAudioConfig(profile: .pcmLossless))
    XCTAssertFalse(legacyRequests.contains {
      if case .setAudioConfig = $0 { return true }
      return false
    })

    // B. Capable Host auto-negotiates `.auto` on feature discovery and updates player on `.audioConfigApplied`.
    let session = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }
    session.setPreferredAudioProfile(.auto)
    session.setPreferredAudioDeliveryMode(.lowLatency)
    session.setPreferredMuteHostAudio(false)

    let renderer = CaptureAudioRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    let audioSession = AudioSessionController(session: FakeAudioSession())
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let coordinator = SessionLifecycleCoordinator(
      session: session,
      videoView: videoView,
      audioSession: audioSession,
      player: player
    )
    coordinator.start()
    defer { coordinator.teardown() }

    session.handleControlResponseForTesting(.hello(host: HostInfo(
      computerName: "HiFi Mac",
      platform: .macos,
      features: HostFeature.baselineV1,
      controller: nil,
      locked: nil
    )))
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1920, height: 1080), videoCodec: .hevc, audioCodec: .aacELD)
    )
    session.handleBottleMessageForTesting("veil-ext/1:highFidelityAudio,fullDesktop")

    XCTAssertTrue(session.supportsHighFidelityAudio)
    XCTAssertTrue(session.supportsFullDesktop)
    XCTAssertEqual(sentRequests.filter {
      if case .setAudioConfig(.auto, nil, .lowLatency, false) = $0 { return true }
      return false
    }.count, 1)

    let appliedPCM = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 5,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1
    )
    session.handleControlResponseForTesting(.audioConfigApplied(config: appliedPCM))
    player.flush()

    XCTAssertEqual(session.activeAudioConfig, appliedPCM)
    XCTAssertEqual(player.jitterStats.codec, .pcmInt16LE)
    XCTAssertEqual(player.jitterStats.profile, .pcmLossless)
    XCTAssertEqual(player.jitterStats.generation, 1)
    XCTAssertEqual(player.jitterBuffer.config.initialTargetMs, 25.0)

    // Mid-session switch to Opus High hot-switches player buffer configuration.
    XCTAssertTrue(session.setAudioConfig(profile: .opusHigh))
    XCTAssertEqual(
      sentRequests.last,
      .setAudioConfig(profile: .opusHigh, bitrate: nil, deliveryMode: .lowLatency, muteHostAudio: false)
    )

    let appliedOpus = AudioStreamConfig(
      profile: .opusHigh,
      codec: .opus,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 10,
      bitrate: 192_000,
      primingFrames: 312,
      generation: 2
    )
    session.handleControlResponseForTesting(.audioConfigApplied(config: appliedOpus))
    player.flush()
    XCTAssertEqual(session.activeAudioConfig, appliedOpus)
    XCTAssertEqual(player.jitterStats.codec, .opus)
    XCTAssertEqual(player.jitterBuffer.config.initialTargetMs, 45.0)

    // Disconnect resets session config & desktop mode.
    session.disconnect()
    XCTAssertNil(session.activeAudioConfig)
    XCTAssertEqual(session.activeDesktopMode, .singleApp)
  }

  // MARK: - 4. Item 100 Full Desktop Mode (All 4 Plug Sequences & UI Status)

  func testFullDesktopModeStateMachineAllFourSequencesAndNoWindowSuppression() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-fulldesktop-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // Old Host silently degrades (never sends `setDesktopMode`).
    let oldSession = try makeTestSession(tempDir: tempDir)
    var oldRequests: [ControlRequest] = []
    oldSession.onControlRequestSentForTesting = { oldRequests.append($0) }
    oldSession.handleControlResponseForTesting(.hello(host: HostInfo(
      computerName: "Old Mac",
      platform: .macos,
      features: HostFeature.baselineV1,
      controller: nil,
      locked: nil
    )))
    oldSession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1179, height: 2556), videoCodec: .hevc, audioCodec: .aacELD)
    )
    XCTAssertFalse(oldSession.supportsFullDesktop)
    XCTAssertFalse(oldSession.setDesktopMode(.fullDesktop, display: DisplaySize(width: 1920, height: 1080)))
    XCTAssertFalse(oldRequests.contains {
      if case .setDesktopMode = $0 { return true }
      return false
    })

    // Capable Host covers all 4 connect/plug/switch-back/unplug sequences idempotently.
    let session = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }

    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()

    let fhd = DisplaySize(width: 1920, height: 1080)
    let phone = DisplaySize(width: 1178, height: 2556)

    // Wire coordinator callbacks just like SessionContainerView.
    coordinator.onRequestExternalDisplaySize = { targetSize in
      _ = session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: true, targetDisplaySize: targetSize)
    }
    coordinator.onRestoreBuiltInDisplaySize = {
      _ = session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: false, targetDisplaySize: phone)
    }

    // Sequence 1: External monitor connected BEFORE session starts.
    coordinator.simulateExternalDisplayConnectedForTesting(rootVC: rootVC, pixelSize: fhd)
    session.handleControlResponseForTesting(.hello(host: HostInfo(
      computerName: "Studio Mac",
      platform: .macos,
      features: HostFeature.baselineV1 + [.fullDesktop],
      controller: nil,
      locked: nil
    )))
    session.handleControlResponseForTesting(
      .sessionReady(display: phone, videoCodec: .hevc, audioCodec: .aacELD)
    )
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFit)
    XCTAssertTrue(coordinator.isOutputtingToExternalDisplay)
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .fullDesktop, display: fhd))

    // Idempotent second sync sends zero duplicates.
    XCTAssertFalse(session.syncDesktopModeForExternalDisplay(isOutputtingToExternalDisplay: true, targetDisplaySize: fhd))

    // Host confirms `.desktopMode(.fullDesktop, 1920x1080)` while `showsWindow == false`.
    session.handleControlResponseForTesting(.controller(.you, showsWindow: false))
    session.handleControlResponseForTesting(.desktopMode(mode: .fullDesktop, display: fhd))
    XCTAssertEqual(session.activeDesktopMode, .fullDesktop)
    XCTAssertEqual(session.displaySize, fhd)

    coordinator.updateRemoteSessionContext(
      showsWindow: session.showsWindow,
      hostName: "Studio Mac",
      sessionDisplaySize: fhd,
      desktopMode: session.activeDesktopMode
    )
    coordinator.handleSwapchainFrameEnqueued(dims: CGSize(width: 1920, height: 1080), swapchainCount: 5)
    // In `.fullDesktop`, external monitor live hint MUST be nil (no "未打开窗口" black pill!).
    XCTAssertNil(rootVC.liveHintText)

    // Sequence 2: User switches back to built-in phone screen -> auto restores `.singleApp`.
    coordinator.switchToBuiltInDisplay()
    XCTAssertFalse(coordinator.isOutputtingToExternalDisplay)
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .singleApp, display: phone))
    session.handleControlResponseForTesting(.desktopMode(mode: .singleApp, display: phone))
    XCTAssertEqual(session.activeDesktopMode, .singleApp)

    // Sequence 3: User resumes external output -> auto enters `.fullDesktop`.
    coordinator.resumeExternalDisplayOutput()
    XCTAssertTrue(coordinator.isOutputtingToExternalDisplay)
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .fullDesktop, display: fhd))
    session.handleControlResponseForTesting(.desktopMode(mode: .fullDesktop, display: fhd))
    XCTAssertEqual(session.activeDesktopMode, .fullDesktop)

    // Sequence 4: External monitor unplugged mid-session -> auto restores `.singleApp`.
    coordinator.simulateExternalDisplayDisconnectedForTesting()
    XCTAssertFalse(coordinator.isOutputtingToExternalDisplay)
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .singleApp, display: phone))
    session.handleControlResponseForTesting(.desktopMode(mode: .singleApp, display: phone))
    XCTAssertEqual(session.activeDesktopMode, .singleApp)

    // Re-plugging mid-session restores `.fullDesktop` again cleanly.
    let qhd = DisplaySize(width: 2560, height: 1440)
    coordinator.simulateExternalDisplayConnectedForTesting(rootVC: rootVC, pixelSize: qhd)
    XCTAssertEqual(sentRequests.last, .setDesktopMode(mode: .fullDesktop, display: qhd))

    // Status pill verification in fullDesktop even when showsWindow == false.
    let fullDesktopSummary = ExternalDisplayStatusSummary.resolve(
      resolutionLabel: "1920 × 1080",
      isVideoMounted: true,
      isWindowHidden: false,
      videoBounds: CGSize(width: 1920, height: 1080),
      displayLayerStatusLabel: "ready",
      requiresFlush: false,
      externalSwapchainFrames: 60,
      liveDecodeFPS: 60,
      showsWindow: false,
      hostName: "Studio Mac",
      desktopMode: .fullDesktop
    )
    XCTAssertEqual(fullDesktopSummary.severity, .healthy)
    XCTAssertEqual(fullDesktopSummary.compactBadgeText, "桌面 · 1920 × 1080 · 60 fps")
    XCTAssertNil(fullDesktopSummary.detailHintText)
    XCTAssertFalse(fullDesktopSummary.needsRefreshAction)

    // Disconnect resets desktop mode cleanly to `.singleApp`.
    session.disconnect()
    XCTAssertEqual(session.activeDesktopMode, .singleApp)
  }

  // MARK: - 5. Item 104 Quality-Priority Reliable Audio, Mute Hot-Switch & Capture Diagnostics

  func testAudioConfigV2ControlRequestAndStreamConfigCBORRoundTrip() throws {
    let v2Req = ControlRequest.setAudioConfig(
      profile: .pcmLossless,
      bitrate: nil,
      deliveryMode: .qualityPriority,
      muteHostAudio: true
    )
    let encodedReq = try RelayFrame.controlPayload(v2Req)
    let decodedReq = try ControlRequest.decode(encodedReq)
    XCTAssertEqual(decodedReq, v2Req)

    let legacyReq = ControlRequest.setAudioConfig(profile: .auto, bitrate: nil)
    let decodedLegacyReq = try ControlRequest.decode(try RelayFrame.controlPayload(legacyReq))
    XCTAssertEqual(decodedLegacyReq, .setAudioConfig(profile: .auto, bitrate: nil, deliveryMode: nil, muteHostAudio: nil))

    let v2Applied = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 20,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 4,
      deliveryMode: .qualityPriority,
      muteHostAudio: false,
      captureSourceRate: 48_000,
      capturePath: "tap-only-48k-reliable"
    )
    let v2Resp = ControlResponse.audioConfigApplied(config: v2Applied)
    let decodedResp = try ControlResponse.decode(try RelayFrame.controlPayload(v2Resp))
    XCTAssertEqual(decodedResp, v2Resp)

    let legacyApplied = AudioStreamConfig(
      profile: .opusHigh,
      codec: .opus,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 10,
      bitrate: 192_000,
      primingFrames: 312,
      generation: 2
    )
    let decodedLegacyResp = try ControlResponse.decode(
      try RelayFrame.controlPayload(ControlResponse.audioConfigApplied(config: legacyApplied))
    )
    guard case .audioConfigApplied(let decodedLegacyConfig) = decodedLegacyResp else {
      return XCTFail("Expected .audioConfigApplied")
    }
    XCTAssertEqual(decodedLegacyConfig, legacyApplied)
    XCTAssertNil(decodedLegacyConfig.deliveryMode)
    XCTAssertNil(decodedLegacyConfig.muteHostAudio)
    XCTAssertNil(decodedLegacyConfig.captureSourceRate)
    XCTAssertNil(decodedLegacyConfig.capturePath)
  }

  func testAudioStreamDecoderDecodes20ms960FramePCM16ReliablePacket() throws {
    let decoder = try AudioStreamDecoder()
    let config = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 20,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1,
      deliveryMode: .qualityPriority,
      muteHostAudio: false,
      captureSourceRate: 48_000,
      capturePath: "tap-only-48k-reliable"
    )
    decoder.applyConfig(config)

    var expectedLeft = [Float](repeating: 0, count: 960)
    var expectedRight = [Float](repeating: 0, count: 960)
    let pkt = makePCM16Packet(frames: 960, generation: 1, sequence: 7, flags: .discontinuity) { frame, ch in
      let freq = ch == 0 ? 1000.0 : 500.0
      let phase = 2.0 * Double.pi * freq * Double(frame) / 48_000.0
      let quantized = Int16((sin(phase) * 0.85 * 32_767.0).rounded())
      let expected = Float(quantized) / 32_768.0
      if ch == 0 {
        expectedLeft[frame] = expected
      } else {
        expectedRight[frame] = expected
      }
      return quantized
    }

    let wireBytes = pkt.encode()
    XCTAssertEqual(pkt.payload.count, 3840)
    XCTAssertEqual(wireBytes.count, 3864)
    XCTAssertLessThanOrEqual(wireBytes.count, AudioPacket.maxReliablePayloadBytes)

    let outcome = try decoder.decode(wireBytes)
    guard case .pcm(let frames, let codec, let isFramed, let seq, _, _, let discont, let gen) = outcome else {
      return XCTFail("Expected .pcm outcome for 20 ms 960-frame PCM16 packet, got \(outcome)")
    }
    XCTAssertEqual(frames, 960)
    XCTAssertEqual(codec, .pcmInt16LE)
    XCTAssertTrue(isFramed)
    XCTAssertEqual(seq, 7)
    XCTAssertTrue(discont)
    XCTAssertEqual(gen, 1)

    var sigPower = 0.0
    var errPower = 0.0
    for f in 0..<960 {
      XCTAssertEqual(decoder.planarLeft[f], expectedLeft[f], accuracy: 1e-4)
      XCTAssertEqual(decoder.planarRight[f], expectedRight[f], accuracy: 1e-4)
      let refL = Double(expectedLeft[f])
      let errL = Double(decoder.planarLeft[f]) - refL
      sigPower += refL * refL
      errPower += errL * errL
    }
    let snrDb = errPower > 0 ? 10.0 * log10(sigPower / errPower) : 120.0
    XCTAssertGreaterThan(snrDb, 85.0)
  }

  func testQualityPriority160msBufferWideDeadbandUnityPassthrough() {
    let cfg = AdaptiveAudioJitterBuffer.Configuration.qualityPriority
    XCTAssertEqual(cfg.initialTargetMs, 160.0)
    XCTAssertEqual(cfg.minTargetMs, 140.0)
    XCTAssertEqual(cfg.maxTargetMs, 220.0)
    XCTAssertEqual(cfg.minRebufferMs, 140.0)
    XCTAssertEqual(cfg.highWatermarkMarginMs, 120.0)
    XCTAssertEqual(cfg.minHighWatermarkMs, 280.0)
    XCTAssertEqual(cfg.hardMaxBufferMs, 360.0)
    XCTAssertEqual(cfg.trimTargetHeadroomMs, 15.0)
    XCTAssertEqual(cfg.downAdjustIntervalSec, 8.0)
    XCTAssertEqual(cfg.downAdjustCooldownAfterUnderrunSec, 25.0)
    XCTAssertEqual(cfg.maxDownStepMs, 2.0)
    XCTAssertEqual(cfg.downHysteresisMs, 8.0)
    XCTAssertEqual(cfg.jitterMultiplier, 2.5)
    XCTAssertEqual(cfg.underrunBoostStepMs, 20.0)
    XCTAssertEqual(cfg.maxUnderrunBoostMs, 80.0)
    XCTAssertEqual(cfg.piDeadbandMs, 25.0)
    XCTAssertEqual(cfg.plcMinResumeMs, 40.0)

    let jb = AdaptiveAudioJitterBuffer(sampleRate: 48_000, channels: 2, configuration: .qualityPriority)
    jb.updateStreamMetadata(config: AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 20,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1,
      deliveryMode: .qualityPriority,
      muteHostAudio: false,
      captureSourceRate: 48_000,
      capturePath: "tap-only-48k-reliable"
    ))

    let packetFrames = 960 // 20 ms at 48 kHz
    let renderFrames = 480 // 10 ms render quantum
    let totalPackets = 180 // 3.6 seconds
    let baseTime = AdaptiveAudioJitterBuffer.monotonicNowSeconds()
    var renderedSteadySamples: [Float] = []

    var pushedSamples = 0
    for seq in 0..<totalPackets {
      var left = [Float](repeating: 0, count: packetFrames)
      var right = [Float](repeating: 0, count: packetFrames)
      for i in 0..<packetFrames {
        let sampleIdx = seq * packetFrames + i
        let val = Float(sin(2.0 * Double.pi * 1000.0 * Double(sampleIdx) / 48_000.0) * 0.5)
        left[i] = val
        right[i] = val
      }
      // Deterministic +/- 12 ms Wi-Fi burst jitter inside the 25 ms deadband.
      let jitterOffsetSec: Double = switch seq % 4 {
      case 1: 0.012
      case 2: -0.008
      case 3: 0.010
      default: 0.0
      }
      let arrivalSec = baseTime + Double(seq) * 0.020 + jitterOffsetSec
      left.withUnsafeBufferPointer { lPtr in
        right.withUnsafeBufferPointer { rPtr in
          jb.pushPlanar(
            lPtr.baseAddress!,
            rPtr.baseAddress!,
            frameCount: packetFrames,
            arrivalTimeSec: arrivalSec,
            wireBytes: 3864,
            sequence: UInt32(seq),
            sentAtUs: 5_000_000 + UInt64(seq) * 20_000,
            captureDelayUs: 2_000
          )
        }
      }
      pushedSamples += packetFrames

      // Start pulling 20 ms per packet once prebuffer reaches 160 ms (packet 8+).
      if seq >= 8 {
        for _ in 0..<2 {
          let out = pullPlanar(jb, frameCount: renderFrames)
          if seq >= 20 {
            renderedSteadySamples.append(contentsOf: out.left)
          }
        }
      }
    }

    let stats = jb.stats
    XCTAssertFalse(stats.isPrebuffering)
    XCTAssertEqual(stats.underrunCount, 0)
    XCTAssertEqual(stats.plcFramesMs, 0.0, accuracy: 1e-6)
    XCTAssertEqual(stats.overflowTrimCount, 0)
    XCTAssertEqual(stats.resampleRatio, 1.0, accuracy: 1e-7)
    XCTAssertTrue(stats.isUnityPassthrough)
    XCTAssertEqual(stats.deliveryMode, .qualityPriority)
    XCTAssertEqual(stats.deliveryModeDisplayLabel, "可靠")
    XCTAssertGreaterThan(pushedSamples, 0)
    XCTAssertFalse(renderedSteadySamples.isEmpty)

    // Verify bit-exact 0 dB unity passthrough on steady-state rendered samples.
    // Find exact sample offset matching first steady rendered sample.
    let firstVal = renderedSteadySamples[0]
    let startOffset = (0..<(packetFrames * 30)).first { idx in
      let expected = Float(sin(2.0 * Double.pi * 1000.0 * Double(idx) / 48_000.0) * 0.5)
      let nextExpected = Float(sin(2.0 * Double.pi * 1000.0 * Double(idx + 1) / 48_000.0) * 0.5)
      return abs(expected - firstVal) < 1e-6 && abs(nextExpected - renderedSteadySamples[1]) < 1e-6
    }
    XCTAssertNotNil(startOffset)
    if let startOffset {
      for (i, sample) in renderedSteadySamples.prefix(960).enumerated() {
        let expected = Float(sin(2.0 * Double.pi * 1000.0 * Double(startOffset + i) / 48_000.0) * 0.5)
        XCTAssertEqual(sample, expected, accuracy: 1e-6)
      }
    }
  }

  func testSessionAudioPlayerMuteHostAudioHotSwitchPreservesBufferAndDecoder() throws {
    let renderer = CaptureAudioRenderer()
    let player = SessionAudioPlayer(renderer: renderer)

    let qualityUnmuted = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 20,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1,
      deliveryMode: .qualityPriority,
      muteHostAudio: false,
      captureSourceRate: 48_000,
      capturePath: "tap-only-48k-reliable"
    )
    player.applyAudioConfig(qualityUnmuted)
    XCTAssertTrue(player.start())
    player.flush()
    XCTAssertEqual(player.jitterBuffer.config, .qualityPriority)

    // Feed 12 packets of 20 ms / 960 frames (240 ms > maxTargetMs 220 ms, within piDeadbandMs 25 ms of ~220 ms)
    // so buffer exits prebuffering immediately while remaining strictly inside the 25 ms unity-passthrough deadband.
    for seq in 0..<12 {
      let pkt = makePCM16Packet(
        frames: 960,
        generation: 1,
        sequence: UInt32(seq),
        flags: seq == 0 ? .discontinuity : []
      ) { frame, _ in
        let phase = 2.0 * Double.pi * 440.0 * Double(seq * 960 + frame) / 48_000.0
        return Int16((sin(phase) * 0.5 * 32_767.0).rounded())
      }
      player.enqueue(packet: pkt.encode())
    }
    player.flush()

    let prePull = pullPlanar(player.jitterBuffer, frameCount: 480)
    XCTAssertFalse(prePull.isSilence)
    let bufferedBeforeMute = player.jitterStats.bufferedMs
    XCTAssertGreaterThan(bufferedBeforeMute, 180.0)
    XCTAssertFalse(player.jitterStats.isPrebuffering)
    XCTAssertEqual(player.jitterStats.muteHostAudioDisplayLabel, "Mac 同响")

    // Mute-only hot-switch (same generation, codec, profile, deliveryMode, frameDurationMs).
    let qualityMuted = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 20,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 1,
      deliveryMode: .qualityPriority,
      muteHostAudio: true,
      captureSourceRate: 48_000,
      capturePath: "tap-only-48k-reliable"
    )
    player.applyAudioConfig(qualityMuted)
    player.flush()

    let afterMuteStats = player.jitterStats
    XCTAssertEqual(afterMuteStats.bufferedMs, bufferedBeforeMute, accuracy: 0.5)
    XCTAssertFalse(afterMuteStats.isPrebuffering)
    XCTAssertEqual(afterMuteStats.underrunCount, 0)
    XCTAssertEqual(afterMuteStats.resampleRatio, 1.0, accuracy: 1e-7)
    XCTAssertEqual(afterMuteStats.deliveryModeDisplayLabel, "可靠")
    XCTAssertEqual(afterMuteStats.capturePath, "tap-only-48k-reliable")
    XCTAssertEqual(afterMuteStats.captureSourceRateDisplayLabel, "48.0 kHz")
    XCTAssertEqual(afterMuteStats.muteHostAudioDisplayLabel, "Mac 静音")
    XCTAssertTrue(afterMuteStats.compactOverlayLine.contains("可靠"))
    XCTAssertTrue(afterMuteStats.compactOverlayLine.contains("tap-only-48k-reliable"))
    XCTAssertTrue(afterMuteStats.compactOverlayLine.contains("48.0 kHz"))
    XCTAssertTrue(afterMuteStats.compactOverlayLine.contains("Mac 静音"))

    // Subsequent gen-1 packets continue playing seamlessly without glitch or underrun.
    let nextPkt = makePCM16Packet(frames: 960, generation: 1, sequence: 12, flags: []) { frame, _ in
      let phase = 2.0 * Double.pi * 440.0 * Double(12 * 960 + frame) / 48_000.0
      return Int16((sin(phase) * 0.5 * 32_767.0).rounded())
    }
    player.enqueue(packet: nextPkt.encode())
    player.flush()
    let postPull = pullPlanar(player.jitterBuffer, frameCount: 480)
    XCTAssertFalse(postPull.isSilence)
    XCTAssertEqual(player.jitterStats.underrunCount, 0)

    // Hot-switching delivery mode to `.lowLatency` (gen 2, 5 ms PCM16) updates jitterBuffer preset to `.lanPCM16`.
    let lowLatencyConfig = AudioStreamConfig(
      profile: .pcmLossless,
      codec: .pcmInt16LE,
      sampleRate: 48_000,
      channels: 2,
      frameDurationMs: 5,
      bitrate: 1_536_000,
      primingFrames: 0,
      generation: 2,
      deliveryMode: .lowLatency,
      muteHostAudio: true,
      captureSourceRate: 48_000,
      capturePath: "tap-only-48k"
    )
    player.applyAudioConfig(lowLatencyConfig)
    player.flush()
    XCTAssertEqual(player.jitterBuffer.config, .lanPCM16)
    XCTAssertEqual(player.jitterBuffer.config.initialTargetMs, 25.0)
    XCTAssertEqual(player.jitterStats.deliveryModeDisplayLabel, "低延迟")
    XCTAssertEqual(player.jitterStats.capturePath, "tap-only-48k")
  }

  func testAppSettingsAudioDeliveryModeAndMuteHostAudioPersistenceAndSessionHotSwitch() throws {
    let suiteName = "com.veil.client.test.item104.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // Default values: `.qualityPriority` (for zero-loss Hi-Fi playback out of the box) and `muteHostAudio = true`.
    let settings = AppSettings(defaults: defaults)
    XCTAssertEqual(settings.audioDeliveryMode, .qualityPriority)
    XCTAssertTrue(settings.muteHostAudio)

    settings.audioDeliveryMode = .lowLatency
    settings.muteHostAudio = false

    let reloaded = AppSettings(defaults: defaults)
    XCTAssertEqual(reloaded.audioDeliveryMode, .lowLatency)
    XCTAssertFalse(reloaded.muteHostAudio)

    // Verify PinnaceSessionClient V2 negotiation, live hot-switch without reconnect, and legacy Host degradation.
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("veil-item104-session-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let session = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }
    session.setPreferredAudioProfile(.auto)
    session.setPreferredAudioDeliveryMode(.qualityPriority)
    session.setPreferredMuteHostAudio(true)

    session.handleControlResponseForTesting(.hello(host: HostInfo(
      computerName: "HiFi Mac",
      platform: .macos,
      features: HostFeature.baselineV1,
      controller: nil,
      locked: nil
    )))
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1920, height: 1080), videoCodec: .hevc, audioCodec: .aacELD)
    )
    session.handleBottleMessageForTesting("veil-ext/1:highFidelityAudio")

    XCTAssertEqual(
      sentRequests.last,
      .setAudioConfig(profile: .auto, bitrate: nil, deliveryMode: .qualityPriority, muteHostAudio: true)
    )

    // Hot-switch muteHostAudio only (disable Mac mute -> simultaneous playback) while preserving deliveryMode/profile.
    XCTAssertTrue(session.setAudioConfig(muteHostAudio: false))
    XCTAssertEqual(
      sentRequests.last,
      .setAudioConfig(profile: .auto, bitrate: nil, deliveryMode: .qualityPriority, muteHostAudio: false)
    )

    // Hot-switch deliveryMode only -> sends updated deliveryMode while preserving muteHostAudio/profile.
    XCTAssertTrue(session.setAudioConfig(deliveryMode: .lowLatency))
    XCTAssertEqual(
      sentRequests.last,
      .setAudioConfig(profile: .auto, bitrate: nil, deliveryMode: .lowLatency, muteHostAudio: false)
    )

    // Legacy Host without `.highFidelityAudio` ignores V2 setAudioConfig.
    let legacySession = try makeTestSession(tempDir: tempDir)
    var legacyRequests: [ControlRequest] = []
    legacySession.onControlRequestSentForTesting = { legacyRequests.append($0) }
    legacySession.handleControlResponseForTesting(.hello(host: HostInfo(
      computerName: "Legacy Mac",
      platform: .macos,
      features: HostFeature.baselineV1,
      controller: nil,
      locked: nil
    )))
    legacySession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    XCTAssertFalse(legacySession.setAudioConfig(deliveryMode: .qualityPriority, muteHostAudio: true))
    XCTAssertFalse(legacyRequests.contains {
      if case .setAudioConfig = $0 { return true }
      return false
    })
  }
}
