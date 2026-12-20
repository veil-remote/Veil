import AudioToolbox
import AVFoundation
import XCTest
@testable import PinnaceClient

final class AdaptiveAudioJitterBufferTests: XCTestCase {
  private static let sampleRate: Double = 48_000
  private static let channels = 2
  private static let packetFrames = 480

  private func makeSinePacket(
    frameCount: Int = packetFrames,
    startSampleIndex: Int = 0,
    frequencyHz: Double = 440.0,
    amplitude: Float = 0.4
  ) -> [Float] {
    var out = [Float](repeating: 0, count: frameCount * Self.channels)
    for frame in 0..<frameCount {
      let phase = 2.0 * Double.pi * frequencyHz * Double(startSampleIndex + frame) / Self.sampleRate
      let value = Float(sin(phase)) * amplitude
      out[frame * 2] = value
      out[frame * 2 + 1] = value
    }
    return out
  }

  private func pushPacket(
    _ buffer: AdaptiveAudioJitterBuffer,
    samples: [Float],
    arrivalTimeSec: Double
  ) {
    let frameCount = samples.count / Self.channels
    samples.withUnsafeBufferPointer { ptr in
      buffer.pushInterleaved(
        ptr.baseAddress!,
        frameCount: frameCount,
        channels: Self.channels,
        arrivalTimeSec: arrivalTimeSec
      )
    }
  }

  private func pullInterleaved(
    _ buffer: AdaptiveAudioJitterBuffer,
    frameCount: Int
  ) -> (samples: [Float], isSilence: Bool) {
    var out = [Float](repeating: 0, count: frameCount * Self.channels)
    var isSilence = true
    out.withUnsafeMutableBytes { raw in
      var abl = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(
          mNumberChannels: UInt32(Self.channels),
          mDataByteSize: UInt32(raw.count),
          mData: raw.baseAddress
        )
      )
      isSilence = buffer.render(into: &abl, frameCount: frameCount)
    }
    return (out, isSilence)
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

  func testInitialPrebufferIs45msAndBurstyArrivalsRaiseTargetUpTo180ms() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
    var time = 10.0

    // 4 packets = 40 ms -> must remain prebuffering (WAN Opus initialTargetMs = 45 ms).
    for idx in 0..<4 {
      let pkt = makeSinePacket(startSampleIndex: idx * Self.packetFrames)
      pushPacket(jb, samples: pkt, arrivalTimeSec: time)
      time += 0.010
    }
    let preOut = pullInterleaved(jb, frameCount: Self.packetFrames)
    XCTAssertTrue(preOut.isSilence)
    XCTAssertTrue(jb.stats.isPrebuffering)

    // 5th packet reaches 50 ms >= 45 ms -> playback begins cleanly.
    pushPacket(jb, samples: makeSinePacket(startSampleIndex: 4 * Self.packetFrames), arrivalTimeSec: time)
    let firstOut = pullInterleaved(jb, frameCount: Self.packetFrames)
    XCTAssertFalse(firstOut.isSilence)
    XCTAssertFalse(jb.stats.isPrebuffering)

    // Simulate bursty 50 ms Wi-Fi delivery: 5 back-to-back packets every 50 ms for 3 seconds.
    var sampleCursor = 5 * Self.packetFrames
    for _ in 0..<60 {
      time += 0.050
      for b in 0..<5 {
        let pkt = makeSinePacket(startSampleIndex: sampleCursor)
        pushPacket(jb, samples: pkt, arrivalTimeSec: time + Double(b) * 0.0001)
        sampleCursor += Self.packetFrames
      }
      for _ in 0..<5 {
        _ = pullInterleaved(jb, frameCount: Self.packetFrames)
      }
    }

    let stats = jb.stats
    XCTAssertGreaterThanOrEqual(stats.targetLevelMs, 80.0)
    XCTAssertLessThanOrEqual(stats.targetLevelMs, 180.0)
    XCTAssertEqual(stats.underrunCount, 0)
    XCTAssertEqual(stats.overflowTrimCount, 0)
    XCTAssertEqual(stats.gapLossPct, 0.0, accuracy: 0.05)
    XCTAssertGreaterThanOrEqual(stats.burstSpanMs, 45.0)
  }

  func testCalmSteadyArrivalsSettleTargetSlowlyAndFloorAt40ms() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
    var time = 1.0
    var sampleCursor = 0

    for _ in 0..<5 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.010
    }
    _ = pullInterleaved(jb, frameCount: Self.packetFrames)
    XCTAssertEqual(jb.stats.targetLevelMs, 45.0, accuracy: 0.5)

    // 30 seconds of calm 10 ms packets.
    for _ in 0..<3000 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.010
      _ = pullInterleaved(jb, frameCount: Self.packetFrames)
    }

    let stats = jb.stats
    XCTAssertLessThan(stats.targetLevelMs, 44.5)
    XCTAssertGreaterThanOrEqual(stats.targetLevelMs, 40.0)
    XCTAssertEqual(stats.underrunCount, 0)
    XCTAssertEqual(stats.overflowTrimCount, 0)
  }

  func testUnderrunStepsTargetAndAvoidsNormalMidPlaybackTrimUntilHardCeiling() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
    var time = 5.0
    var sampleCursor = 0

    for _ in 0..<5 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.010
    }
    // Drain all 50 ms to induce 1 underrun.
    for _ in 0..<6 {
      _ = pullInterleaved(jb, frameCount: Self.packetFrames)
    }
    let afterUnderrun = jb.stats
    XCTAssertEqual(afterUnderrun.underrunCount, 1)
    XCTAssertGreaterThanOrEqual(afterUnderrun.targetLevelMs, 65.0)

    // Drain out of PLC so we can re-enter playing cleanly.
    for _ in 0..<10 {
      _ = pullInterleaved(jb, frameCount: Self.packetFrames)
    }

    // Push 210 ms without pulling -> below hardMaxBufferMs (240 ms) must NOT trim mid-playback!
    time += 0.250
    for _ in 0..<21 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.0002
    }
    XCTAssertEqual(jb.stats.overflowTrimCount, 0)
    XCTAssertGreaterThanOrEqual(jb.stats.bufferedMs, 205.0)

    // Push past 240 ms hard ceiling -> triggers clean emergency fade-out reposition.
    for _ in 0..<5 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.0002
    }
    let afterTrim = jb.stats
    XCTAssertEqual(afterTrim.overflowTrimCount, 1)
    XCTAssertLessThanOrEqual(afterTrim.bufferedMs, 150.0)
    XCTAssertGreaterThanOrEqual(afterTrim.bufferedMs, 40.0)
  }

  func testClockDriftCompensationHandlesPlusAndMinus120PpmWithoutUnderrunsOrTrims() {
    for driftPpm in [120.0, -120.0] {
      let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
      let hostPacketInterval = 0.010 / (1.0 + driftPpm * 1e-6)
      let renderQuantumFrames = 512
      let renderQuantumInterval = Double(renderQuantumFrames) / Self.sampleRate

      var nextArrival = 0.0
      var nextRender = 0.0
      var sampleCursor = 0

      // Prebuffer 50 ms cleanly first.
      for _ in 0..<5 {
        pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor), arrivalTimeSec: nextArrival)
        sampleCursor += Self.packetFrames
        nextArrival += hostPacketInterval
      }
      nextRender = nextArrival
      _ = pullInterleaved(jb, frameCount: renderQuantumFrames)
      XCTAssertFalse(jb.stats.isPrebuffering)

      // Simulate 180 seconds of continuous playback with Mac/iPhone clock mismatch.
      let simEnd = 180.0
      while nextArrival < simEnd || nextRender < simEnd {
        if nextArrival <= nextRender {
          pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor), arrivalTimeSec: nextArrival)
          sampleCursor += Self.packetFrames
          nextArrival += hostPacketInterval
        } else {
          _ = pullInterleaved(jb, frameCount: renderQuantumFrames)
          nextRender += renderQuantumInterval
        }
      }

      let stats = jb.stats
      XCTAssertEqual(stats.underrunCount, 0, "drift=\(driftPpm) caused underrun")
      XCTAssertEqual(stats.overflowTrimCount, 0, "drift=\(driftPpm) caused overflow trim")
      XCTAssertEqual(stats.plcFramesMs, 0.0, accuracy: 0.01)
      XCTAssertGreaterThan(stats.bufferedMs, 20.0)
      XCTAssertLessThan(stats.bufferedMs, 80.0)
      XCTAssertGreaterThanOrEqual(stats.resampleRatio, 0.9990)
      XCTAssertLessThanOrEqual(stats.resampleRatio, 1.0010)
      if driftPpm > 0 {
        XCTAssertGreaterThan(stats.estimatedDriftPpm, 30.0)
      } else {
        XCTAssertLessThan(stats.estimatedDriftPpm, -30.0)
      }
    }
  }

  func testPitchSynchronousWSOLAPLCConceals30msGapAndCrossfadesBackSmoothly() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
    var time = 2.0
    var sampleCursor = 0

    // Feed 160 ms of continuous 440 Hz tone.
    for _ in 0..<16 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor, amplitude: 0.4), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.010
    }

    // Pull all 160 ms so history ring is populated with periodic 440 Hz audio.
    var lastRealLeft: Float = 0
    for _ in 0..<16 {
      let res = pullInterleaved(jb, frameCount: Self.packetFrames)
      XCTAssertFalse(res.isSilence)
      lastRealLeft = res.samples[(Self.packetFrames - 1) * 2]
    }

    // Pull 30 ms (3 x 480 frames) during packet loss -> PLC must extrapolate smoothly without dropping to zero.
    var plcSamples: [Float] = []
    for _ in 0..<3 {
      let res = pullInterleaved(jb, frameCount: Self.packetFrames)
      XCTAssertFalse(res.isSilence)
      for f in 0..<Self.packetFrames {
        plcSamples.append(res.samples[f * 2])
      }
    }

    let plcStats = jb.stats
    XCTAssertEqual(plcStats.underrunCount, 1)
    XCTAssertTrue(plcStats.isConcealing)
    XCTAssertGreaterThanOrEqual(plcStats.plcFramesMs, 29.0)

    // Verify PLC waveform continuity (no clicks/steps across entry or pitch-period wrap) and audible energy.
    var sumSq: Double = 0
    var maxStep: Float = abs(plcSamples[0] - lastRealLeft)
    for i in 0..<plcSamples.count {
      sumSq += Double(plcSamples[i] * plcSamples[i])
      if i > 0 {
        maxStep = max(maxStep, abs(plcSamples[i] - plcSamples[i - 1]))
      }
    }
    let rms = sqrt(sumSq / Double(plcSamples.count))
    XCTAssertGreaterThan(rms, 0.15)
    XCTAssertLessThan(maxStep, 0.08)

    // Push 30 ms of fresh real audio (phase-shifted slightly) -> PLC recovery crossfades seamlessly.
    for _ in 0..<3 {
      pushPacket(
        jb,
        samples: makeSinePacket(startSampleIndex: sampleCursor + 170, amplitude: 0.4),
        arrivalTimeSec: time
      )
      sampleCursor += Self.packetFrames
      time += 0.010
    }
    let recovery = pullInterleaved(jb, frameCount: Self.packetFrames)
    XCTAssertFalse(recovery.isSilence)
    XCTAssertFalse(jb.stats.isConcealing)
    var recoveryMaxStep = abs(recovery.samples[0] - plcSamples.last!)
    for f in 1..<Self.packetFrames {
      recoveryMaxStep = max(recoveryMaxStep, abs(recovery.samples[f * 2] - recovery.samples[(f - 1) * 2]))
    }
    XCTAssertLessThan(recoveryMaxStep, 0.08)
  }

  func testProlongedOutagePLCDecaysSmoothlyToSilenceBy70ms() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
    var time = 1.0
    var sampleCursor = 0

    for _ in 0..<14 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor, amplitude: 0.4), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.010
    }
    for _ in 0..<14 {
      _ = pullInterleaved(jb, frameCount: Self.packetFrames)
    }

    // Starve for 100 ms (10 x 480 frames).
    var blockPeaks: [Float] = []
    var silences: [Bool] = []
    for _ in 0..<10 {
      let res = pullInterleaved(jb, frameCount: Self.packetFrames)
      silences.append(res.isSilence)
      let peak = res.samples.reduce(Float(0)) { max($0, abs($1)) }
      blockPeaks.append(peak)
    }

    XCTAssertGreaterThan(blockPeaks[0], 0.25)
    XCTAssertGreaterThan(blockPeaks[2], 0.20)
    XCTAssertLessThan(blockPeaks[6], blockPeaks[2])
    XCTAssertEqual(blockPeaks[8], 0.0, accuracy: 1e-6)
    XCTAssertTrue(silences[8])
    XCTAssertTrue(jb.stats.isPrebuffering)
    XCTAssertFalse(jb.stats.isConcealing)
    XCTAssertLessThanOrEqual(jb.stats.plcFramesMs, 72.0)
  }

  func testLargeRenderQuantumPartialHandoffTransitionsSmoothlyToPLC() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
    var time = 1.0
    var sampleCursor = 0

    for _ in 0..<13 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor, amplitude: 0.35), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.010
    }
    // Pull 11.875 ms x 10 = 118.75 ms, leaving ~11.25 ms (~540 frames) buffered.
    for _ in 0..<11 {
      _ = pullInterleaved(jb, frameCount: Self.packetFrames)
    }

    // Pull a large 2048-frame Bluetooth-sized render quantum (42.67 ms > remaining 20 ms).
    let largePull = pullInterleaved(jb, frameCount: 2048)
    XCTAssertFalse(largePull.isSilence)
    XCTAssertEqual(jb.stats.underrunCount, 1)
    XCTAssertTrue(jb.stats.isConcealing)
    XCTAssertEqual(jb.stats.renderQuantumFrames, 2048)

    var maxStep: Float = 0
    for f in 1..<2048 {
      maxStep = max(maxStep, abs(largePull.samples[f * 2] - largePull.samples[(f - 1) * 2]))
    }
    XCTAssertLessThan(maxStep, 0.08)
  }

  func testHostSilenceMarkerRestoresCushionOnShortPauseWithoutUnderrun() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
    var time = 3.0
    var sampleCursor = 0

    for _ in 0..<12 {
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor, amplitude: 0.3), arrivalTimeSec: time)
      sampleCursor += Self.packetFrames
      time += 0.010
    }
    // Trailing 100 ms of digital zeros before host sends Data() silence marker (matching AudioEncoder.swift).
    let zeros = [Float](repeating: 0, count: Self.packetFrames * Self.channels)
    for _ in 0..<10 {
      pushPacket(jb, samples: zeros, arrivalTimeSec: time)
      time += 0.010
    }
    jb.markHostSilence(at: time)

    // Drain 190 ms so only ~30 ms of digital silence remains while hostSilencePending == true.
    for _ in 0..<19 {
      _ = pullInterleaved(jb, frameCount: Self.packetFrames)
    }
    XCTAssertLessThan(jb.stats.bufferedMs, 50.0)

    // Audio resumes! Buffer must restore cushion smoothly without triggering underrun or PLC.
    time += 0.150
    pushPacket(jb, samples: makeSinePacket(startSampleIndex: sampleCursor, amplitude: 0.3), arrivalTimeSec: time)
    let resumedStats = jb.stats
    XCTAssertGreaterThanOrEqual(resumedStats.bufferedMs, 40.0)
    XCTAssertEqual(resumedStats.underrunCount, 0)
    XCTAssertEqual(resumedStats.plcFramesMs, 0.0, accuracy: 0.01)
    XCTAssertEqual(resumedStats.hostSilenceMarkerCount, 1)

    // Now test full clean drain after host silence marker -> also zero underruns & zero PLC.
    jb.markHostSilence(at: time + 0.020)
    for _ in 0..<20 {
      _ = pullInterleaved(jb, frameCount: Self.packetFrames)
    }
    XCTAssertEqual(jb.stats.underrunCount, 0)
    XCTAssertEqual(jb.stats.plcFramesMs, 0.0, accuracy: 0.01)
    XCTAssertTrue(jb.stats.isPrebuffering)
  }

  func testGapLossDetectionAndPlanarRenderingAndOverlayFormat() {
    let jb = AdaptiveAudioJitterBuffer(sampleRate: Self.sampleRate, channels: Self.channels)
    var time = 0.0

    // Send 100 packets over ~1.05s with 5 isolated 20 ms gaps (5 lost packets out of 105 expected -> ~4.8% loss).
    for i in 0..<100 {
      if i > 0, i % 20 == 0 {
        time += 0.020
      } else if i > 0 {
        time += 0.010
      }
      pushPacket(jb, samples: makeSinePacket(startSampleIndex: i * Self.packetFrames), arrivalTimeSec: time)
      if i >= 14 {
        let planar = pullPlanar(jb, frameCount: Self.packetFrames)
        XCTAssertFalse(planar.isSilence)
        XCTAssertEqual(planar.left, planar.right)
      }
    }

    let stats = jb.stats
    XCTAssertGreaterThan(stats.gapLossPct, 2.5)
    XCTAssertLessThan(stats.gapLossPct, 8.0)
    XCTAssertGreaterThanOrEqual(stats.arrivalIntervalMaxMs, 19.5)
    XCTAssertGreaterThan(stats.arrivalIntervalP50Ms, 9.5)
    XCTAssertTrue(stats.compactOverlayLine.contains("Buf "))
    XCTAssertTrue(stats.compactOverlayLine.contains("UR "))
    XCTAssertTrue(stats.compactOverlayLine.contains("Loss "))
    XCTAssertTrue(stats.compactOverlayLine.contains("ELD 48k"))
  }
}
