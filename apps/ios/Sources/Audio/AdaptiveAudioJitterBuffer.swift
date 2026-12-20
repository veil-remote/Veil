import AVFoundation
import Foundation
import os
import PinnaceProtocol

/// Snapshot of real-time jitter buffer & end-to-end audio pipeline health exposed for diagnostics, logging, and tests.
public struct AudioJitterStats: Equatable, Sendable {
  public static let liveOverlayDefaultsKey = "veil.audio.showLiveDiagnosticsStrip"

  public let bufferedMs: Double
  public let targetLevelMs: Double
  public let minBufferedMs: Double
  public let maxBufferedMs: Double
  public let estimatedJitterMs: Double
  public let isPrebuffering: Bool
  public let isConcealing: Bool
  public let underrunCount: Int
  public let recentUnderrunCount: Int
  public let overflowTrimCount: Int
  public let overflowFramesDropped: Int
  public let plcFramesMs: Double
  public let recentPlcFramesMs: Double
  public let arrivalIntervalP50Ms: Double
  public let arrivalIntervalP95Ms: Double
  public let arrivalIntervalMaxMs: Double
  public let burstSpanMs: Double
  public let gapLossPct: Double
  public let estimatedDriftPpm: Double
  public let resampleRatio: Double
  public let hostSilenceMarkerCount: Int
  public let renderQuantumFrames: Int
  public let isAudioActivelyPlaying: Bool

  // High-fidelity pipeline telemetry (Item 102).
  public let codec: AudioWireCodec
  public let profile: AudioProfile
  public let generation: UInt8
  public let isFramedStream: Bool
  public let measuredBitrateKbps: Double
  public let sequenceLossPct: Double
  public let outOfOrderPacketCount: Int
  public let hardwareSampleRateHz: Double
  public let hardwareOutputLatencyMs: Double
  public let endToEndLatencyMs: Double
  public let avSyncOffsetMs: Double?
  public let isUnityPassthrough: Bool

  // Item 104 delivery mode, Host speaker state & capture path diagnostics.
  public let deliveryMode: AudioDeliveryMode?
  public let muteHostAudio: Bool?
  public let captureSourceRate: Int?
  public let capturePath: String?

  public init(
    bufferedMs: Double,
    targetLevelMs: Double,
    minBufferedMs: Double,
    maxBufferedMs: Double,
    estimatedJitterMs: Double,
    isPrebuffering: Bool,
    isConcealing: Bool,
    underrunCount: Int,
    recentUnderrunCount: Int,
    overflowTrimCount: Int,
    overflowFramesDropped: Int,
    plcFramesMs: Double,
    recentPlcFramesMs: Double,
    arrivalIntervalP50Ms: Double,
    arrivalIntervalP95Ms: Double,
    arrivalIntervalMaxMs: Double,
    burstSpanMs: Double,
    gapLossPct: Double,
    estimatedDriftPpm: Double,
    resampleRatio: Double,
    hostSilenceMarkerCount: Int,
    renderQuantumFrames: Int,
    isAudioActivelyPlaying: Bool = true,
    codec: AudioWireCodec = .aacELD,
    profile: AudioProfile = .legacyAACELD,
    generation: UInt8 = 0,
    isFramedStream: Bool = false,
    measuredBitrateKbps: Double = 0,
    sequenceLossPct: Double = 0,
    outOfOrderPacketCount: Int = 0,
    hardwareSampleRateHz: Double = 48_000,
    hardwareOutputLatencyMs: Double = 0,
    endToEndLatencyMs: Double = 0,
    avSyncOffsetMs: Double? = nil,
    isUnityPassthrough: Bool = true,
    deliveryMode: AudioDeliveryMode? = nil,
    muteHostAudio: Bool? = nil,
    captureSourceRate: Int? = nil,
    capturePath: String? = nil
  ) {
    self.bufferedMs = bufferedMs
    self.targetLevelMs = targetLevelMs
    self.minBufferedMs = minBufferedMs
    self.maxBufferedMs = maxBufferedMs
    self.estimatedJitterMs = estimatedJitterMs
    self.isPrebuffering = isPrebuffering
    self.isConcealing = isConcealing
    self.underrunCount = underrunCount
    self.recentUnderrunCount = recentUnderrunCount
    self.overflowTrimCount = overflowTrimCount
    self.overflowFramesDropped = overflowFramesDropped
    self.plcFramesMs = plcFramesMs
    self.recentPlcFramesMs = recentPlcFramesMs
    self.arrivalIntervalP50Ms = arrivalIntervalP50Ms
    self.arrivalIntervalP95Ms = arrivalIntervalP95Ms
    self.arrivalIntervalMaxMs = arrivalIntervalMaxMs
    self.burstSpanMs = burstSpanMs
    self.gapLossPct = gapLossPct
    self.estimatedDriftPpm = estimatedDriftPpm
    self.resampleRatio = resampleRatio
    self.hostSilenceMarkerCount = hostSilenceMarkerCount
    self.renderQuantumFrames = renderQuantumFrames
    self.isAudioActivelyPlaying = isAudioActivelyPlaying
    self.codec = codec
    self.profile = profile
    self.generation = generation
    self.isFramedStream = isFramedStream
    self.measuredBitrateKbps = measuredBitrateKbps
    self.sequenceLossPct = sequenceLossPct
    self.outOfOrderPacketCount = outOfOrderPacketCount
    self.hardwareSampleRateHz = hardwareSampleRateHz
    self.hardwareOutputLatencyMs = hardwareOutputLatencyMs
    self.endToEndLatencyMs = endToEndLatencyMs
    self.avSyncOffsetMs = avSyncOffsetMs
    self.isUnityPassthrough = isUnityPassthrough
    self.deliveryMode = deliveryMode
    self.muteHostAudio = muteHostAudio
    self.captureSourceRate = captureSourceRate
    self.capturePath = capturePath
  }

  public var codecDisplayLabel: String {
    switch codec {
    case .pcmInt16LE: "PCM 48k"
    case .opus: "Opus 48k"
    case .aacELD: "ELD 48k"
    }
  }

  public var profileDisplayLabel: String {
    switch profile {
    case .auto: "自动"
    case .pcmLossless: "无损 PCM"
    case .opusHigh: "Opus 高音质"
    case .opusStandard: "Opus 标准"
    case .legacyAACELD: "兼容 AAC-ELD"
    }
  }

  public var deliveryModeDisplayLabel: String {
    switch deliveryMode {
    case .qualityPriority: "可靠"
    case .lowLatency: "低延迟"
    case nil: isFramedStream ? "低延迟" : "兼容"
    }
  }

  public var deliveryModeDetailLabel: String {
    switch deliveryMode {
    case .qualityPriority: "音质优先（可靠零丢包）"
    case .lowLatency: "低延迟（QUIC Datagram）"
    case nil: isFramedStream ? "低延迟（默认）" : "兼容模式"
    }
  }

  public var muteHostAudioDisplayLabel: String? {
    guard let muteHostAudio else { return nil }
    return muteHostAudio ? "Mac 静音" : "Mac 同响"
  }

  public var captureSourceRateDisplayLabel: String? {
    guard let captureSourceRate, captureSourceRate > 0 else { return nil }
    return String(format: "%.1f kHz", Double(captureSourceRate) / 1000.0)
  }

  public var isCaptureSourceRateMismatched: Bool {
    guard let captureSourceRate, captureSourceRate > 0 else { return false }
    return abs(Double(captureSourceRate) - 48_000.0) > 100.0
  }

  public var effectiveLossPct: Double {
    isFramedStream ? sequenceLossPct : gapLossPct
  }

  public var isHardwareSampleRateMismatched: Bool {
    hardwareSampleRateHz > 0 && abs(hardwareSampleRateHz - 48_000.0) > 100.0
  }

  public var compactPrimaryOverlayLine: String {
    var parts: [String] = [codecDisplayLabel]
    if let deliveryMode {
      parts.append(deliveryMode == .qualityPriority ? "可靠" : "低延迟")
    }
    if measuredBitrateKbps >= 1 {
      parts.append("\(Int(measuredBitrateKbps.rounded()))kbps")
    }
    if isHardwareSampleRateMismatched {
      parts.append(String(format: "HW %.1fk!", hardwareSampleRateHz / 1000.0))
    }
    parts.append("Buf \(Int(bufferedMs.rounded()))/\(Int(targetLevelMs.rounded()))ms")
    parts.append("UR \(recentUnderrunCount)")
    parts.append("Loss \(String(format: "%.1f", effectiveLossPct))%")
    if endToEndLatencyMs > 0 {
      parts.append("E2E \(Int(endToEndLatencyMs.rounded()))ms")
    }
    if let avSyncOffsetMs {
      let sign = avSyncOffsetMs >= 0 ? "+" : ""
      parts.append("A/V \(sign)\(Int(avSyncOffsetMs.rounded()))ms")
    }
    return parts.joined(separator: " · ")
  }

  public var compactCaptureOverlayLine: String? {
    var parts: [String] = []
    if let capturePath, !capturePath.isEmpty {
      parts.append(capturePath)
    }
    if let captureSourceRateDisplayLabel {
      parts.append(captureSourceRateDisplayLabel)
    }
    if let muteHostAudioDisplayLabel {
      parts.append(muteHostAudioDisplayLabel)
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  public var compactOverlayLine: String {
    [compactPrimaryOverlayLine, compactCaptureOverlayLine]
      .compactMap { $0 }
      .joined(separator: " · ")
  }
}

private protocol RenderOutputSink {
  func write(frame: Int, channel: Int, sample: Float)
  func zero(startFrame: Int, endFrame: Int)
}

private struct PlanarOutputSink: RenderOutputSink {
  let abl: UnsafeMutableAudioBufferListPointer
  let channelCount: Int

  @inline(__always)
  func write(frame: Int, channel: Int, sample: Float) {
    abl[channel].mData!.assumingMemoryBound(to: Float.self)[frame] = sample
  }

  @inline(__always)
  func zero(startFrame: Int, endFrame: Int) {
    let count = endFrame - startFrame
    guard count > 0 else { return }
    let byteCount = count * MemoryLayout<Float>.size
    for channel in 0..<channelCount {
      let dst = abl[channel].mData!.assumingMemoryBound(to: Float.self)
      memset(dst + startFrame, 0, byteCount)
    }
  }
}

private struct InterleavedOutputSink: RenderOutputSink {
  let base: UnsafeMutablePointer<Float>
  let channelCount: Int

  @inline(__always)
  func write(frame: Int, channel: Int, sample: Float) {
    base[frame * channelCount + channel] = sample
  }

  @inline(__always)
  func zero(startFrame: Int, endFrame: Int) {
    let count = endFrame - startFrame
    guard count > 0 else { return }
    memset(
      base + startFrame * channelCount,
      0,
      count * channelCount * MemoryLayout<Float>.size
    )
  }
}

/// Real-time-safe planar Float32 adaptive jitter buffer designed for `AVAudioSourceNode` pull rendering.
///
/// Key Item 102 invariants:
/// - **Zero real-time allocations / ObjC / async / logging:** `render(into:frameCount:)` only acquires a pre-allocated
///   `os_unfair_lock`, reads/writes into pre-allocated planar Float32 buffers, and executes pure scalar DSP math.
/// - **Low-latency codec-tiered targets:** LAN PCM16 targets `25 ms` (`20..80 ms`, `120 ms` hard ceiling) to stay
///   tightly synchronized with video (`~20 ms`); WAN Opus targets `45 ms` (`40..180 ms`, `240 ms` hard ceiling).
/// - **No violent mid-stream sample trimming:** Normal fill fluctuations are absorbed smoothly via PI drift control.
///   Only catastrophic stalls exceeding `hardMaxBufferMs` or explicit Host `.discontinuity` perform a clean cosine
///   fade-out → fade-in reposition.
/// - **Bit-exact unity passthrough + 16-tap Kaiser-Sinc polyphase resampler:** When `abs(resampleRatio - 1.0) <= 1e-6`
///   and `abs(readPhase) < 1e-6`, samples pass bit-identically with zero DSP coloration. When drift tracking engages,
///   a precomputed 64-phase × 16-tap Kaiser-windowed sinc filter (>85 dB stopband attenuation) replaces 4-tap Catmull-Rom.
/// - **Pitch-imperceptible PI controller (`[0.9990, 1.0010]`):** ±0.10% (±1.7 cents) ceiling, `8.0 ms` deadband,
///   `0.0002 /s` max slew, and `5.0 s` fill smoothing eliminate audible pitch wow/flutter on bursty Wi-Fi.
/// - **0 dB linear passthrough:** Removed `0.98` `tanhf` soft clipping; uses finite `[-1.0, 1.0]` safety clamping only.
/// - **Sequence-accurate packet loss & WSOLA PLC:** Tracks real `AudioPacket.sequence` gaps and out-of-order arrivals.
final class AdaptiveAudioJitterBuffer: @unchecked Sendable {
  struct Configuration: Equatable, Sendable {
    var initialTargetMs: Double = 45.0
    var minTargetMs: Double = 40.0
    var maxTargetMs: Double = 180.0
    var minRebufferMs: Double = 35.0
    var highWatermarkMarginMs: Double = 135.0
    var minHighWatermarkMs: Double = 180.0
    var hardMaxBufferMs: Double = 240.0
    var trimTargetHeadroomMs: Double = 10.0
    var fadeDurationMs: Double = 5.0
    var maxJitterSampleGapMs: Double = 500.0
    var downAdjustIntervalSec: Double = 4.0
    var downAdjustCooldownAfterUnderrunSec: Double = 15.0
    var maxDownStepMs: Double = 2.5
    var downHysteresisMs: Double = 4.0
    var jitterMultiplier: Double = 2.5
    var underrunBoostStepMs: Double = 15.0
    var maxUnderrunBoostMs: Double = 90.0

    // Tightened PI clock-drift micro-resampler parameters (±0.10%, imperceptible pitch shift).
    var minResampleRatio: Double = 0.9990
    var maxResampleRatio: Double = 1.0010
    var piProportionalGain: Double = 0.000025
    var piIntegralGain: Double = 0.0000015
    var piDeadbandMs: Double = 8.0
    var piMaxIntegralOffset: Double = 0.0008
    var resampleMaxSlewPerSec: Double = 0.0002
    var smoothedBufferedTimeConstantSec: Double = 5.0

    // Pitch-synchronous WSOLA PLC parameters.
    var plcHoldMs: Double = 30.0
    var plcFadeOutEndMs: Double = 70.0
    var plcUnvoicedHoldMs: Double = 15.0
    var plcUnvoicedFadeOutEndMs: Double = 40.0
    var plcMinResumeMs: Double = 20.0

    static let lanPCM16 = Configuration(
      initialTargetMs: 25.0,
      minTargetMs: 20.0,
      maxTargetMs: 80.0,
      minRebufferMs: 20.0,
      highWatermarkMarginMs: 70.0,
      minHighWatermarkMs: 95.0,
      hardMaxBufferMs: 120.0,
      trimTargetHeadroomMs: 5.0,
      underrunBoostStepMs: 10.0,
      maxUnderrunBoostMs: 45.0,
      plcMinResumeMs: 15.0
    )

    static let wanOpus = Configuration(
      initialTargetMs: 45.0,
      minTargetMs: 40.0,
      maxTargetMs: 180.0,
      minRebufferMs: 35.0,
      highWatermarkMarginMs: 135.0,
      minHighWatermarkMs: 180.0,
      hardMaxBufferMs: 240.0,
      trimTargetHeadroomMs: 10.0,
      underrunBoostStepMs: 20.0,
      maxUnderrunBoostMs: 100.0,
      plcMinResumeMs: 20.0
    )

    static let legacyAACELD = Configuration(
      initialTargetMs: 60.0,
      minTargetMs: 45.0,
      maxTargetMs: 180.0,
      minRebufferMs: 45.0,
      highWatermarkMarginMs: 135.0,
      minHighWatermarkMs: 180.0,
      hardMaxBufferMs: 240.0,
      trimTargetHeadroomMs: 10.0,
      underrunBoostStepMs: 20.0,
      maxUnderrunBoostMs: 100.0,
      plcMinResumeMs: 20.0
    )

    static let qualityPriority = Configuration(
      initialTargetMs: 160.0,
      minTargetMs: 140.0,
      maxTargetMs: 220.0,
      minRebufferMs: 140.0,
      highWatermarkMarginMs: 120.0,
      minHighWatermarkMs: 280.0,
      hardMaxBufferMs: 360.0,
      trimTargetHeadroomMs: 15.0,
      downAdjustIntervalSec: 8.0,
      downAdjustCooldownAfterUnderrunSec: 25.0,
      maxDownStepMs: 2.0,
      downHysteresisMs: 8.0,
      jitterMultiplier: 2.5,
      underrunBoostStepMs: 20.0,
      maxUnderrunBoostMs: 80.0,
      piDeadbandMs: 25.0,
      plcMinResumeMs: 40.0
    )

    static func preset(for codec: AudioWireCodec) -> Configuration {
      switch codec {
      case .pcmInt16LE: .lanPCM16
      case .opus: .wanOpus
      case .aacELD: .legacyAACELD
      }
    }

    static func preset(for streamConfig: AudioStreamConfig) -> Configuration {
      if streamConfig.deliveryMode == .qualityPriority {
        return .qualityPriority
      }
      return preset(for: streamConfig.codec)
    }
  }

  private enum PlaybackMode {
    case prebuffering
    case playing
    case concealing
    case fadingOut
  }

  private struct TelemetryBucket1s {
    var underruns: Int = 0
    var plcFrames: Int = 0
    var receivedPackets: Int = 0
    var confirmedLostPackets: Int = 0
    var receivedBytes: Int = 0
    var valid: Bool = false
  }

  private static let maxIntervalSamplesPerWindow = 256
  private static let rollingBucketCount = 10
  private static let entryContinuityFrames = 32

  // 16-tap 64-phase Kaiser-windowed sinc polyphase table (zero real-time allocation).
  private static let sincTapCount = 16
  private static let sincHalfWidth = 8
  private static let sincPhaseCount = 64
  private static let pastHistoryCapacity = 8
  private static let pastHistoryMask = 7

  private static let sincPolyphaseTable: [Float] = {
    let beta = 8.5
    let fc = 0.50
    let invI0Beta = 1.0 / besselI0(beta)
    var table = [Float](repeating: 0, count: (sincPhaseCount + 1) * sincTapCount)

    for phase in 0...sincPhaseCount {
      let frac = Double(phase) / Double(sincPhaseCount)
      var row = [Double](repeating: 0, count: sincTapCount)
      var sum = 0.0
      for tap in 0..<sincTapCount {
        let k = tap - (sincHalfWidth - 1) // -7 ... +8
        let x = frac - Double(k)
        let normX = x / Double(sincHalfWidth)
        if abs(normX) <= 1.0 {
          let arg = 2.0 * fc * x
          let sinc = abs(arg) < 1e-12 ? 1.0 : (sin(Double.pi * arg) / (Double.pi * arg))
          let wArg = beta * sqrt(max(0.0, 1.0 - normX * normX))
          let kaiser = besselI0(wArg) * invI0Beta
          let weight = sinc * kaiser
          row[tap] = weight
          sum += weight
        }
      }
      let invSum = sum != 0 ? (1.0 / sum) : 1.0
      let baseIdx = phase * sincTapCount
      for tap in 0..<sincTapCount {
        table[baseIdx + tap] = Float(row[tap] * invSum)
      }
    }
    return table
  }()

  private static func besselI0(_ x: Double) -> Double {
    var sum = 1.0
    var term = 1.0
    let halfX = x * 0.5
    let halfXSq = halfX * halfX
    for k in 1...28 {
      term *= halfXSq / Double(k * k)
      sum += term
      if term < 1e-15 * sum {
        break
      }
    }
    return sum
  }

  private(set) var config: Configuration

  /// Allocated once and never moved, as required for `os_unfair_lock` in Swift.
  private let lockPtr: UnsafeMutablePointer<os_unfair_lock_s>

  private var sampleRate: Double
  private var channelCount: Int
  private var capacityFrames: Int
  private var capacityMask: Int
  private var fadeFrames: Int

  // Pre-allocated playback ring & sample-continuity scratchpads.
  private var storage: UnsafeMutablePointer<Float>
  private var pastReadSamples: UnsafeMutablePointer<Float>
  private var pastReadWriteIndex: Int = 0
  private var lastOutputSample: UnsafeMutablePointer<Float>
  private var fadeOutStartSample: UnsafeMutablePointer<Float>

  // Pre-allocated WSOLA PLC history & tile buffers.
  private var historyCapacityFrames: Int
  private var historyMask: Int
  private var historyStorage: UnsafeMutablePointer<Float>
  private var historyMono: UnsafeMutablePointer<Float>
  private var plcMinLagFrames: Int
  private var plcMaxLagFrames: Int
  private var plcTile: UnsafeMutablePointer<Float>
  private var plcEntryDiff: UnsafeMutablePointer<Float>
  private var plcCrossfadeTail: UnsafeMutablePointer<Float>

  // Pre-allocated rolling telemetry scratchpads (no heap allocations in push/render).
  private var intervalSamples: UnsafeMutablePointer<Double>
  private var intervalScratch: UnsafeMutablePointer<Double>
  private var rollingBuckets: UnsafeMutablePointer<TelemetryBucket1s>

  // Ring & playback state.
  private var readIndex: Int = 0
  private var writeIndex: Int = 0
  private var bufferedFrames: Int = 0
  private var mode: PlaybackMode = .prebuffering

  private var fadeInRemaining: Int = 0
  private var fadeInTotal: Int = 0
  private var fadeOutCursor: Int = 0
  private var fadeOutTotal: Int = 0
  private var resumePlayingAfterFadeOut: Bool = false

  private var hostSilencePending: Bool = false
  private var flushShortBurstNow: Bool = false
  private var rebufferAfterUnderrun: Bool = false
  private var underrunNeedsTimestamp: Bool = false

  // Micro-resampler + PI clock-drift controller state.
  private var readPhase: Double = 0.0
  private var resampleRatio: Double = 1.0
  private var smoothedBufferedMs: Double = 0.0
  private var hasSmoothedBufferedMs: Bool = false
  private var driftIntegralRatio: Double = 0.0

  // WSOLA PLC state.
  private var historyWriteIndex: Int = 0
  private var historyValidFrames: Int = 0
  private var plcPeriodFrames: Int = 0
  private var plcCursor: Int = 0
  private var plcSamplesGenerated: Int = 0
  private var plcIsVoiced: Bool = true
  private var plcHoldFrames: Int = 0
  private var plcMaxFrames: Int = 0
  private var plcEntryFadeTotal: Int = 0
  private var plcCrossfadeRemaining: Int = 0
  private var plcCrossfadeTotal: Int = 0

  // Adaptive jitter & burst-gap estimator state.
  private var hasLastArrival: Bool = false
  private var lastArrivalSec: Double = 0
  private var lastPacketDurationMs: Double = 10.0
  private var jitterMs: Double = 0
  private var peakJitterMs: Double = 0
  private var burstGapEnvelopeMs: Double = 0
  private var underrunBoostMs: Double = 0
  private var lossBoostMs: Double = 0
  private var targetLevelMs: Double
  private var lastTargetAdjustSec: Double = 0
  private var lastUnderrunTimeSec: Double = -1000
  private var lastBoostDecaySec: Double = 0

  // Gap-loss fallback state (for unframed v0.1.4 streams).
  private var pendingGapCredit: Int = 0
  private var currentBurstPackets: Int = 0

  // Framed sequence tracking (Item 102).
  private var isFramedStream: Bool = false
  private var hasSequenceBaseline: Bool = false
  private var expectedNextSequence: UInt32 = 0
  private var totalSeqReceived: Int = 0
  private var totalSeqLost: Int = 0
  private var totalSeqOutOfOrder: Int = 0

  // Stream & hardware timing metadata (Item 102).
  private var streamCodec: AudioWireCodec = .aacELD
  private var streamProfile: AudioProfile = .legacyAACELD
  private var streamGeneration: UInt8 = 0
  private var appliedStreamGeneration: UInt8? = nil
  private var streamPrimingFrames: Int = 240
  private var streamDeliveryMode: AudioDeliveryMode? = nil
  private var streamMuteHostAudio: Bool? = nil
  private var streamCaptureSourceRate: Int? = nil
  private var streamCapturePath: String? = nil
  private var hardwareSampleRateHz: Double = 48_000
  private var hardwareOutputLatencyMs: Double = 0
  private var latestCaptureDelayUs: UInt32 = 0
  private var hasLatestAudioTiming: Bool = false
  private var latestAudioSentAtUs: UInt64 = 0
  private var latestAudioArrivalLocalUs: UInt64 = 0
  private var latestAudioBufferedFramesAhead: Int = 0

  // 1-second & 10-second telemetry aggregation state.
  private var underrunCount: Int = 0
  private var overflowTrimCount: Int = 0
  private var overflowFramesDropped: Int = 0
  private var totalPlcFrames: Int = 0
  private var hostSilenceMarkerCount: Int = 0
  private var lastRenderQuantumFrames: Int = 0
  private var hasAudibleAudioArrival: Bool = false
  private var lastAudibleArrivalSec: Double = 0
  private var lastHostSilenceSec: Double = 0
  private var isInHostSilence: Bool = false

  private var hasWindowStart: Bool = false
  private var windowStartSec: Double = 0
  private var intervalCount: Int = 0
  private var currentWinMinFrames: Int = Int.max
  private var currentWinMaxFrames: Int = 0
  private var currentWinUnderruns: Int = 0
  private var currentWinPlcFrames: Int = 0
  private var currentWinReceivedPackets: Int = 0
  private var currentWinLostPackets: Int = 0
  private var currentWinReceivedBytes: Int = 0
  private var currentWinMaxBurstSpanMs: Double = 0

  private var hasPublishedWindow: Bool = false
  private var publishedMinBufferedMs: Double = 0
  private var publishedMaxBufferedMs: Double = 0
  private var publishedArrivalP50Ms: Double = 0
  private var publishedArrivalP95Ms: Double = 0
  private var publishedArrivalMaxMs: Double = 0
  private var publishedBurstSpanMs: Double = 0
  private var publishedBitrateKbps: Double = 0
  private var bucketCursor: Int = 0
  private var streamFirstByteArrivalSec: Double? = nil
  private var totalBytesReceived: Int = 0

  init(
    sampleRate: Double = 48_000,
    channels: Int = 2,
    configuration: Configuration = .wanOpus
  ) {
    let validRate = max(8_000, sampleRate)
    let validChannels = max(1, channels)
    let capacity = Self.nextPowerOfTwo(max(4096, Int(ceil(validRate * 0.65))))
    let historyCapacity = Self.nextPowerOfTwo(max(512, Int(ceil(validRate * 0.040))))
    let minLag = max(24, Int((validRate * 2.5 / 1000.0).rounded()))
    let maxLag = max(minLag + 16, Int((validRate * 16.0 / 1000.0).rounded()))
    let fades = max(16, Int((validRate * configuration.fadeDurationMs / 1000.0).rounded()))

    self.config = configuration
    self.sampleRate = validRate
    self.channelCount = validChannels
    self.capacityFrames = capacity
    self.capacityMask = capacity - 1
    self.fadeFrames = fades
    self.targetLevelMs = configuration.initialTargetMs
    self.smoothedBufferedMs = configuration.initialTargetMs
    self.hardwareSampleRateHz = validRate

    self.historyCapacityFrames = historyCapacity
    self.historyMask = historyCapacity - 1
    self.plcMinLagFrames = minLag
    self.plcMaxLagFrames = min(maxLag, historyCapacity / 2)

    self.lockPtr = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
    self.lockPtr.initialize(to: os_unfair_lock_s())

    self.storage = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * capacity)
    self.storage.initialize(repeating: 0, count: validChannels * capacity)

    self.pastReadSamples = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * Self.pastHistoryCapacity)
    self.pastReadSamples.initialize(repeating: 0, count: validChannels * Self.pastHistoryCapacity)

    self.lastOutputSample = UnsafeMutablePointer<Float>.allocate(capacity: validChannels)
    self.lastOutputSample.initialize(repeating: 0, count: validChannels)

    self.fadeOutStartSample = UnsafeMutablePointer<Float>.allocate(capacity: validChannels)
    self.fadeOutStartSample.initialize(repeating: 0, count: validChannels)

    self.historyStorage = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * historyCapacity)
    self.historyStorage.initialize(repeating: 0, count: validChannels * historyCapacity)

    self.historyMono = UnsafeMutablePointer<Float>.allocate(capacity: historyCapacity)
    self.historyMono.initialize(repeating: 0, count: historyCapacity)

    self.plcTile = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * self.plcMaxLagFrames)
    self.plcTile.initialize(repeating: 0, count: validChannels * self.plcMaxLagFrames)

    self.plcEntryDiff = UnsafeMutablePointer<Float>.allocate(capacity: validChannels)
    self.plcEntryDiff.initialize(repeating: 0, count: validChannels)

    self.plcCrossfadeTail = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * fades)
    self.plcCrossfadeTail.initialize(repeating: 0, count: validChannels * fades)

    self.intervalSamples = UnsafeMutablePointer<Double>.allocate(capacity: Self.maxIntervalSamplesPerWindow)
    self.intervalSamples.initialize(repeating: 0, count: Self.maxIntervalSamplesPerWindow)

    self.intervalScratch = UnsafeMutablePointer<Double>.allocate(capacity: Self.maxIntervalSamplesPerWindow)
    self.intervalScratch.initialize(repeating: 0, count: Self.maxIntervalSamplesPerWindow)

    self.rollingBuckets = UnsafeMutablePointer<TelemetryBucket1s>.allocate(capacity: Self.rollingBucketCount)
    self.rollingBuckets.initialize(repeating: TelemetryBucket1s(), count: Self.rollingBucketCount)
  }

  deinit {
    storage.deinitialize(count: channelCount * capacityFrames)
    storage.deallocate()

    pastReadSamples.deinitialize(count: channelCount * Self.pastHistoryCapacity)
    pastReadSamples.deallocate()

    lastOutputSample.deinitialize(count: channelCount)
    lastOutputSample.deallocate()

    fadeOutStartSample.deinitialize(count: channelCount)
    fadeOutStartSample.deallocate()

    historyStorage.deinitialize(count: channelCount * historyCapacityFrames)
    historyStorage.deallocate()

    historyMono.deinitialize(count: historyCapacityFrames)
    historyMono.deallocate()

    plcTile.deinitialize(count: channelCount * plcMaxLagFrames)
    plcTile.deallocate()

    plcEntryDiff.deinitialize(count: channelCount)
    plcEntryDiff.deallocate()

    plcCrossfadeTail.deinitialize(count: channelCount * fadeFrames)
    plcCrossfadeTail.deallocate()

    intervalSamples.deinitialize(count: Self.maxIntervalSamplesPerWindow)
    intervalSamples.deallocate()

    intervalScratch.deinitialize(count: Self.maxIntervalSamplesPerWindow)
    intervalScratch.deallocate()

    rollingBuckets.deinitialize(count: Self.rollingBucketCount)
    rollingBuckets.deallocate()

    lockPtr.deinitialize(count: 1)
    lockPtr.deallocate()
  }

  static func monotonicNowSeconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) * 1e-9
  }

  static func monotonicNowMicroseconds() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000
  }

  var stats: AudioJitterStats {
    stats(rttMs: 0, videoReference: nil)
  }

  func stats(
    rttMs: Double = 0,
    videoReference: (sentAtUs: UInt64, arrivalLocalUs: UInt64, pipelineWaitUs: UInt64)? = nil
  ) -> AudioJitterStats {
    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }

    var recentUnderruns = currentWinUnderruns
    var recentPlcFrames = currentWinPlcFrames
    var recentReceived = currentWinReceivedPackets
    var recentLost = currentWinLostPackets
    for idx in 0..<Self.rollingBucketCount where rollingBuckets[idx].valid {
      recentUnderruns += rollingBuckets[idx].underruns
      recentPlcFrames += rollingBuckets[idx].plcFrames
      recentReceived += rollingBuckets[idx].receivedPackets
      recentLost += rollingBuckets[idx].confirmedLostPackets
    }

    let minBufferedMs: Double
    let maxBufferedMs: Double
    let p50Ms: Double
    let p95Ms: Double
    let maxGapMs: Double
    let burstSpanMs: Double
    let measuredBitrateKbps: Double
    let nowSec = Self.monotonicNowSeconds()

    if hasPublishedWindow {
      minBufferedMs = publishedMinBufferedMs
      maxBufferedMs = publishedMaxBufferedMs
      p50Ms = publishedArrivalP50Ms
      p95Ms = publishedArrivalP95Ms
      maxGapMs = publishedArrivalMaxMs
      burstSpanMs = max(publishedBurstSpanMs, currentWinMaxBurstSpanMs)
      measuredBitrateKbps = publishedBitrateKbps
    } else {
      let minFrames = currentWinMinFrames == Int.max ? bufferedFrames : currentWinMinFrames
      let maxFrames = max(currentWinMaxFrames, bufferedFrames)
      minBufferedMs = framesToMs(minFrames)
      maxBufferedMs = framesToMs(maxFrames)
      let live = computeCurrentWindowPercentilesLocked()
      p50Ms = live.p50
      p95Ms = live.p95
      maxGapMs = live.max
      burstSpanMs = currentWinMaxBurstSpanMs
      if let firstSec = streamFirstByteArrivalSec, nowSec > firstSec + 0.05, totalBytesReceived > 0 {
        measuredBitrateKbps = (Double(totalBytesReceived) * 8.0) / max(0.05, nowSec - firstSec) / 1000.0
      } else {
        measuredBitrateKbps = 0
      }
    }

    let totalExpected = recentReceived + recentLost
    let recentLossPct = totalExpected > 0
      ? min(100.0, (Double(recentLost) / Double(totalExpected)) * 100.0)
      : 0.0

    let cumulativeSeqExpected = totalSeqReceived + totalSeqLost
    let sequenceLossPct: Double = if isFramedStream && cumulativeSeqExpected > 0 {
      recentLossPct
    } else {
      0.0
    }

    let currentBufferedMs = framesToMs(bufferedFrames)
    let timeSinceLastAudible = hasAudibleAudioArrival
      ? max(0.0, nowSec - lastAudibleArrivalSec)
      : Double.infinity
    let hostSilenceElapsed = isInHostSilence
      ? max(0.0, nowSec - lastHostSilenceSec)
      : 0.0
    let inProlongedHostSilence = isInHostSilence && hostSilenceElapsed >= 3.0 && currentBufferedMs <= 0.5
    let isAudioActivelyPlaying = hasAudibleAudioArrival
      && timeSinceLastAudible < 3.0
      && !inProlongedHostSilence

    let captureDelayMs = Double(latestCaptureDelayUs) / 1000.0
    let primingMs = (Double(streamPrimingFrames) / 48.0)
    let oneWayRttMs = max(0.0, rttMs) * 0.5
    let e2eMs = captureDelayMs + primingMs + oneWayRttMs + jitterMs + currentBufferedMs + hardwareOutputLatencyMs

    var avSyncOffsetMs: Double? = nil
    if isFramedStream, hasLatestAudioTiming, let videoRef = videoReference {
      let arrivalSkewUs = abs(Int64(bitPattern: latestAudioArrivalLocalUs) &- Int64(bitPattern: videoRef.arrivalLocalUs))
      if arrivalSkewUs <= 10_000_000 {
        let audioOriginUs = latestAudioSentAtUs &- UInt64(latestCaptureDelayUs)
        let queueAheadUs = UInt64(
          max(0.0, (framesToMs(latestAudioBufferedFramesAhead) + hardwareOutputLatencyMs) * 1000.0)
        )
        let audioPlayLocalUs = latestAudioArrivalLocalUs &+ queueAheadUs
        let videoPlayLocalUs = videoRef.arrivalLocalUs &+ videoRef.pipelineWaitUs
        let audioOffset = Int64(bitPattern: audioPlayLocalUs) &- Int64(bitPattern: audioOriginUs)
        let videoOffset = Int64(bitPattern: videoPlayLocalUs) &- Int64(bitPattern: videoRef.sentAtUs)
        let deltaMs = Double(audioOffset &- videoOffset) / 1000.0
        if deltaMs.isFinite, abs(deltaMs) < 10_000.0 {
          avSyncOffsetMs = deltaMs
        }
      }
    }

    let isUnityPassthrough = abs(resampleRatio - 1.0) <= 1e-6 && abs(readPhase) < 1e-6

    return AudioJitterStats(
      bufferedMs: currentBufferedMs,
      targetLevelMs: targetLevelMs,
      minBufferedMs: minBufferedMs,
      maxBufferedMs: maxBufferedMs,
      estimatedJitterMs: jitterMs,
      isPrebuffering: mode == .prebuffering,
      isConcealing: mode == .concealing,
      underrunCount: underrunCount,
      recentUnderrunCount: recentUnderruns,
      overflowTrimCount: overflowTrimCount,
      overflowFramesDropped: overflowFramesDropped,
      plcFramesMs: framesToMs(totalPlcFrames),
      recentPlcFramesMs: framesToMs(recentPlcFrames),
      arrivalIntervalP50Ms: p50Ms,
      arrivalIntervalP95Ms: p95Ms,
      arrivalIntervalMaxMs: maxGapMs,
      burstSpanMs: burstSpanMs,
      gapLossPct: recentLossPct,
      estimatedDriftPpm: driftIntegralRatio * 1_000_000.0,
      resampleRatio: resampleRatio,
      hostSilenceMarkerCount: hostSilenceMarkerCount,
      renderQuantumFrames: lastRenderQuantumFrames,
      isAudioActivelyPlaying: isAudioActivelyPlaying,
      codec: streamCodec,
      profile: streamProfile,
      generation: streamGeneration,
      isFramedStream: isFramedStream,
      measuredBitrateKbps: measuredBitrateKbps,
      sequenceLossPct: sequenceLossPct,
      outOfOrderPacketCount: totalSeqOutOfOrder,
      hardwareSampleRateHz: hardwareSampleRateHz,
      hardwareOutputLatencyMs: hardwareOutputLatencyMs,
      endToEndLatencyMs: e2eMs,
      avSyncOffsetMs: avSyncOffsetMs,
      isUnityPassthrough: isUnityPassthrough,
      deliveryMode: streamDeliveryMode,
      muteHostAudio: streamMuteHostAudio,
      captureSourceRate: streamCaptureSourceRate,
      capturePath: streamCapturePath
    )
  }

  /// Applies updated latency/PI configuration dynamically (e.g. LAN PCM16 vs WAN Opus hot-switch).
  func applyConfiguration(_ newConfig: Configuration, resetEstimator: Bool = false) {
    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }
    config = newConfig
    if resetEstimator {
      targetLevelMs = newConfig.initialTargetMs
      underrunBoostMs = 0
      lossBoostMs = 0
      resampleRatio = 1.0
      driftIntegralRatio = 0.0
      smoothedBufferedMs = newConfig.initialTargetMs
      hasSmoothedBufferedMs = false
      hasSequenceBaseline = false
      expectedNextSequence = 0
    } else {
      targetLevelMs = min(newConfig.maxTargetMs, max(newConfig.minTargetMs, newConfig.initialTargetMs))
      resampleRatio = min(newConfig.maxResampleRatio, max(newConfig.minResampleRatio, resampleRatio))
      driftIntegralRatio = min(newConfig.piMaxIntegralOffset, max(-newConfig.piMaxIntegralOffset, driftIntegralRatio))
      hasSmoothedBufferedMs = false
    }
  }

  func updateStreamMetadata(config streamConfig: AudioStreamConfig) {
    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }
    let generationChanged = (appliedStreamGeneration != streamConfig.generation)
    appliedStreamGeneration = streamConfig.generation
    streamCodec = streamConfig.codec
    streamProfile = streamConfig.profile
    streamGeneration = streamConfig.generation
    streamPrimingFrames = max(0, streamConfig.primingFrames)
    isFramedStream = streamConfig.profile != .legacyAACELD || streamConfig.generation > 0
    streamDeliveryMode = streamConfig.deliveryMode
    streamMuteHostAudio = streamConfig.muteHostAudio
    streamCaptureSourceRate = streamConfig.captureSourceRate
    streamCapturePath = streamConfig.capturePath
    if generationChanged {
      hasSequenceBaseline = false
      expectedNextSequence = 0
    }
  }

  func updateHardwareAudioInfo(sampleRateHz: Double, outputLatencyMs: Double) {
    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }
    if sampleRateHz > 0 {
      hardwareSampleRateHz = sampleRateHz
    }
    hardwareOutputLatencyMs = max(0, outputLatencyMs)
  }

  /// Reconfigures buffer geometry when sample rate or channel layout changes.
  /// Must be called before starting (or while restarting) the audio engine, never from the render callback.
  func reconfigure(sampleRate: Double, channels: Int) {
    let validRate = max(8_000, sampleRate)
    let validChannels = max(1, channels)

    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }

    if validRate == self.sampleRate && validChannels == self.channelCount {
      resetLocked(resetEstimator: false)
      return
    }

    let newCapacity = Self.nextPowerOfTwo(max(4096, Int(ceil(validRate * 0.65))))
    let newHistoryCapacity = Self.nextPowerOfTwo(max(512, Int(ceil(validRate * 0.040))))
    let newMinLag = max(24, Int((validRate * 2.5 / 1000.0).rounded()))
    let newMaxLag = min(max(newMinLag + 16, Int((validRate * 16.0 / 1000.0).rounded())), newHistoryCapacity / 2)
    let newFadeFrames = max(16, Int((validRate * config.fadeDurationMs / 1000.0).rounded()))

    storage.deinitialize(count: channelCount * capacityFrames)
    storage.deallocate()
    pastReadSamples.deinitialize(count: channelCount * Self.pastHistoryCapacity)
    pastReadSamples.deallocate()
    lastOutputSample.deinitialize(count: channelCount)
    lastOutputSample.deallocate()
    fadeOutStartSample.deinitialize(count: channelCount)
    fadeOutStartSample.deallocate()
    historyStorage.deinitialize(count: channelCount * historyCapacityFrames)
    historyStorage.deallocate()
    historyMono.deinitialize(count: historyCapacityFrames)
    historyMono.deallocate()
    plcTile.deinitialize(count: channelCount * plcMaxLagFrames)
    plcTile.deallocate()
    plcEntryDiff.deinitialize(count: channelCount)
    plcEntryDiff.deallocate()
    plcCrossfadeTail.deinitialize(count: channelCount * fadeFrames)
    plcCrossfadeTail.deallocate()

    self.sampleRate = validRate
    self.channelCount = validChannels
    self.capacityFrames = newCapacity
    self.capacityMask = newCapacity - 1
    self.fadeFrames = newFadeFrames
    self.historyCapacityFrames = newHistoryCapacity
    self.historyMask = newHistoryCapacity - 1
    self.plcMinLagFrames = newMinLag
    self.plcMaxLagFrames = newMaxLag

    self.storage = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * newCapacity)
    self.storage.initialize(repeating: 0, count: validChannels * newCapacity)
    self.pastReadSamples = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * Self.pastHistoryCapacity)
    self.pastReadSamples.initialize(repeating: 0, count: validChannels * Self.pastHistoryCapacity)
    self.lastOutputSample = UnsafeMutablePointer<Float>.allocate(capacity: validChannels)
    self.lastOutputSample.initialize(repeating: 0, count: validChannels)
    self.fadeOutStartSample = UnsafeMutablePointer<Float>.allocate(capacity: validChannels)
    self.fadeOutStartSample.initialize(repeating: 0, count: validChannels)
    self.historyStorage = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * newHistoryCapacity)
    self.historyStorage.initialize(repeating: 0, count: validChannels * newHistoryCapacity)
    self.historyMono = UnsafeMutablePointer<Float>.allocate(capacity: newHistoryCapacity)
    self.historyMono.initialize(repeating: 0, count: newHistoryCapacity)
    self.plcTile = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * newMaxLag)
    self.plcTile.initialize(repeating: 0, count: validChannels * newMaxLag)
    self.plcEntryDiff = UnsafeMutablePointer<Float>.allocate(capacity: validChannels)
    self.plcEntryDiff.initialize(repeating: 0, count: validChannels)
    self.plcCrossfadeTail = UnsafeMutablePointer<Float>.allocate(capacity: validChannels * newFadeFrames)
    self.plcCrossfadeTail.initialize(repeating: 0, count: validChannels * newFadeFrames)

    resetLocked(resetEstimator: true)
  }

  func reset(resetEstimator: Bool = true) {
    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }
    resetLocked(resetEstimator: resetEstimator)
  }

  /// Marks that the host explicitly transitioned to silence (`Data()` or `.silence` packet).
  /// Remaining buffered audio finishes and fades out cleanly without triggering underrun penalties or PLC.
  func markHostSilence(
    at arrivalTimeSec: Double = AdaptiveAudioJitterBuffer.monotonicNowSeconds(),
    sequence: UInt32? = nil,
    isFramed: Bool = false
  ) {
    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }

    advanceRollingWindowLocked(to: arrivalTimeSec)
    hostSilenceMarkerCount += 1
    isInHostSilence = true
    lastHostSilenceSec = arrivalTimeSec
    hasLastArrival = false
    pendingGapCredit = 0
    currentBurstPackets = 0
    rebufferAfterUnderrun = false
    if isFramed, let sequence {
      isFramedStream = true
      hasSequenceBaseline = true
      expectedNextSequence = sequence &+ 1
    }

    if bufferedFrames > 0 {
      hostSilencePending = true
      if mode == .prebuffering {
        // Short system sound (< target) followed immediately by silence marker: flush smoothly instead of stalling.
        flushShortBurstNow = true
      }
    } else if mode == .playing || mode == .concealing {
      hostSilencePending = true
      if mode == .concealing {
        flushShortBurstNow = true
      }
    }
  }

  /// Zero-copy planar push path used by `AudioStreamDecoder` (`.pcmInt16LE`, `.opus`, `.aacELD`).
  func pushPlanar(
    _ left: UnsafePointer<Float>,
    _ right: UnsafePointer<Float>,
    frameCount: Int,
    arrivalTimeSec: Double = AdaptiveAudioJitterBuffer.monotonicNowSeconds(),
    wireBytes: Int = 0,
    sequence: UInt32? = nil,
    sentAtUs: UInt64? = nil,
    captureDelayUs: UInt32? = nil,
    discontinuity: Bool = false
  ) {
    guard frameCount > 0 else { return }

    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }

    pushFramesLocked(
      frameCount: frameCount,
      sourceChannels: min(2, channelCount),
      arrivalTimeSec: arrivalTimeSec,
      wireBytes: wireBytes,
      sequence: sequence,
      sentAtUs: sentAtUs,
      captureDelayUs: captureDelayUs,
      discontinuity: discontinuity
    ) { channel, index in
      channel == 0 ? left[index] : right[index]
    }
  }

  /// Interleaved push path retained for backward compatibility and unit tests.
  func pushInterleaved(
    _ samples: UnsafePointer<Float>,
    frameCount: Int,
    channels: Int,
    arrivalTimeSec: Double = AdaptiveAudioJitterBuffer.monotonicNowSeconds(),
    wireBytes: Int = 0,
    sequence: UInt32? = nil,
    sentAtUs: UInt64? = nil,
    captureDelayUs: UInt32? = nil,
    discontinuity: Bool = false
  ) {
    guard frameCount > 0, channels > 0 else { return }

    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }

    pushFramesLocked(
      frameCount: frameCount,
      sourceChannels: channels,
      arrivalTimeSec: arrivalTimeSec,
      wireBytes: wireBytes,
      sequence: sequence,
      sentAtUs: sentAtUs,
      captureDelayUs: captureDelayUs,
      discontinuity: discontinuity
    ) { channel, index in
      if channels == 1 {
        return samples[index]
      }
      return channel < channels ? samples[index * channels + channel] : 0
    }
  }

  private func pushFramesLocked(
    frameCount: Int,
    sourceChannels: Int,
    arrivalTimeSec: Double,
    wireBytes: Int,
    sequence: UInt32?,
    sentAtUs: UInt64?,
    captureDelayUs: UInt32?,
    discontinuity: Bool,
    sampleAt: (Int, Int) -> Float
  ) {
    advanceRollingWindowLocked(to: arrivalTimeSec)

    if wireBytes > 0 {
      if streamFirstByteArrivalSec == nil {
        streamFirstByteArrivalSec = arrivalTimeSec
      }
      totalBytesReceived += wireBytes
      currentWinReceivedBytes += wireBytes
    }

    var detectedLostFramesForWSOLA = 0
    if let seq = sequence {
      isFramedStream = true
      if !hasSequenceBaseline || discontinuity {
        hasSequenceBaseline = true
        expectedNextSequence = seq &+ 1
        totalSeqReceived += 1
      } else {
        let delta = Int32(bitPattern: seq &- expectedNextSequence)
        if delta == 0 {
          expectedNextSequence = seq &+ 1
          totalSeqReceived += 1
        } else if delta > 0 && delta <= 200 {
          let lostPackets = Int(delta)
          totalSeqReceived += 1
          totalSeqLost += lostPackets
          currentWinLostPackets += lostPackets
          expectedNextSequence = seq &+ 1
          lossBoostMs = min(
            max(0.0, config.maxTargetMs - config.initialTargetMs),
            lossBoostMs + Double(lostPackets) * 4.0
          )
          if lostPackets <= 4 {
            detectedLostFramesForWSOLA = lostPackets * frameCount
          }
        } else if delta < 0 && delta >= -200 {
          // Out-of-order late or duplicate packet: drop cleanly without corrupting ring continuity.
          totalSeqOutOfOrder += 1
          return
        } else {
          // Large wrap or reset jump: re-lock sequence baseline cleanly.
          expectedNextSequence = seq &+ 1
          totalSeqReceived += 1
        }
      }
    }

    if discontinuity && mode == .playing && bufferedFrames > 0 {
      // Host signaled stream discontinuity (e.g. codec switch or backpressure drop):
      // cleanly drop stale pre-discontinuity audio and fade-out -> fade-in into the new timeline.
      readIndex = writeIndex
      bufferedFrames = 0
      readPhase = 0.0
      seedPastReadSamplesFromHeadLocked()
      hasSmoothedBufferedMs = false
      if !isLastOutputZeroLocked() {
        for channel in 0..<channelCount {
          fadeOutStartSample[channel] = lastOutputSample[channel]
        }
        fadeOutCursor = 0
        fadeOutTotal = fadeFrames
        resumePlayingAfterFadeOut = true
        mode = .fadingOut
      } else {
        mode = .prebuffering
      }
    }

    let wasSilencePending = hostSilencePending
    hostSilencePending = false
    flushShortBurstNow = false

    if underrunNeedsTimestamp {
      lastUnderrunTimeSec = arrivalTimeSec
      underrunNeedsTimestamp = false
    }

    let packetDurationMs = (Double(frameCount) / sampleRate) * 1000.0
    updateJitterEstimateLocked(
      arrivalTimeSec: arrivalTimeSec,
      packetDurationMs: packetDurationMs,
      trackIntervalLosses: !isFramedStream
    )

    if detectedLostFramesForWSOLA > 0 && mode == .playing && bufferedFrames >= plcMinLagFrames * 2 {
      synthesizeSequenceGapTailLocked(
        missingFrames: detectedLostFramesForWSOLA,
        incomingFrameCount: frameCount,
        incomingSampleAt: sampleAt
      )
    }

    var sourceOffset = 0
    var writeCount = frameCount
    if writeCount >= capacityFrames {
      sourceOffset = writeCount - (capacityFrames - 1)
      writeCount = capacityFrames - 1
    }

    // If audio resumed right after a host silence marker while buffered silence was nearly drained, restore target
    // cushion with inaudible zero frames before the new audio so playback does not immediately starve on the next burst.
    if wasSilencePending, mode == .playing, bufferedFrames > 0 {
      let targetFrames = msToFrames(targetLevelMs)
      if bufferedFrames < targetFrames, hasSilentTailLocked() {
        let maxPad = max(0, capacityFrames - 4 - bufferedFrames - writeCount)
        let padFrames = min(targetFrames - bufferedFrames, maxPad)
        if padFrames > 0 {
          zeroPadAtWriteLocked(count: padFrames)
          hasSmoothedBufferedMs = false
        }
      }
    }

    if bufferedFrames + writeCount > capacityFrames {
      let dropForCapacity = bufferedFrames + writeCount - capacityFrames
      readIndex = (readIndex + dropForCapacity) & capacityMask
      bufferedFrames -= dropForCapacity
      readPhase = 0.0
      seedPastReadSamplesFromHeadLocked()
      overflowTrimCount += 1
      overflowFramesDropped += dropForCapacity
    }

    if let sentAtUs {
      hasLatestAudioTiming = true
      latestAudioSentAtUs = sentAtUs
      latestCaptureDelayUs = captureDelayUs ?? 0
      latestAudioArrivalLocalUs = Self.monotonicNowMicroseconds()
      latestAudioBufferedFramesAhead = bufferedFrames
    }

    var hasNonSilentSample = false
    for channel in 0..<channelCount {
      let plane = storage + channel * capacityFrames
      if sourceChannels == 1 {
        for i in 0..<writeCount {
          let clamped = Self.clampFiniteSample(sampleAt(0, sourceOffset + i))
          if abs(clamped) >= 0.0005 {
            hasNonSilentSample = true
          }
          plane[(writeIndex + i) & capacityMask] = clamped
        }
      } else if channel < sourceChannels {
        for i in 0..<writeCount {
          let clamped = Self.clampFiniteSample(sampleAt(channel, sourceOffset + i))
          if abs(clamped) >= 0.0005 {
            hasNonSilentSample = true
          }
          plane[(writeIndex + i) & capacityMask] = clamped
        }
      } else {
        for i in 0..<writeCount {
          plane[(writeIndex + i) & capacityMask] = 0
        }
      }
    }

    if hasNonSilentSample {
      hasAudibleAudioArrival = true
      lastAudibleArrivalSec = arrivalTimeSec
      isInHostSilence = false
    }

    writeIndex = (writeIndex + writeCount) & capacityMask
    bufferedFrames += writeCount
    currentWinMaxFrames = max(currentWinMaxFrames, bufferedFrames)
    currentWinMinFrames = min(currentWinMinFrames, bufferedFrames)

    repositionIfHardCeilingExceededLocked()
  }

  /// Real-time audio render callback entry point.
  /// Returns `true` when the output buffer contains only digital silence (`isSilence`).
  ///
  /// Strictly real-time safe: no heap allocations, no Objective-C messaging, no logging, no blocking I/O.
  func render(into audioBufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) -> Bool {
    guard frameCount > 0 else { return true }

    let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
    let bufferCount = abl.count
    guard bufferCount > 0 else { return true }

    let floatBytes = MemoryLayout<Float>.size

    if bufferCount == 1, Int(abl[0].mNumberChannels) == channelCount, channelCount > 1 {
      guard let rawPtr = abl[0].mData else { return true }
      let maxFrames = Int(abl[0].mDataByteSize) / (channelCount * floatBytes)
      let actualFrames = min(frameCount, maxFrames)
      guard actualFrames > 0 else { return true }

      let interleavedOut = rawPtr.assumingMemoryBound(to: Float.self)
      let sink = InterleavedOutputSink(base: interleavedOut, channelCount: channelCount)
      os_unfair_lock_lock(lockPtr)
      lastRenderQuantumFrames = actualFrames
      let isSilence = renderModeLocked(into: sink, frameCount: actualFrames)
      os_unfair_lock_unlock(lockPtr)
      return isSilence
    }

    guard bufferCount >= channelCount else {
      for idx in 0..<bufferCount {
        if let ptr = abl[idx].mData {
          memset(ptr, 0, Int(abl[idx].mDataByteSize))
        }
      }
      return true
    }

    var actualFrames = frameCount
    for idx in 0..<channelCount {
      guard abl[idx].mData != nil else {
        for zeroIdx in 0..<bufferCount {
          if let ptr = abl[zeroIdx].mData {
            memset(ptr, 0, Int(abl[zeroIdx].mDataByteSize))
          }
        }
        return true
      }
      actualFrames = min(actualFrames, Int(abl[idx].mDataByteSize) / floatBytes)
    }

    if bufferCount > channelCount {
      for idx in channelCount..<bufferCount {
        if let ptr = abl[idx].mData {
          memset(ptr, 0, Int(abl[idx].mDataByteSize))
        }
      }
    }

    guard actualFrames > 0 else { return true }

    let sink = PlanarOutputSink(abl: abl, channelCount: channelCount)
    os_unfair_lock_lock(lockPtr)
    lastRenderQuantumFrames = actualFrames
    let isSilence = renderModeLocked(into: sink, frameCount: actualFrames)
    os_unfair_lock_unlock(lockPtr)
    return isSilence
  }

  /// Test hook inspecting/forcing the PI resampler ratio while keeping all production paths lock-held.
  internal func setResampleRatioForTesting(_ ratio: Double) {
    os_unfair_lock_lock(lockPtr)
    defer { os_unfair_lock_unlock(lockPtr) }
    resampleRatio = ratio
    if abs(ratio - 1.0) <= 1e-6 {
      readPhase = 0.0
    }
  }

  // MARK: - Lock-Held Internals

  private func resetLocked(resetEstimator: Bool) {
    readIndex = 0
    writeIndex = 0
    bufferedFrames = 0
    mode = .prebuffering
    fadeInRemaining = 0
    fadeInTotal = 0
    fadeOutCursor = 0
    fadeOutTotal = 0
    resumePlayingAfterFadeOut = false
    hostSilencePending = false
    flushShortBurstNow = false
    rebufferAfterUnderrun = false
    underrunNeedsTimestamp = false

    readPhase = 0.0
    pastReadWriteIndex = 0
    historyWriteIndex = 0
    historyValidFrames = 0
    plcPeriodFrames = 0
    plcCursor = 0
    plcSamplesGenerated = 0
    plcIsVoiced = true
    plcHoldFrames = 0
    plcMaxFrames = 0
    plcEntryFadeTotal = 0
    plcCrossfadeRemaining = 0
    plcCrossfadeTotal = 0

    storage.initialize(repeating: 0, count: channelCount * capacityFrames)
    pastReadSamples.initialize(repeating: 0, count: channelCount * Self.pastHistoryCapacity)
    lastOutputSample.initialize(repeating: 0, count: channelCount)
    fadeOutStartSample.initialize(repeating: 0, count: channelCount)
    historyStorage.initialize(repeating: 0, count: channelCount * historyCapacityFrames)
    historyMono.initialize(repeating: 0, count: historyCapacityFrames)
    plcTile.initialize(repeating: 0, count: channelCount * plcMaxLagFrames)
    plcEntryDiff.initialize(repeating: 0, count: channelCount)
    plcCrossfadeTail.initialize(repeating: 0, count: channelCount * fadeFrames)

    if resetEstimator {
      hasLastArrival = false
      lastArrivalSec = 0
      lastPacketDurationMs = 10.0
      jitterMs = 0
      peakJitterMs = 0
      burstGapEnvelopeMs = 0
      underrunBoostMs = 0
      lossBoostMs = 0
      targetLevelMs = config.initialTargetMs
      lastTargetAdjustSec = 0
      lastUnderrunTimeSec = -1000
      lastBoostDecaySec = 0
      pendingGapCredit = 0
      currentBurstPackets = 0

      isFramedStream = false
      appliedStreamGeneration = nil
      hasSequenceBaseline = false
      expectedNextSequence = 0
      totalSeqReceived = 0
      totalSeqLost = 0
      totalSeqOutOfOrder = 0
      hasLatestAudioTiming = false
      latestAudioSentAtUs = 0
      latestAudioArrivalLocalUs = 0
      latestCaptureDelayUs = 0
      latestAudioBufferedFramesAhead = 0
      streamDeliveryMode = nil
      streamMuteHostAudio = nil
      streamCaptureSourceRate = nil
      streamCapturePath = nil

      resampleRatio = 1.0
      smoothedBufferedMs = config.initialTargetMs
      hasSmoothedBufferedMs = false
      driftIntegralRatio = 0.0

      underrunCount = 0
      overflowTrimCount = 0
      overflowFramesDropped = 0
      totalPlcFrames = 0
      hostSilenceMarkerCount = 0
      lastRenderQuantumFrames = 0
      hasAudibleAudioArrival = false
      lastAudibleArrivalSec = 0
      lastHostSilenceSec = 0
      isInHostSilence = false

      hasWindowStart = false
      windowStartSec = 0
      intervalCount = 0
      currentWinMinFrames = Int.max
      currentWinMaxFrames = 0
      currentWinUnderruns = 0
      currentWinPlcFrames = 0
      currentWinReceivedPackets = 0
      currentWinLostPackets = 0
      currentWinReceivedBytes = 0
      currentWinMaxBurstSpanMs = 0

      hasPublishedWindow = false
      publishedMinBufferedMs = 0
      publishedMaxBufferedMs = 0
      publishedArrivalP50Ms = 0
      publishedArrivalP95Ms = 0
      publishedArrivalMaxMs = 0
      publishedBurstSpanMs = 0
      publishedBitrateKbps = 0
      bucketCursor = 0
      streamFirstByteArrivalSec = nil
      totalBytesReceived = 0
      rollingBuckets.initialize(repeating: TelemetryBucket1s(), count: Self.rollingBucketCount)
    } else {
      smoothedBufferedMs = targetLevelMs
      hasSmoothedBufferedMs = false
    }
  }

  @inline(__always)
  private func msToFrames(_ ms: Double) -> Int {
    max(1, Int((sampleRate * ms / 1000.0).rounded()))
  }

  @inline(__always)
  private func framesToMs(_ frames: Int) -> Double {
    (Double(frames) / sampleRate) * 1000.0
  }

  /// Linear 0 dB passthrough inside `[-1.0, 1.0]` with NaN/Inf and hard range protection only (no soft compression).
  @inline(__always)
  private static func clampFiniteSample(_ x: Float) -> Float {
    guard x.isFinite else { return 0 }
    if x > 1.0 { return 1.0 }
    if x < -1.0 { return -1.0 }
    return x
  }

  private func hasSilentTailLocked() -> Bool {
    let checkCount = min(bufferedFrames, fadeFrames)
    guard checkCount > 0 else { return true }
    let startOffset = bufferedFrames - checkCount
    for channel in 0..<channelCount {
      let plane = storage + channel * capacityFrames
      for i in 0..<checkCount {
        let idx = (readIndex + startOffset + i) & capacityMask
        if abs(plane[idx]) >= 0.002 {
          return false
        }
      }
    }
    return true
  }

  private func zeroPadAtWriteLocked(count: Int) {
    guard count > 0 else { return }
    for channel in 0..<channelCount {
      let plane = storage + channel * capacityFrames
      for i in 0..<count {
        plane[(writeIndex + i) & capacityMask] = 0
      }
    }
    writeIndex = (writeIndex + count) & capacityMask
    bufferedFrames += count
  }

  private func seedPastReadSamplesFromHeadLocked() {
    pastReadWriteIndex = 0
    guard bufferedFrames > 0 else {
      pastReadSamples.initialize(repeating: 0, count: channelCount * Self.pastHistoryCapacity)
      return
    }
    for channel in 0..<channelCount {
      let headVal = (storage + channel * capacityFrames)[readIndex]
      let pastBase = pastReadSamples + channel * Self.pastHistoryCapacity
      for idx in 0..<Self.pastHistoryCapacity {
        pastBase[idx] = headVal
      }
    }
  }

  private func desiredTargetMsLocked() -> Double {
    let liveP95 = hasPublishedWindow ? publishedArrivalP95Ms : computeCurrentWindowPercentilesLocked().p95
    let liveBurstSpan = max(publishedBurstSpanMs, currentWinMaxBurstSpanMs)
    let effectiveBurstGapMs = max(liveP95, max(liveBurstSpan * 0.85, burstGapEnvelopeMs * 0.75))

    let burstThresholdMs = max(12.0, lastPacketDurationMs * 1.8)
    let burstTarget: Double
    if effectiveBurstGapMs >= burstThresholdMs || underrunBoostMs > 0 || lossBoostMs > 0 {
      burstTarget = max(config.initialTargetMs, effectiveBurstGapMs * 1.6 + 8.0)
    } else {
      burstTarget = config.minTargetMs
    }

    let effectiveJitterMs = max(jitterMs, peakJitterMs * 0.65)
    let jitterTarget = config.minTargetMs + effectiveJitterMs * config.jitterMultiplier
    let raw = max(burstTarget, jitterTarget) + underrunBoostMs + lossBoostMs
    return min(config.maxTargetMs, max(config.minTargetMs, raw))
  }

  private func updateJitterEstimateLocked(
    arrivalTimeSec: Double,
    packetDurationMs: Double,
    trackIntervalLosses: Bool
  ) {
    currentWinReceivedPackets += 1

    if !hasLastArrival {
      hasLastArrival = true
      lastArrivalSec = arrivalTimeSec
      lastPacketDurationMs = packetDurationMs
      currentBurstPackets = 1
      pendingGapCredit = 0
      if lastTargetAdjustSec == 0 {
        lastTargetAdjustSec = arrivalTimeSec
      }
      if lastBoostDecaySec == 0 {
        lastBoostDecaySec = arrivalTimeSec
      }
      return
    }

    let interArrivalMs = (arrivalTimeSec - lastArrivalSec) * 1000.0
    lastArrivalSec = arrivalTimeSec
    let expectedGapMs = lastPacketDurationMs > 0 ? lastPacketDurationMs : packetDurationMs
    lastPacketDurationMs = packetDurationMs

    if interArrivalMs >= 0, interArrivalMs <= config.maxJitterSampleGapMs {
      if intervalCount < Self.maxIntervalSamplesPerWindow {
        intervalSamples[intervalCount] = interArrivalMs
        intervalCount += 1
      }

      let transitDeltaMs = min(250.0, abs(interArrivalMs - expectedGapMs))
      // RFC 3550 EWMA jitter estimator: J(i) = J(i-1) + (|D(i-1,i)| - J(i-1)) / 16
      jitterMs += (transitDeltaMs - jitterMs) / 16.0
      peakJitterMs = transitDeltaMs > peakJitterMs
        ? (peakJitterMs * 0.5 + transitDeltaMs * 0.5)
        : (peakJitterMs * 0.996)

      if interArrivalMs > burstGapEnvelopeMs {
        burstGapEnvelopeMs = burstGapEnvelopeMs * 0.65 + interArrivalMs * 0.35
      } else {
        burstGapEnvelopeMs *= 0.9985
      }

      let nominalMs = max(1.0, expectedGapMs)
      if interArrivalMs <= nominalMs * 0.72 {
        pendingGapCredit = max(0, pendingGapCredit - 1)
        currentBurstPackets += 1
        currentWinMaxBurstSpanMs = max(currentWinMaxBurstSpanMs, Double(currentBurstPackets) * nominalMs)
      } else {
        if trackIntervalLosses && pendingGapCredit > 0 {
          currentWinLostPackets += pendingGapCredit
          lossBoostMs = min(40.0, lossBoostMs + Double(pendingGapCredit) * 8.0)
          let currentBufferedMs = framesToMs(bufferedFrames)
          if currentBufferedMs < targetLevelMs + 20.0 {
            targetLevelMs = min(
              config.maxTargetMs,
              max(targetLevelMs + Double(pendingGapCredit) * 10.0, desiredTargetMsLocked())
            )
            lastTargetAdjustSec = arrivalTimeSec
          }
        }
        pendingGapCredit = 0
        currentWinMaxBurstSpanMs = max(
          currentWinMaxBurstSpanMs,
          max(Double(currentBurstPackets) * nominalMs, interArrivalMs)
        )
        currentBurstPackets = 1
        if trackIntervalLosses && interArrivalMs >= nominalMs * 1.65 {
          pendingGapCredit = max(1, Int((interArrivalMs / nominalMs).rounded()) - 1)
        }
      }
    } else {
      pendingGapCredit = 0
      currentBurstPackets = 1
    }

    if (arrivalTimeSec - lastUnderrunTimeSec) >= config.downAdjustCooldownAfterUnderrunSec,
       (arrivalTimeSec - lastBoostDecaySec) >= config.downAdjustIntervalSec
    {
      if underrunBoostMs > 0 {
        underrunBoostMs = max(0.0, underrunBoostMs - 5.0)
      }
      if lossBoostMs > 0 {
        lossBoostMs = max(0.0, lossBoostMs - 2.0)
      }
      lastBoostDecaySec = arrivalTimeSec
    }

    let desiredTarget = desiredTargetMsLocked()
    if desiredTarget > targetLevelMs {
      targetLevelMs = min(config.maxTargetMs, targetLevelMs + (desiredTarget - targetLevelMs) * 0.35)
      lastTargetAdjustSec = arrivalTimeSec
    } else if desiredTarget + config.downHysteresisMs < targetLevelMs,
              (arrivalTimeSec - lastTargetAdjustSec) >= config.downAdjustIntervalSec,
              (arrivalTimeSec - lastUnderrunTimeSec) >= config.downAdjustCooldownAfterUnderrunSec
    {
      targetLevelMs = max(desiredTarget, targetLevelMs - config.maxDownStepMs)
      lastTargetAdjustSec = arrivalTimeSec
    }
  }

  private func advanceRollingWindowLocked(to nowSec: Double) {
    if !hasWindowStart {
      hasWindowStart = true
      windowStartSec = nowSec
      currentWinMinFrames = bufferedFrames
      currentWinMaxFrames = bufferedFrames
      return
    }
    let elapsed = nowSec - windowStartSec
    guard elapsed >= 1.0 else { return }

    let steps = Int(floor(elapsed))
    if steps >= Self.rollingBucketCount {
      publishCurrentWindowStatsLocked()
      publishedBitrateKbps = 0
      rollingBuckets.initialize(repeating: TelemetryBucket1s(), count: Self.rollingBucketCount)
      bucketCursor = 0
      resetCurrentWindowCountersLocked()
      windowStartSec += Double(steps)
      return
    }

    for stepIdx in 0..<steps {
      if stepIdx == 0 {
        publishCurrentWindowStatsLocked()
        rollingBuckets[bucketCursor] = TelemetryBucket1s(
          underruns: currentWinUnderruns,
          plcFrames: currentWinPlcFrames,
          receivedPackets: currentWinReceivedPackets,
          confirmedLostPackets: currentWinLostPackets,
          receivedBytes: currentWinReceivedBytes,
          valid: true
        )
      } else {
        publishedBitrateKbps = 0
        rollingBuckets[bucketCursor] = TelemetryBucket1s(
          underruns: 0,
          plcFrames: 0,
          receivedPackets: 0,
          confirmedLostPackets: 0,
          receivedBytes: 0,
          valid: true
        )
      }
      bucketCursor = (bucketCursor + 1) % Self.rollingBucketCount
      resetCurrentWindowCountersLocked()
    }
    windowStartSec += Double(steps)
  }

  private func publishCurrentWindowStatsLocked() {
    let minFrames = currentWinMinFrames == Int.max ? bufferedFrames : currentWinMinFrames
    let maxFrames = max(currentWinMaxFrames, bufferedFrames)
    publishedMinBufferedMs = framesToMs(minFrames)
    publishedMaxBufferedMs = framesToMs(maxFrames)
    publishedBitrateKbps = Double(currentWinReceivedBytes) * 8.0 / 1000.0
    if intervalCount > 0 {
      let pct = computeCurrentWindowPercentilesLocked()
      publishedArrivalP50Ms = pct.p50
      publishedArrivalP95Ms = pct.p95
      publishedArrivalMaxMs = pct.max
    }
    if currentWinMaxBurstSpanMs > 0 {
      publishedBurstSpanMs = currentWinMaxBurstSpanMs
    }
    hasPublishedWindow = true
  }

  private func resetCurrentWindowCountersLocked() {
    intervalCount = 0
    currentWinMinFrames = bufferedFrames
    currentWinMaxFrames = bufferedFrames
    currentWinUnderruns = 0
    currentWinPlcFrames = 0
    currentWinReceivedPackets = 0
    currentWinLostPackets = 0
    currentWinReceivedBytes = 0
    currentWinMaxBurstSpanMs = 0
  }

  private func computeCurrentWindowPercentilesLocked() -> (p50: Double, p95: Double, max: Double) {
    guard intervalCount > 0 else { return (0, 0, 0) }
    for i in 0..<intervalCount {
      intervalScratch[i] = intervalSamples[i]
    }
    for i in 1..<intervalCount {
      let key = intervalScratch[i]
      var j = i - 1
      while j >= 0, intervalScratch[j] > key {
        intervalScratch[j + 1] = intervalScratch[j]
        j -= 1
      }
      intervalScratch[j + 1] = key
    }
    let idx50 = min(intervalCount - 1, Int(Double(intervalCount - 1) * 0.50))
    let idx95 = min(intervalCount - 1, Int(ceil(Double(intervalCount - 1) * 0.95)))
    return (intervalScratch[idx50], intervalScratch[idx95], intervalScratch[intervalCount - 1])
  }

  /// Replaces old mid-playback violent sample trimming:
  /// Only engages when a network stall causes backlog to exceed `hardMaxBufferMs`, performing a clean
  /// fade-out -> fade-in reposition to target cushion instead of splicing samples mid-stream.
  private func repositionIfHardCeilingExceededLocked() {
    let hardMaxFrames = min(capacityFrames - 1, msToFrames(config.hardMaxBufferMs))
    guard bufferedFrames > hardMaxFrames else { return }

    let repositionMs = min(config.hardMaxBufferMs * 0.55, max(config.initialTargetMs, targetLevelMs + config.trimTargetHeadroomMs))
    let repositionFrames = max(fadeFrames, min(hardMaxFrames - 1, msToFrames(repositionMs)))
    let dropFrames = bufferedFrames - repositionFrames
    guard dropFrames > 0 else { return }

    readIndex = (readIndex + dropFrames) & capacityMask
    bufferedFrames -= dropFrames
    readPhase = 0.0
    seedPastReadSamplesFromHeadLocked()
    hasSmoothedBufferedMs = false
    overflowTrimCount += 1
    overflowFramesDropped += dropFrames

    if mode == .playing && !isLastOutputZeroLocked() {
      for channel in 0..<channelCount {
        fadeOutStartSample[channel] = lastOutputSample[channel]
      }
      fadeOutCursor = 0
      fadeOutTotal = fadeFrames
      resumePlayingAfterFadeOut = true
      mode = .fadingOut
    }
  }

  private func updateClockDriftControllerLocked(consumedFrames: Int, midBufferedMs: Double) {
    guard consumedFrames > 0, !hostSilencePending else { return }
    let dt = Double(consumedFrames) / sampleRate
    if !hasSmoothedBufferedMs {
      smoothedBufferedMs = midBufferedMs
      hasSmoothedBufferedMs = true
    } else {
      let tc = max(0.5, config.smoothedBufferedTimeConstantSec)
      let alpha = 1.0 - exp(-dt / tc)
      smoothedBufferedMs += alpha * (midBufferedMs - smoothedBufferedMs)
    }

    let errorMs = smoothedBufferedMs - targetLevelMs
    let deadband = config.piDeadbandMs
    let effectiveError: Double
    if errorMs > deadband {
      effectiveError = errorMs - deadband
    } else if errorMs < -deadband {
      effectiveError = errorMs + deadband
    } else {
      effectiveError = 0.0
    }

    if abs(errorMs) <= 80.0 {
      driftIntegralRatio = min(
        config.piMaxIntegralOffset,
        max(-config.piMaxIntegralOffset, driftIntegralRatio + effectiveError * config.piIntegralGain * dt)
      )
    }

    let desiredRatio = min(
      config.maxResampleRatio,
      max(config.minResampleRatio, 1.0 + driftIntegralRatio + effectiveError * config.piProportionalGain)
    )
    let maxDelta = config.resampleMaxSlewPerSec * dt
    let delta = min(maxDelta, max(-maxDelta, desiredRatio - resampleRatio))
    resampleRatio += delta
    if abs(desiredRatio - 1.0) <= 1e-7 && abs(resampleRatio - 1.0) <= 1e-6 {
      resampleRatio = 1.0
    }
  }

  // MARK: - Unified Real-Time Render Pipeline

  private func renderModeLocked<Sink: RenderOutputSink>(into sink: Sink, frameCount: Int) -> Bool {
    switch mode {
    case .prebuffering:
      if shouldStartFromPrebufferLocked(frameCount: frameCount) {
        mode = .playing
        rebufferAfterUnderrun = false
        flushShortBurstNow = false
        resumePlayingAfterFadeOut = false
        readPhase = 0.0
        seedPastReadSamplesFromHeadLocked()
        fadeInRemaining = fadeFrames
        fadeInTotal = fadeFrames
        plcCrossfadeRemaining = 0
        plcCrossfadeTotal = 0
        hasSmoothedBufferedMs = false
        return renderPlayingLocked(into: sink, startFrame: 0, frameCount: frameCount)
      }
      sink.zero(startFrame: 0, endFrame: frameCount)
      lastOutputSample.initialize(repeating: 0, count: channelCount)
      return true

    case .fadingOut:
      return renderFadingOutLocked(into: sink, startFrame: 0, frameCount: frameCount)

    case .concealing:
      return renderConcealingEntryLocked(into: sink, frameCount: frameCount)

    case .playing:
      return renderPlayingLocked(into: sink, startFrame: 0, frameCount: frameCount)
    }
  }

  private func renderPlayingLocked<Sink: RenderOutputSink>(
    into sink: Sink,
    startFrame: Int,
    frameCount: Int
  ) -> Bool {
    let remainingBudget = frameCount - startFrame
    if hostSilencePending && bufferedFrames < Int(ceil(Double(remainingBudget) * resampleRatio)) {
      if startFrame > 0 {
        // Complete callback cleanly if partial startFrame already rendered.
        if bufferedFrames == 0 {
          sink.zero(startFrame: startFrame, endFrame: frameCount)
          mode = .prebuffering
          return false
        }
      } else {
        return renderHostSilenceDrainLocked(into: sink, frameCount: frameCount)
      }
    }

    let preBufferedMs = framesToMs(bufferedFrames)
    var outFrame = startFrame

    while outFrame < frameCount, bufferedFrames > 0 {
      var gain: Float = 1.0
      if fadeInRemaining > 0 {
        let done = fadeInTotal - fadeInRemaining
        let t = Float(done + 1) / Float(fadeInTotal + 1)
        gain = 0.5 * (1.0 - cos(Float.pi * t))
        fadeInRemaining -= 1
      }

      let xfadeActive = plcCrossfadeRemaining > 0
      var xfadeWeight: Float = 1.0
      var xfadeIdx = 0
      if xfadeActive {
        xfadeIdx = plcCrossfadeTotal - plcCrossfadeRemaining
        xfadeWeight = 0.5 * (1.0 - cos(Float.pi * Float(xfadeIdx + 1) / Float(plcCrossfadeTotal + 1)))
        plcCrossfadeRemaining -= 1
      }

      let useUnityPassthrough = abs(resampleRatio - 1.0) <= 1e-6 && abs(readPhase) < 1e-6

      var monoSum: Float = 0
      if useUnityPassthrough {
        for channel in 0..<channelCount {
          let plane = storage + channel * capacityFrames
          let rawSample = plane[readIndex]
          var sample = rawSample * gain
          if xfadeActive {
            let tailVal = plcCrossfadeTail[channel * fadeFrames + xfadeIdx]
            sample = tailVal * (1.0 - xfadeWeight) + sample * xfadeWeight
          }
          sink.write(frame: outFrame, channel: channel, sample: sample)
          lastOutputSample[channel] = sample
          (historyStorage + channel * historyCapacityFrames)[historyWriteIndex] = sample
          monoSum += sample
          (pastReadSamples + channel * Self.pastHistoryCapacity)[pastReadWriteIndex] = rawSample
        }
        pastReadWriteIndex = (pastReadWriteIndex + 1) & Self.pastHistoryMask
        readIndex = (readIndex + 1) & capacityMask
        bufferedFrames -= 1
        readPhase = 0.0
      } else {
        // 16-tap 64-phase Kaiser-windowed sinc polyphase interpolation.
        let clampedFrac = max(0.0, min(0.999999, readPhase))
        let scaledPhase = clampedFrac * Double(Self.sincPhaseCount)
        let phaseIndex0 = min(Self.sincPhaseCount - 1, Int(scaledPhase))
        let phaseIndex1 = phaseIndex0 + 1
        let phaseBlend = Float(scaledPhase - Double(phaseIndex0))
        let row0Base = phaseIndex0 * Self.sincTapCount
        let row1Base = phaseIndex1 * Self.sincTapCount
        let maxForwardOffset = bufferedFrames - 1

        for channel in 0..<channelCount {
          let plane = storage + channel * capacityFrames
          let pastBase = pastReadSamples + channel * Self.pastHistoryCapacity
          var acc: Float = 0
          for tap in 0..<Self.sincTapCount {
            let k = tap - (Self.sincHalfWidth - 1) // -7 ... +8
            let sampleVal: Float
            if k < 0 {
              let pastIdx = (pastReadWriteIndex + k) & Self.pastHistoryMask
              sampleVal = pastBase[pastIdx]
            } else {
              let clampedForward = min(k, maxForwardOffset)
              sampleVal = plane[(readIndex + clampedForward) & capacityMask]
            }
            let w0 = Self.sincPolyphaseTable[row0Base + tap]
            let w1 = Self.sincPolyphaseTable[row1Base + tap]
            let weight = w0 + (w1 - w0) * phaseBlend
            acc += sampleVal * weight
          }

          var sample = acc * gain
          if xfadeActive {
            let tailVal = plcCrossfadeTail[channel * fadeFrames + xfadeIdx]
            sample = tailVal * (1.0 - xfadeWeight) + sample * xfadeWeight
          }
          sink.write(frame: outFrame, channel: channel, sample: sample)
          lastOutputSample[channel] = sample
          (historyStorage + channel * historyCapacityFrames)[historyWriteIndex] = sample
          monoSum += sample
        }

        readPhase += resampleRatio
        let advance = min(bufferedFrames, Int(readPhase))
        if advance > 0 {
          let startStep = max(0, advance - Self.pastHistoryCapacity)
          for step in startStep..<advance {
            let consumedIdx = (readIndex + step) & capacityMask
            for channel in 0..<channelCount {
              (pastReadSamples + channel * Self.pastHistoryCapacity)[pastReadWriteIndex] =
                (storage + channel * capacityFrames)[consumedIdx]
            }
            pastReadWriteIndex = (pastReadWriteIndex + 1) & Self.pastHistoryMask
          }
          readIndex = (readIndex + advance) & capacityMask
          bufferedFrames -= advance
          readPhase = bufferedFrames > 0 ? (readPhase - Double(advance)) : 0.0
          if abs(resampleRatio - 1.0) <= 1e-6 && abs(readPhase) < 1e-6 {
            readPhase = 0.0
          }
        }
      }

      historyMono[historyWriteIndex] = monoSum / Float(channelCount)
      historyWriteIndex = (historyWriteIndex + 1) & historyMask
      if historyValidFrames < historyCapacityFrames {
        historyValidFrames += 1
      }

      outFrame += 1
    }

    let renderedReal = outFrame - startFrame
    currentWinMinFrames = min(currentWinMinFrames, bufferedFrames)
    currentWinMaxFrames = max(currentWinMaxFrames, bufferedFrames)

    if outFrame == frameCount {
      let postBufferedMs = framesToMs(bufferedFrames)
      updateClockDriftControllerLocked(consumedFrames: renderedReal, midBufferedMs: 0.5 * (preBufferedMs + postBufferedMs))
      return false
    }

    if hostSilencePending {
      recordDrainTransitionLocked(expectedSilence: true)
      fadeInRemaining = 0
      plcCrossfadeRemaining = 0
      if isLastOutputZeroLocked() {
        sink.zero(startFrame: outFrame, endFrame: frameCount)
        mode = .prebuffering
        return outFrame == 0
      }
      for channel in 0..<channelCount {
        fadeOutStartSample[channel] = lastOutputSample[channel]
      }
      fadeOutCursor = 0
      fadeOutTotal = fadeFrames
      resumePlayingAfterFadeOut = false
      mode = .fadingOut
      return renderFadingOutLocked(into: sink, startFrame: outFrame, frameCount: frameCount)
    }

    recordDrainTransitionLocked(expectedSilence: false)
    fadeInRemaining = 0
    plcCrossfadeRemaining = 0

    if enterPLCLocked() {
      return renderConcealingTailLocked(into: sink, startFrame: outFrame, frameCount: frameCount)
    }

    if isLastOutputZeroLocked() {
      sink.zero(startFrame: outFrame, endFrame: frameCount)
      mode = .prebuffering
      return outFrame == 0
    }

    for channel in 0..<channelCount {
      fadeOutStartSample[channel] = lastOutputSample[channel]
    }
    fadeOutCursor = 0
    fadeOutTotal = fadeFrames
    resumePlayingAfterFadeOut = false
    mode = .fadingOut
    return renderFadingOutLocked(into: sink, startFrame: outFrame, frameCount: frameCount)
  }

  private func renderHostSilenceDrainLocked<Sink: RenderOutputSink>(into sink: Sink, frameCount: Int) -> Bool {
    let k = bufferedFrames
    recordDrainTransitionLocked(expectedSilence: true)
    readPhase = 0.0

    if k >= fadeFrames {
      let normalCount = k - fadeFrames
      for channel in 0..<channelCount {
        let plane = storage + channel * capacityFrames
        var localFadeRem = fadeInRemaining
        for i in 0..<normalCount {
          var sample = plane[(readIndex + i) & capacityMask]
          if localFadeRem > 0 {
            let done = fadeInTotal - localFadeRem
            let t = Float(done + 1) / Float(fadeInTotal + 1)
            sample *= 0.5 * (1.0 - cos(Float.pi * t))
            localFadeRem -= 1
          }
          sink.write(frame: i, channel: channel, sample: sample)
        }
        for i in 0..<fadeFrames {
          var sample = plane[(readIndex + normalCount + i) & capacityMask]
          if localFadeRem > 0 {
            let done = fadeInTotal - localFadeRem
            let t = Float(done + 1) / Float(fadeInTotal + 1)
            sample *= 0.5 * (1.0 - cos(Float.pi * t))
            localFadeRem -= 1
          }
          let outT = Float(i + 1) / Float(fadeFrames + 1)
          sink.write(frame: normalCount + i, channel: channel, sample: sample * 0.5 * (1.0 + cos(Float.pi * outT)))
        }
      }
      readIndex = (readIndex + k) & capacityMask
      bufferedFrames = 0
      fadeInRemaining = 0
      plcCrossfadeRemaining = 0
      sink.zero(startFrame: k, endFrame: frameCount)
      lastOutputSample.initialize(repeating: 0, count: channelCount)
      seedPastReadSamplesFromHeadLocked()
      mode = .prebuffering
      currentWinMinFrames = min(currentWinMinFrames, 0)
      return false
    }

    if k > 0 {
      for channel in 0..<channelCount {
        let plane = storage + channel * capacityFrames
        var localFadeRem = fadeInRemaining
        var lastWritten: Float = 0
        for i in 0..<k {
          var sample = plane[(readIndex + i) & capacityMask]
          if localFadeRem > 0 {
            let done = fadeInTotal - localFadeRem
            let t = Float(done + 1) / Float(fadeInTotal + 1)
            sample *= 0.5 * (1.0 - cos(Float.pi * t))
            localFadeRem -= 1
          }
          let outT = Float(i + 1) / Float(fadeFrames + 1)
          let faded = sample * 0.5 * (1.0 + cos(Float.pi * outT))
          sink.write(frame: i, channel: channel, sample: faded)
          lastWritten = faded
        }
        fadeOutStartSample[channel] = lastWritten
      }
      readIndex = (readIndex + k) & capacityMask
      bufferedFrames = 0
      fadeInRemaining = 0
      plcCrossfadeRemaining = 0
      seedPastReadSamplesFromHeadLocked()
      currentWinMinFrames = min(currentWinMinFrames, 0)

      let remFade = fadeFrames - k
      let outCount = min(remFade, frameCount - k)
      for channel in 0..<channelCount {
        let startVal = fadeOutStartSample[channel]
        var lastVal = startVal
        for j in 0..<outCount {
          let u = Float(j + 1) / Float(remFade + 1)
          lastVal = startVal * 0.5 * (1.0 + cos(Float.pi * u))
          sink.write(frame: k + j, channel: channel, sample: lastVal)
        }
        lastOutputSample[channel] = lastVal
      }

      if k + remFade <= frameCount {
        sink.zero(startFrame: k + remFade, endFrame: frameCount)
        lastOutputSample.initialize(repeating: 0, count: channelCount)
        mode = .prebuffering
      } else {
        fadeOutCursor = outCount
        fadeOutTotal = remFade
        resumePlayingAfterFadeOut = false
        mode = .fadingOut
      }
      return false
    }

    fadeInRemaining = 0
    plcCrossfadeRemaining = 0
    if isLastOutputZeroLocked() {
      sink.zero(startFrame: 0, endFrame: frameCount)
      mode = .prebuffering
      return true
    }

    for channel in 0..<channelCount {
      fadeOutStartSample[channel] = lastOutputSample[channel]
    }
    fadeOutCursor = 0
    fadeOutTotal = fadeFrames
    resumePlayingAfterFadeOut = false
    mode = .fadingOut
    return renderFadingOutLocked(into: sink, startFrame: 0, frameCount: frameCount)
  }

  private func renderFadingOutLocked<Sink: RenderOutputSink>(
    into sink: Sink,
    startFrame: Int,
    frameCount: Int
  ) -> Bool {
    let availableSlots = frameCount - startFrame
    let remaining = max(0, fadeOutTotal - fadeOutCursor)
    let outCount = min(remaining, availableSlots)
    if outCount > 0 {
      for channel in 0..<channelCount {
        let startVal = fadeOutStartSample[channel]
        var lastVal = startVal
        for j in 0..<outCount {
          let u = Float(fadeOutCursor + j + 1) / Float(fadeOutTotal + 1)
          lastVal = startVal * 0.5 * (1.0 + cos(Float.pi * u))
          sink.write(frame: startFrame + j, channel: channel, sample: lastVal)
        }
        lastOutputSample[channel] = lastVal
      }
      fadeOutCursor += outCount
    }

    if fadeOutCursor >= fadeOutTotal {
      if resumePlayingAfterFadeOut && bufferedFrames > 0 {
        resumePlayingAfterFadeOut = false
        mode = .playing
        readPhase = 0.0
        seedPastReadSamplesFromHeadLocked()
        fadeInRemaining = fadeFrames
        fadeInTotal = fadeFrames
        plcCrossfadeRemaining = 0
        plcCrossfadeTotal = 0
        hasSmoothedBufferedMs = false
        if startFrame + outCount < frameCount {
          return renderPlayingLocked(into: sink, startFrame: startFrame + outCount, frameCount: frameCount)
        }
        return false
      }
      resumePlayingAfterFadeOut = false
      if startFrame + outCount < frameCount {
        sink.zero(startFrame: startFrame + outCount, endFrame: frameCount)
      }
      lastOutputSample.initialize(repeating: 0, count: channelCount)
      mode = .prebuffering
      return startFrame == 0 && outCount == 0
    }

    if startFrame + outCount < frameCount {
      sink.zero(startFrame: startFrame + outCount, endFrame: frameCount)
    }
    return startFrame == 0 && outCount == 0
  }

  // MARK: - Pitch-Synchronous WSOLA PLC (Underrun & Sequence-Gap)

  /// Proactive WSOLA gap concealment synthesized into the ring tail before playback drains into a confirmed sequence hole.
  private func synthesizeSequenceGapTailLocked(
    missingFrames: Int,
    incomingFrameCount: Int,
    incomingSampleAt: (Int, Int) -> Float
  ) {
    let maxConceal = min(msToFrames(40.0), capacityFrames - 4 - bufferedFrames - incomingFrameCount)
    let concealFrames = min(missingFrames, maxConceal)
    guard concealFrames > 0, bufferedFrames >= plcMinLagFrames * 2 else { return }

    let periodSearchMax = min(plcMaxLagFrames, bufferedFrames / 2)
    guard periodSearchMax >= plcMinLagFrames else { return }

    let corrWindow = min(msToFrames(10.0), bufferedFrames - periodSearchMax)
    guard corrWindow >= 16 else { return }

    // Find pitch lag from the buffered tail using mono normalized cross-correlation.
    var bestLag = min(periodSearchMax, msToFrames(10.0))
    var bestCorr: Float = -2.0
    var lag = plcMinLagFrames
    while lag <= periodSearchMax {
      var num: Float = 0
      var e1: Float = 0
      var e2: Float = 0
      var k = 0
      while k < corrWindow {
        var a: Float = 0
        var b: Float = 0
        let idxA = (writeIndex - corrWindow + k) & capacityMask
        let idxB = (writeIndex - corrWindow - lag + k) & capacityMask
        for ch in 0..<channelCount {
          let plane = storage + ch * capacityFrames
          a += plane[idxA]
          b += plane[idxB]
        }
        num += a * b
        e1 += a * a
        e2 += b * b
        k += 4
      }
      let denom = sqrtf(e1 * e2)
      let corr = denom > 1e-9 ? (num / denom) : 0
      if corr > bestCorr {
        bestCorr = corr
        bestLag = lag
      }
      lag += 4
    }

    let period = bestCorr >= 0.25 ? bestLag : min(periodSearchMax, msToFrames(10.0))
    guard period > 0 else { return }

    let xfadeOut = min(fadeFrames, min(concealFrames, incomingFrameCount))
    for i in 0..<concealFrames {
      let srcIdx = (writeIndex - period + (i % period)) & capacityMask
      let dstIdx = (writeIndex + i) & capacityMask
      let fadeInEdge = i < fadeFrames
        ? (0.5 * (1.0 - cos(Float.pi * Float(i + 1) / Float(fadeFrames + 1))))
        : 1.0
      for ch in 0..<channelCount {
        let plane = storage + ch * capacityFrames
        var sample = plane[srcIdx]
        if i < fadeFrames {
          let prevAnchor = plane[(writeIndex - 1) & capacityMask]
          sample = prevAnchor * (1.0 - fadeInEdge) + sample * fadeInEdge
        }
        if xfadeOut > 0, i >= concealFrames - xfadeOut {
          let u = Float(i - (concealFrames - xfadeOut) + 1) / Float(xfadeOut + 1)
          let blend = 0.5 * (1.0 - cos(Float.pi * u))
          let targetSample = Self.clampFiniteSample(incomingSampleAt(min(ch, channelCount - 1), 0))
          sample = sample * (1.0 - blend) + targetSample * blend
        }
        plane[dstIdx] = sample
      }
    }

    writeIndex = (writeIndex + concealFrames) & capacityMask
    bufferedFrames += concealFrames
    totalPlcFrames += concealFrames
    currentWinPlcFrames += concealFrames
  }

  private func enterPLCLocked() -> Bool {
    guard historyValidFrames >= plcMinLagFrames * 2 else { return false }

    // Verify recent history has audible energy before concealing.
    let energyCheckCount = min(historyValidFrames, plcMaxLagFrames)
    var energy: Float = 0
    for k in 1...energyCheckCount {
      let s = historyMono[(historyWriteIndex - k) & historyMask]
      energy += s * s
    }
    guard energy > 1e-7 else { return false }

    let effMaxLag = min(plcMaxLagFrames, historyValidFrames / 2)
    guard effMaxLag >= plcMinLagFrames else { return false }

    let corrWindow = min(msToFrames(12.0), historyValidFrames - effMaxLag)
    guard corrWindow >= 16 else { return false }

    // Stage 1: Coarse normalized cross-correlation (lag stride 4, sample stride 4).
    var bestCoarseLag = plcMinLagFrames
    var bestCoarseCorr: Float = -2.0
    var lag = plcMinLagFrames
    while lag <= effMaxLag {
      let corr = normalizedCorrelationLocked(lag: lag, window: corrWindow, sampleStride: 4)
      if corr > bestCoarseCorr {
        bestCoarseCorr = corr
        bestCoarseLag = lag
      }
      lag += 4
    }

    // Stage 2: Fine search around coarse peak (lag ± 4, sample stride 2).
    let fineLow = max(plcMinLagFrames, bestCoarseLag - 4)
    let fineHigh = min(effMaxLag, bestCoarseLag + 4)
    var bestLag = bestCoarseLag
    var bestCorr: Float = -2.0
    for candidate in fineLow...fineHigh {
      let corr = normalizedCorrelationLocked(lag: candidate, window: corrWindow, sampleStride: 2)
      if corr > bestCorr {
        bestCorr = corr
        bestLag = candidate
      }
    }

    let isVoiced = bestCorr >= 0.25
    let period = isVoiced ? bestLag : min(effMaxLag, msToFrames(10.0))
    let ola = min(period / 4, fadeFrames)

    for channel in 0..<channelCount {
      let histPlane = historyStorage + channel * historyCapacityFrames
      let tilePlane = plcTile + channel * plcMaxLagFrames
      for i in 0..<period {
        let idxB = (historyWriteIndex - period + i) & historyMask
        tilePlane[i] = histPlane[idxB]
      }
      if ola > 0 {
        for k in 0..<ola {
          let i = period - ola + k
          let w = 0.5 * (1.0 - cos(Float.pi * Float(k + 1) / Float(ola + 1)))
          let valB = histPlane[(historyWriteIndex - period + i) & historyMask]
          let valA = histPlane[(historyWriteIndex - 2 * period + i) & historyMask]
          tilePlane[i] = valB * (1.0 - w) + valA * w
        }
      }
      let extrapolatedPrev = period > 1 ? (2.0 * tilePlane[0] - tilePlane[1]) : tilePlane[0]
      plcEntryDiff[channel] = lastOutputSample[channel] - extrapolatedPrev
    }

    plcPeriodFrames = period
    plcCursor = 0
    plcSamplesGenerated = 0
    plcIsVoiced = isVoiced
    plcEntryFadeTotal = min(Self.entryContinuityFrames, max(4, period / 2))
    plcHoldFrames = msToFrames(isVoiced ? config.plcHoldMs : config.plcUnvoicedHoldMs)
    plcMaxFrames = max(plcHoldFrames + 1, msToFrames(isVoiced ? config.plcFadeOutEndMs : config.plcUnvoicedFadeOutEndMs))
    mode = .concealing
    return true
  }

  @inline(__always)
  private func normalizedCorrelationLocked(lag: Int, window: Int, sampleStride: Int) -> Float {
    var num: Float = 0
    var e1: Float = 0
    var e2: Float = 0
    var k = 0
    while k < window {
      let a = historyMono[(historyWriteIndex - window + k) & historyMask]
      let b = historyMono[(historyWriteIndex - window - lag + k) & historyMask]
      num += a * b
      e1 += a * a
      e2 += b * b
      k += sampleStride
    }
    let denom = sqrtf(e1 * e2)
    return denom > 1e-9 ? (num / denom) : 0
  }

  @inline(__always)
  private func plcEnvelopeGainLocked(sampleIndex: Int) -> Float {
    let holdEndGain: Float = plcIsVoiced ? 0.88 : 0.80
    if sampleIndex < plcHoldFrames {
      let t = Float(sampleIndex) / Float(max(1, plcHoldFrames))
      return 1.0 - (1.0 - holdEndGain) * t
    }
    let fadeLen = max(1, plcMaxFrames - plcHoldFrames)
    let u = min(1.0, Float(sampleIndex - plcHoldFrames + 1) / Float(fadeLen + 1))
    return holdEndGain * 0.5 * (1.0 + cos(Float.pi * u))
  }

  private func renderConcealingEntryLocked<Sink: RenderOutputSink>(into sink: Sink, frameCount: Int) -> Bool {
    if hostSilencePending {
      for channel in 0..<channelCount {
        fadeOutStartSample[channel] = lastOutputSample[channel]
      }
      fadeOutCursor = 0
      fadeOutTotal = fadeFrames
      resumePlayingAfterFadeOut = false
      mode = .fadingOut
      return renderFadingOutLocked(into: sink, startFrame: 0, frameCount: frameCount)
    }

    let minFramesForCallback = Int(ceil(Double(frameCount) * config.maxResampleRatio)) + 2
    let resumeThreshold = max(minFramesForCallback, msToFrames(config.plcMinResumeMs))
    if bufferedFrames >= resumeThreshold || (flushShortBurstNow && bufferedFrames > 0) {
      let tailFrames = min(fadeFrames, max(1, plcMaxFrames - plcSamplesGenerated))
      for i in 0..<fadeFrames {
        let active = i < tailFrames && plcSamplesGenerated < plcMaxFrames
        let envGain: Float = active ? plcEnvelopeGainLocked(sampleIndex: plcSamplesGenerated) : 0
        for channel in 0..<channelCount {
          if active {
            var val = (plcTile + channel * plcMaxLagFrames)[plcCursor] * envGain
            if plcSamplesGenerated < plcEntryFadeTotal {
              let decay = Float(plcEntryFadeTotal - plcSamplesGenerated) / Float(plcEntryFadeTotal)
              val += plcEntryDiff[channel] * decay
            }
            plcCrossfadeTail[channel * fadeFrames + i] = val
          } else {
            plcCrossfadeTail[channel * fadeFrames + i] = 0
          }
        }
        if active {
          plcCursor += 1
          if plcCursor >= plcPeriodFrames { plcCursor = 0 }
          plcSamplesGenerated += 1
        }
      }

      mode = .playing
      rebufferAfterUnderrun = false
      flushShortBurstNow = false
      resumePlayingAfterFadeOut = false
      fadeInRemaining = 0
      plcCrossfadeRemaining = fadeFrames
      plcCrossfadeTotal = fadeFrames
      readPhase = 0.0
      seedPastReadSamplesFromHeadLocked()
      hasSmoothedBufferedMs = false
      return renderPlayingLocked(into: sink, startFrame: 0, frameCount: frameCount)
    }

    return renderConcealingTailLocked(into: sink, startFrame: 0, frameCount: frameCount)
  }

  private func renderConcealingTailLocked<Sink: RenderOutputSink>(
    into sink: Sink,
    startFrame: Int,
    frameCount: Int
  ) -> Bool {
    var outFrame = startFrame
    var synthesized = 0
    while outFrame < frameCount, plcSamplesGenerated < plcMaxFrames {
      let envGain = plcEnvelopeGainLocked(sampleIndex: plcSamplesGenerated)
      for channel in 0..<channelCount {
        var val = (plcTile + channel * plcMaxLagFrames)[plcCursor] * envGain
        if plcSamplesGenerated < plcEntryFadeTotal {
          let decay = Float(plcEntryFadeTotal - plcSamplesGenerated) / Float(plcEntryFadeTotal)
          val += plcEntryDiff[channel] * decay
        }
        sink.write(frame: outFrame, channel: channel, sample: val)
        lastOutputSample[channel] = val
      }
      plcCursor += 1
      if plcCursor >= plcPeriodFrames {
        plcCursor = 0
      }
      plcSamplesGenerated += 1
      synthesized += 1
      outFrame += 1
    }

    if synthesized > 0 {
      totalPlcFrames += synthesized
      currentWinPlcFrames += synthesized
    }

    if outFrame < frameCount {
      sink.zero(startFrame: outFrame, endFrame: frameCount)
    }

    if plcSamplesGenerated >= plcMaxFrames {
      lastOutputSample.initialize(repeating: 0, count: channelCount)
      seedPastReadSamplesFromHeadLocked()
      historyValidFrames = 0
      rebufferAfterUnderrun = true
      mode = .prebuffering
    }

    return startFrame == 0 && synthesized == 0
  }

  private func shouldStartFromPrebufferLocked(frameCount: Int) -> Bool {
    if flushShortBurstNow && bufferedFrames > 0 {
      return true
    }
    let targetFrames = msToFrames(targetLevelMs)
    let rebufferThresholdFrames = max(msToFrames(config.minRebufferMs), (targetFrames * 4) / 5)
    let startThresholdFrames = rebufferAfterUnderrun ? max(targetFrames, rebufferThresholdFrames) : targetFrames
    return bufferedFrames >= max(startThresholdFrames, frameCount)
  }

  private func recordDrainTransitionLocked(expectedSilence: Bool) {
    hostSilencePending = false
    flushShortBurstNow = false
    if expectedSilence {
      rebufferAfterUnderrun = false
    } else {
      underrunCount += 1
      currentWinUnderruns += 1
      rebufferAfterUnderrun = true
      underrunNeedsTimestamp = true
      underrunBoostMs = min(underrunBoostMs + config.underrunBoostStepMs, config.maxUnderrunBoostMs)
      targetLevelMs = min(config.maxTargetMs, max(targetLevelMs + config.underrunBoostStepMs, desiredTargetMsLocked()))
    }
  }

  private func isLastOutputZeroLocked() -> Bool {
    for channel in 0..<channelCount where lastOutputSample[channel] != 0 {
      return false
    }
    return true
  }

  private static func nextPowerOfTwo(_ value: Int) -> Int {
    var result = 1
    while result < value {
      result <<= 1
    }
    return result
  }
}
