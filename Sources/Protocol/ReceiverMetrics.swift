import CoreGraphics
import Foundation
import PinnaceProtocol

/// Tracks incoming video packets and produces 250ms `ReceiverReport` payloads (`Protocol/v1.md` §5.3 & §7).
public final class ReceiverMetrics: @unchecked Sendable {
  private let lock = NSLock()
  private var windowBytes: Int = 0
  private var windowStartUs: UInt64?
  private var minClockOffsetUs: Int64?
  private var lastQueueDelayMs: Int = 0
  private var lastCapacityBps: Int?

  public init() {}

  public static func monotonicNowUs() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000
  }

  public func reset() {
    lock.withLock {
      windowBytes = 0
      windowStartUs = nil
      minClockOffsetUs = nil
      lastQueueDelayMs = 0
      lastCapacityBps = nil
    }
  }

  public func recordVideoPacket(
    sentAtUs: UInt64,
    payloadByteCount: Int,
    tookUs: UInt32,
    nowUs: UInt64 = ReceiverMetrics.monotonicNowUs()
  ) {
    lock.withLock {
      if windowStartUs == nil {
        windowStartUs = nowUs
      }
      windowBytes += max(0, payloadByteCount)

      let rawOffset = Int64(bitPattern: nowUs) &- Int64(bitPattern: sentAtUs)
      if let baseline = minClockOffsetUs {
        if rawOffset < baseline {
          minClockOffsetUs = rawOffset
          lastQueueDelayMs = 0
        } else {
          lastQueueDelayMs = max(0, Int((rawOffset - baseline) / 1000))
        }
      } else {
        minClockOffsetUs = rawOffset
        lastQueueDelayMs = 0
      }

      if payloadByteCount >= 16_000, tookUs >= 1_500 {
        let bits = UInt64(payloadByteCount) * 8
        let bps = (bits * 1_000_000) / UInt64(tookUs)
        lastCapacityBps = Int(min(bps, UInt64(Int.max)))
      }
    }
  }

  public func drainReport(nowUs: UInt64 = ReceiverMetrics.monotonicNowUs()) -> ReceiverReport? {
    lock.withLock {
      guard windowBytes > 0, let start = windowStartUs else {
        windowStartUs = nowUs
        return nil
      }
      let elapsedMs = max(1, Int((nowUs >= start ? (nowUs - start) : 0) / 1000))
      let report = ReceiverReport(
        bytes: windowBytes,
        milliseconds: elapsedMs,
        queueDelay: lastQueueDelayMs,
        capacity: lastCapacityBps
      )
      windowBytes = 0
      windowStartUs = nowUs
      lastCapacityBps = nil
      return report
    }
  }
}

/// Thread-safe live stream telemetry capturing M1 TTFF, decode/render FPS, bitrate, and click response latency.
public final class StreamTelemetry: @unchecked Sendable {
  public struct ClickTrace: Codable, Sendable, Equatable {
    public let kind: String
    public let label: String
    public let sentAtMs: UInt64
    public var nextFrameAtMs: [UInt64]
    public var firstFrameDeltaMs: Int?
  }

  public struct Snapshot: Codable, Sendable, Equatable {
    public let connectStartedMs: UInt64?
    public let transportConnectedMs: UInt64?
    public let helloReceivedMs: UInt64?
    public let beginSessionSentMs: UInt64?
    public let sessionReadyMs: UInt64?
    public let controllerReceivedMs: UInt64?
    public let qualityReceivedMs: UInt64?
    public let videoSinkAttachedMs: UInt64?
    public let launcherRequestedMs: UInt64?
    public let firstPacketReceivedMs: UInt64?
    public let firstSampleEnqueuedMs: UInt64?

    public let connectToTransportMs: Int?
    public let transportToHelloMs: Int?
    public let helloToBeginSessionMs: Int?
    public let beginSessionToSessionReadyMs: Int?
    public let sessionReadyToControllerMs: Int?
    public let sessionReadyToQualityMs: Int?
    public let sessionReadyToSinkAttachedMs: Int?
    public let sessionReadyToFirstPacketMs: Int?
    public let qualityToFirstPacketMs: Int?
    public let firstPacketToFirstSampleMs: Int?

    public let ttffFromConnectMs: Int?
    public let ttffFromBeginSessionMs: Int?
    public let ttffFromSessionReadyMs: Int?

    public let streamDurationMs: UInt64
    public let packetsReceived: Int
    public let samplesEnqueued: Int
    public let samplesDropped: Int
    public let needsKeyframeCount: Int
    public let rendererFlushCount: Int
    public let lastRendererError: String?

    public let videoWidth: Int
    public let videoHeight: Int
    public let codec: String
    public let carrier: String
    public let rttMs: UInt32
    public let totalVideoBytes: Int

    public let avgDecodeFPS: Double
    public let activeSecondAvgDecodeFPS: Double
    public let rolling1sDecodeFPS: Double
    public let peak1sDecodeFPS: Double

    public let displayLinkTicks: Int
    public let avgDisplayLinkFPS: Double
    public let rolling1sDisplayLinkFPS: Double

    public let avgBitrateKbps: Double
    public let rolling1sBitrateKbps: Double
    public let peak1sBitrateKbps: Double

    public let hostReportedFPS: Int?
    public let hostReportedBitrateBps: Int?
    public let parseEnqueueAvgMs: Double
    public let parseEnqueueMaxMs: Double
    public let clickTraces: [ClickTrace]
  }

  private let lock = NSLock()
  private var connectStartedMs: UInt64?
  private var transportConnectedMs: UInt64?
  private var helloReceivedMs: UInt64?
  private var beginSessionSentMs: UInt64?
  private var sessionReadyMs: UInt64?
  private var controllerReceivedMs: UInt64?
  private var qualityReceivedMs: UInt64?
  private var videoSinkAttachedMs: UInt64?
  private var launcherRequestedMs: UInt64?
  private var firstPacketReceivedMs: UInt64?
  private var firstSampleEnqueuedMs: UInt64?
  private var lastPacketReceivedMs: UInt64?
  private var lastSampleEnqueuedMs: UInt64?

  private var packetsReceived: Int = 0
  private var samplesEnqueued: Int = 0
  private var samplesDropped: Int = 0
  private var needsKeyframeCount: Int = 0
  private var rendererFlushCount: Int = 0
  private var lastRendererError: String?

  private var videoWidth: Int = 0
  private var videoHeight: Int = 0
  private var codec: String = ""
  private var carrier: String = ""
  private var rttMs: UInt32 = 0
  private var totalVideoBytes: Int = 0

  private var hostReportedFPS: Int?
  private var hostReportedBitrateBps: Int?
  private var totalParseEnqueueUs: UInt64 = 0
  private var parseEnqueueCount: Int = 0
  private var maxParseEnqueueUs: UInt64 = 0

  private var recentSampleTimestampsMs: [UInt64] = []
  private var recentPacketBytes: [(ms: UInt64, bytes: Int)] = []
  private var recentDisplayLinkMs: [UInt64] = []
  private var displayLinkTicks: Int = 0
  private var firstDisplayLinkMs: UInt64?

  private var bucketStartMs: UInt64?
  private var bucketSamples: Int = 0
  private var bucketBytes: Int = 0
  private var activeSecondSampleCounts: [Int] = []
  private var peak1sDecodeFPS: Double = 0
  private var peak1sBitrateKbps: Double = 0

  private var clickTraces: [ClickTrace] = []

  public init() {}

  private static func nowMs() -> UInt64 {
    ReceiverMetrics.monotonicNowUs() / 1000
  }

  public func resetAndMarkConnectStart() {
    let now = Self.nowMs()
    lock.withLock {
      connectStartedMs = now
      transportConnectedMs = nil
      helloReceivedMs = nil
      beginSessionSentMs = nil
      sessionReadyMs = nil
      controllerReceivedMs = nil
      qualityReceivedMs = nil
      videoSinkAttachedMs = nil
      launcherRequestedMs = nil
      firstPacketReceivedMs = nil
      firstSampleEnqueuedMs = nil
      lastPacketReceivedMs = nil
      lastSampleEnqueuedMs = nil

      packetsReceived = 0
      samplesEnqueued = 0
      samplesDropped = 0
      needsKeyframeCount = 0
      rendererFlushCount = 0
      lastRendererError = nil

      videoWidth = 0
      videoHeight = 0
      codec = ""
      carrier = ""
      rttMs = 0
      totalVideoBytes = 0

      hostReportedFPS = nil
      hostReportedBitrateBps = nil
      totalParseEnqueueUs = 0
      parseEnqueueCount = 0
      maxParseEnqueueUs = 0

      recentSampleTimestampsMs.removeAll()
      recentPacketBytes.removeAll()
      recentDisplayLinkMs.removeAll()
      displayLinkTicks = 0
      firstDisplayLinkMs = nil

      bucketStartMs = nil
      bucketSamples = 0
      bucketBytes = 0
      activeSecondSampleCounts.removeAll()
      peak1sDecodeFPS = 0
      peak1sBitrateKbps = 0

      clickTraces.removeAll()
    }
  }

  public func markTransportConnected(carrier: String, rttMs: UInt32) {
    let now = Self.nowMs()
    lock.withLock {
      if transportConnectedMs == nil {
        transportConnectedMs = now
      }
      self.carrier = carrier
      self.rttMs = rttMs
    }
  }

  public func markHelloReceived() {
    let now = Self.nowMs()
    lock.withLock {
      if helloReceivedMs == nil {
        helloReceivedMs = now
      }
    }
  }

  public func markBeginSessionSent() {
    let now = Self.nowMs()
    lock.withLock {
      if beginSessionSentMs == nil {
        beginSessionSentMs = now
      }
    }
  }

  public func markSessionReady(codec: String, carrier: String) {
    let now = Self.nowMs()
    lock.withLock {
      if sessionReadyMs == nil {
        sessionReadyMs = now
      }
      self.codec = codec
      self.carrier = carrier
    }
  }

  public func markControllerReceived() {
    let now = Self.nowMs()
    lock.withLock {
      if controllerReceivedMs == nil {
        controllerReceivedMs = now
      }
    }
  }

  public func markQualityReceived() {
    let now = Self.nowMs()
    lock.withLock {
      if qualityReceivedMs == nil {
        qualityReceivedMs = now
      }
    }
  }

  public func markVideoSinkAttached() {
    let now = Self.nowMs()
    lock.withLock {
      if videoSinkAttachedMs == nil {
        videoSinkAttachedMs = now
      }
    }
  }

  public func markLauncherRequested() {
    let now = Self.nowMs()
    lock.withLock {
      if launcherRequestedMs == nil {
        launcherRequestedMs = now
      }
    }
  }

  public func recordHostQuality(fps: Int, bitrateBps: Int) {
    lock.withLock {
      hostReportedFPS = fps
      hostReportedBitrateBps = bitrateBps
    }
  }

  public func recordPacketReceived(bytes: Int, rttMs: UInt32) {
    let now = Self.nowMs()
    lock.withLock {
      if firstPacketReceivedMs == nil {
        firstPacketReceivedMs = now
      }
      lastPacketReceivedMs = now
      packetsReceived += 1
      totalVideoBytes += max(0, bytes)
      self.rttMs = rttMs

      recentPacketBytes.append((now, max(0, bytes)))
      pruneWindowLocked(nowMs: now)
      advanceBucketLocked(nowMs: now, bytesDelta: max(0, bytes), sampleDelta: 0)
    }
  }

  public func recordSampleEnqueued(dimensions: CGSize, parseEnqueueUs: UInt64 = 0) {
    let now = Self.nowMs()
    var isFirstSample = false
    lock.withLock {
      if firstSampleEnqueuedMs == nil {
        firstSampleEnqueuedMs = now
        isFirstSample = true
      }
      lastSampleEnqueuedMs = now
      samplesEnqueued += 1
      videoWidth = Int(dimensions.width)
      videoHeight = Int(dimensions.height)
      if parseEnqueueUs > 0 {
        totalParseEnqueueUs += parseEnqueueUs
        parseEnqueueCount += 1
        maxParseEnqueueUs = max(maxParseEnqueueUs, parseEnqueueUs)
      }

      recentSampleTimestampsMs.append(now)
      pruneWindowLocked(nowMs: now)
      advanceBucketLocked(nowMs: now, bytesDelta: 0, sampleDelta: 1)

      for idx in clickTraces.indices {
        if now >= clickTraces[idx].sentAtMs,
           now - clickTraces[idx].sentAtMs <= 5_000,
           clickTraces[idx].nextFrameAtMs.count < 3
        {
          clickTraces[idx].nextFrameAtMs.append(now)
          if clickTraces[idx].firstFrameDeltaMs == nil {
            clickTraces[idx].firstFrameDeltaMs = Int(now - clickTraces[idx].sentAtMs)
          }
        }
      }
    }
    if isFirstSample {
      DispatchQueue.global(qos: .utility).async { [weak self] in
        self?.writeJSONSnapshot()
      }
    }
  }

  public func recordNeedsKeyframe() {
    lock.withLock {
      needsKeyframeCount += 1
    }
  }

  public func recordDropped() {
    lock.withLock {
      samplesDropped += 1
    }
  }

  public func recordRendererFlush(error: String?) {
    lock.withLock {
      rendererFlushCount += 1
      if let error, !error.isEmpty {
        lastRendererError = error
      }
    }
  }

  public func recordDisplayLinkTick() {
    let now = Self.nowMs()
    lock.withLock {
      if firstDisplayLinkMs == nil {
        firstDisplayLinkMs = now
      }
      displayLinkTicks += 1
      recentDisplayLinkMs.append(now)
      let cutoff = now >= 1_000 ? (now - 1_000) : 0
      while let first = recentDisplayLinkMs.first, first < cutoff {
        recentDisplayLinkMs.removeFirst()
      }
    }
  }

  public func recordClick(kind: String, label: String) {
    let now = Self.nowMs()
    lock.withLock {
      clickTraces.append(
        ClickTrace(
          kind: kind,
          label: label,
          sentAtMs: now,
          nextFrameAtMs: [],
          firstFrameDeltaMs: nil
        )
      )
      if clickTraces.count > 100 {
        clickTraces.removeFirst(clickTraces.count - 100)
      }
    }
  }

  public func snapshot() -> Snapshot {
    let now = Self.nowMs()
    return lock.withLock {
      pruneWindowLocked(nowMs: now)
      let linkCutoff = now >= 1_000 ? (now - 1_000) : 0
      while let first = recentDisplayLinkMs.first, first < linkCutoff {
        recentDisplayLinkMs.removeFirst()
      }

      let streamStart = sessionReadyMs ?? firstPacketReceivedMs ?? firstSampleEnqueuedMs
      let streamDurationMs: UInt64 = if let start = streamStart, now > start {
        now - start
      } else {
        0
      }

      let sampleSpanSec: Double = if let first = firstSampleEnqueuedMs, now > first {
        max(0.05, Double(now - first) / 1000.0)
      } else {
        0
      }

      let avgDecodeFPS = sampleSpanSec > 0 ? Double(samplesEnqueued) / sampleSpanSec : 0
      let rolling1sDecodeFPS = Double(recentSampleTimestampsMs.count)

      var allBucketSamples = activeSecondSampleCounts
      if bucketSamples > 0 {
        allBucketSamples.append(bucketSamples)
      }
      let activeSecondAvgDecodeFPS: Double = if !allBucketSamples.isEmpty {
        Double(allBucketSamples.reduce(0, +)) / Double(allBucketSamples.count)
      } else {
        avgDecodeFPS
      }

      let currentBucketFPS = Double(bucketSamples)
      let effectivePeakFPS = max(peak1sDecodeFPS, currentBucketFPS)

      let packetSpanSec: Double = if let firstPkt = firstPacketReceivedMs, now > firstPkt {
        max(0.05, Double(now - firstPkt) / 1000.0)
      } else {
        0
      }
      let avgBitrateKbps = packetSpanSec > 0 ? (Double(totalVideoBytes) * 8.0 / packetSpanSec / 1000.0) : 0
      let rollingBytes = recentPacketBytes.reduce(0) { $0 + $1.bytes }
      let rolling1sBitrateKbps = Double(rollingBytes) * 8.0 / 1000.0
      let effectivePeakKbps = max(peak1sBitrateKbps, rolling1sBitrateKbps)

      let dlSpanSec: Double = if let firstDL = firstDisplayLinkMs, now > firstDL {
        max(0.05, Double(now - firstDL) / 1000.0)
      } else {
        0
      }
      let avgDisplayLinkFPS = dlSpanSec > 0 ? Double(displayLinkTicks) / dlSpanSec : 0
      let rolling1sDisplayLinkFPS = Double(recentDisplayLinkMs.count)

      let ttffConnect = Self.stepDelta(from: connectStartedMs, to: firstSampleEnqueuedMs)
      let ttffBegin = Self.stepDelta(from: beginSessionSentMs, to: firstSampleEnqueuedMs)
      let ttffReady = Self.stepDelta(from: sessionReadyMs, to: firstSampleEnqueuedMs)

      let parseAvgMs = parseEnqueueCount > 0 ? (Double(totalParseEnqueueUs) / Double(parseEnqueueCount) / 1000.0) : 0
      let parseMaxMs = Double(maxParseEnqueueUs) / 1000.0

      return Snapshot(
        connectStartedMs: connectStartedMs,
        transportConnectedMs: transportConnectedMs,
        helloReceivedMs: helloReceivedMs,
        beginSessionSentMs: beginSessionSentMs,
        sessionReadyMs: sessionReadyMs,
        controllerReceivedMs: controllerReceivedMs,
        qualityReceivedMs: qualityReceivedMs,
        videoSinkAttachedMs: videoSinkAttachedMs,
        launcherRequestedMs: launcherRequestedMs,
        firstPacketReceivedMs: firstPacketReceivedMs,
        firstSampleEnqueuedMs: firstSampleEnqueuedMs,
        connectToTransportMs: Self.stepDelta(from: connectStartedMs, to: transportConnectedMs),
        transportToHelloMs: Self.stepDelta(from: transportConnectedMs, to: helloReceivedMs),
        helloToBeginSessionMs: Self.stepDelta(from: helloReceivedMs, to: beginSessionSentMs),
        beginSessionToSessionReadyMs: Self.stepDelta(from: beginSessionSentMs, to: sessionReadyMs),
        sessionReadyToControllerMs: Self.stepDelta(from: sessionReadyMs, to: controllerReceivedMs),
        sessionReadyToQualityMs: Self.stepDelta(from: sessionReadyMs, to: qualityReceivedMs),
        sessionReadyToSinkAttachedMs: Self.signedDelta(from: sessionReadyMs, to: videoSinkAttachedMs),
        sessionReadyToFirstPacketMs: Self.stepDelta(from: sessionReadyMs, to: firstPacketReceivedMs),
        qualityToFirstPacketMs: Self.stepDelta(from: qualityReceivedMs, to: firstPacketReceivedMs),
        firstPacketToFirstSampleMs: Self.stepDelta(from: firstPacketReceivedMs, to: firstSampleEnqueuedMs),
        ttffFromConnectMs: ttffConnect,
        ttffFromBeginSessionMs: ttffBegin,
        ttffFromSessionReadyMs: ttffReady,
        streamDurationMs: streamDurationMs,
        packetsReceived: packetsReceived,
        samplesEnqueued: samplesEnqueued,
        samplesDropped: samplesDropped,
        needsKeyframeCount: needsKeyframeCount,
        rendererFlushCount: rendererFlushCount,
        lastRendererError: lastRendererError,
        videoWidth: videoWidth,
        videoHeight: videoHeight,
        codec: codec,
        carrier: carrier,
        rttMs: rttMs,
        totalVideoBytes: totalVideoBytes,
        avgDecodeFPS: avgDecodeFPS,
        activeSecondAvgDecodeFPS: activeSecondAvgDecodeFPS,
        rolling1sDecodeFPS: rolling1sDecodeFPS,
        peak1sDecodeFPS: effectivePeakFPS,
        displayLinkTicks: displayLinkTicks,
        avgDisplayLinkFPS: avgDisplayLinkFPS,
        rolling1sDisplayLinkFPS: rolling1sDisplayLinkFPS,
        avgBitrateKbps: avgBitrateKbps,
        rolling1sBitrateKbps: rolling1sBitrateKbps,
        peak1sBitrateKbps: effectivePeakKbps,
        hostReportedFPS: hostReportedFPS,
        hostReportedBitrateBps: hostReportedBitrateBps,
        parseEnqueueAvgMs: parseAvgMs,
        parseEnqueueMaxMs: parseMaxMs,
        clickTraces: clickTraces
      )
    }
  }

  public func writeJSONSnapshot(fileName: String = "m1-telemetry.json") {
    let snap = snapshot()
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
      return
    }
    let sanitized = (fileName as NSString).lastPathComponent
    let targetName = sanitized.isEmpty ? "m1-telemetry.json" : sanitized
    let url = docs.appendingPathComponent(targetName)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(snap) else { return }
    try? data.write(to: url, options: .atomic)
  }

  private static func stepDelta(from start: UInt64?, to end: UInt64?) -> Int? {
    guard let start, let end, end >= start else { return nil }
    return Int(end - start)
  }

  private static func signedDelta(from start: UInt64?, to end: UInt64?) -> Int? {
    guard let start, let end else { return nil }
    return Int(Int64(end) - Int64(start))
  }

  private func pruneWindowLocked(nowMs: UInt64) {
    let cutoff = nowMs >= 1_000 ? (nowMs - 1_000) : 0
    while let first = recentSampleTimestampsMs.first, first < cutoff {
      recentSampleTimestampsMs.removeFirst()
    }
    while let first = recentPacketBytes.first, first.ms < cutoff {
      recentPacketBytes.removeFirst()
    }
  }

  private func advanceBucketLocked(nowMs: UInt64, bytesDelta: Int, sampleDelta: Int) {
    if let start = bucketStartMs {
      if nowMs >= start + 1_000 {
        let elapsedSec = Double(nowMs - start) / 1000.0
        if bucketSamples > 0 {
          activeSecondSampleCounts.append(bucketSamples)
          peak1sDecodeFPS = max(peak1sDecodeFPS, Double(bucketSamples) / min(max(elapsedSec, 1.0), 2.0))
        }
        if bucketBytes > 0 {
          let kbps = Double(bucketBytes) * 8.0 / 1000.0 / min(max(elapsedSec, 1.0), 2.0)
          peak1sBitrateKbps = max(peak1sBitrateKbps, kbps)
        }
        bucketStartMs = nowMs
        bucketSamples = 0
        bucketBytes = 0
      }
    } else {
      bucketStartMs = nowMs
    }
    bucketSamples += sampleDelta
    bucketBytes += bytesDelta
  }
}
