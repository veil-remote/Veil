import AVFoundation
import os
import PinnaceProtocol

private let audioPlayerLog = Logger(subsystem: "com.veil.client", category: "AudioPlayer")
private let audioJitterLog = Logger(subsystem: "com.veil.client", category: "audio-jitter")

/// The rendering side of audio playback, behind a protocol so the player can be unit-tested without an audio device.
protocol AudioRendering: AnyObject {
  var isRunning: Bool { get }
  var volume: Float { get set }
  func start(sampleRate: Double, channels: AVAudioChannelCount) throws
  func stop()
  func rebuildAfterMediaServicesReset()
  func schedule(_ buffer: AVAudioPCMBuffer)
  var onConfigurationChange: (() -> Void)? { get set }
}

extension AudioRendering {
  func rebuildAfterMediaServicesReset() {
    stop()
  }
}

/// Pull-based renderer backed by `AVAudioSourceNode` reading directly from an `AdaptiveAudioJitterBuffer`.
protocol PullAudioRendering: AudioRendering {
  func attachJitterBuffer(_ jitterBuffer: AdaptiveAudioJitterBuffer)
}

/// `AVAudioEngine` + `AVAudioSourceNode` pull renderer; rebuilds itself cleanly when iOS tears the graph down
/// (route change, interruption, media services reset).
final class AVAudioEngineRenderer: PullAudioRendering, @unchecked Sendable {
  private var engine = AVAudioEngine()
  private let center: NotificationCenter
  private var sourceNode: AVAudioSourceNode?
  private var jitterBuffer: AdaptiveAudioJitterBuffer?
  private var attachedFormat: AVAudioFormat?
  private var configurationToken: NSObjectProtocol?

  var onConfigurationChange: (() -> Void)?
  var volume: Float = 1 {
    didSet { sourceNode?.volume = volume }
  }

  var isRunning: Bool { engine.isRunning && sourceNode != nil }

  init(center: NotificationCenter = .default) {
    self.center = center
    observeConfigurationChanges(for: engine)
  }

  deinit {
    if let configurationToken {
      center.removeObserver(configurationToken)
    }
  }

  private func observeConfigurationChanges(for targetEngine: AVAudioEngine) {
    if let configurationToken {
      center.removeObserver(configurationToken)
    }
    configurationToken = center.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: targetEngine,
      queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      audioPlayerLog.notice("Audio engine configuration changed; restarting graph")
      self.onConfigurationChange?()
    }
  }

  func rebuildAfterMediaServicesReset() {
    stop()
    if let configurationToken {
      center.removeObserver(configurationToken)
      self.configurationToken = nil
    }
    engine = AVAudioEngine()
    observeConfigurationChanges(for: engine)
  }

  func attachJitterBuffer(_ jitterBuffer: AdaptiveAudioJitterBuffer) {
    self.jitterBuffer = jitterBuffer
  }

  func start(sampleRate: Double, channels: AVAudioChannelCount) throws {
    // `AVAudioEngine` refuses an interleaved connection (`-10868`, a hard exception, not a throw), so the graph is
    // connected with the standard deinterleaved float32 format and the pull callback renders planar frames directly.
    guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels) else {
      throw SessionAudioPlayer.PlaybackError.unsupportedFormat
    }

    if engine.isRunning {
      engine.stop()
    }
    if let existingNode = sourceNode {
      engine.detach(existingNode)
      sourceNode = nil
      engine.reset()
    }
    attachedFormat = format

    let attachedBuffer = jitterBuffer
    attachedBuffer?.reconfigure(sampleRate: sampleRate, channels: Int(channels))

    // Capture only the thread-safe jitter buffer (never `self`) so the CoreAudio realtime callback incurs
    // zero weak-self locking, zero ObjC messaging, and zero heap allocations.
    let node = AVAudioSourceNode(format: format) { isSilence, _, frameCount, audioBufferList in
      guard let attachedBuffer else {
        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
        for idx in 0..<abl.count {
          if let ptr = abl[idx].mData {
            memset(ptr, 0, Int(abl[idx].mDataByteSize))
          }
        }
        isSilence.pointee = true
        return noErr
      }
      let silence = attachedBuffer.render(into: audioBufferList, frameCount: Int(frameCount))
      isSilence.pointee = ObjCBool(silence)
      return noErr
    }
    node.volume = volume
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    sourceNode = node

    do {
      engine.prepare()
      try engine.start()
    } catch {
      engine.detach(node)
      sourceNode = nil
      attachedFormat = nil
      throw error
    }
  }

  func stop() {
    if engine.isRunning {
      engine.stop()
    }
    if let node = sourceNode {
      engine.detach(node)
      sourceNode = nil
    }
    if attachedFormat != nil {
      engine.reset()
      attachedFormat = nil
    }
  }

  func schedule(_ buffer: AVAudioPCMBuffer) {
    // Pull rendering consumes directly from `AdaptiveAudioJitterBuffer` inside `AVAudioSourceNode`.
  }
}

/// Turns the host's audio packets (framed PCM16 LE / Opus / AAC-ELD or legacy raw AAC-ELD) into sound:
/// decodes on a high-priority serial queue directly into a planar `AdaptiveAudioJitterBuffer` and lets
/// `AVAudioSourceNode` pull smoothly on CoreAudio's realtime render thread.
final class SessionAudioPlayer: @unchecked Sendable {
  enum PlaybackError: Error, Equatable, CustomStringConvertible {
    case unsupportedFormat
    case decoderUnavailable(String)

    var description: String {
      switch self {
      case .unsupportedFormat: "不支持的音频格式"
      case .decoderUnavailable(let detail): "音频解码器不可用：\(detail)"
      }
    }
  }

  enum State: Equatable {
    case idle
    case playing
    case failed(String)

    var isPlaying: Bool { self == .playing }
  }

  private let queue = DispatchQueue(label: "com.veil.client.audio-decode", qos: .userInteractive)
  private let stateLock = NSLock()
  private let renderer: any AudioRendering
  private let usesPullRendering: Bool
  let jitterBuffer: AdaptiveAudioJitterBuffer

  var rttProvider: (@Sendable () -> Double)? {
    get { stateLock.withLock { _rttProvider } }
    set { stateLock.withLock { _rttProvider = newValue } }
  }

  var videoClockProvider: (@Sendable () -> (sentAtUs: UInt64, arrivalLocalUs: UInt64, pipelineWaitUs: UInt64)?)? {
    get { stateLock.withLock { _videoClockProvider } }
    set { stateLock.withLock { _videoClockProvider = newValue } }
  }

  var onPlaybackNeedsRecovery: (@MainActor @Sendable () -> Void)? {
    get { stateLock.withLock { _onPlaybackNeedsRecovery } }
    set { stateLock.withLock { _onPlaybackNeedsRecovery = newValue } }
  }

  // Queue-confined.
  private var streamDecoder: AudioStreamDecoder?
  private var pendingAudioConfig: AudioStreamConfig?
  private var lastAutoAppliedCodec: AudioWireCodec?
  private var lastStatsLogAtSec: Double = 0
  private var lastLoggedUnderruns: Int = 0
  private var lastLoggedOverflows: Int = 0
  private var lastSilenceLogAtSec: Double = 0
  private var lastRecoveryNotificationSec: Double = 0

  private var _state: State = .idle
  private var _packetsDecoded = 0
  private var _packetsDropped = 0
  private var _silenceResets = 0
  private var _framesRendered = 0
  private var _isMuted = false
  private var _rttProvider: (@Sendable () -> Double)?
  private var _videoClockProvider: (@Sendable () -> (sentAtUs: UInt64, arrivalLocalUs: UInt64, pipelineWaitUs: UInt64)?)?
  private var _onPlaybackNeedsRecovery: (@MainActor @Sendable () -> Void)?

  init(renderer: any AudioRendering = AVAudioEngineRenderer(), isMuted: Bool = false) {
    self.renderer = renderer
    self.jitterBuffer = AdaptiveAudioJitterBuffer(
      sampleRate: AudioStreamDecoder.sampleRate,
      channels: Int(AudioStreamDecoder.channelCount),
      configuration: .wanOpus
    )
    if let pullRenderer = renderer as? any PullAudioRendering {
      pullRenderer.attachJitterBuffer(jitterBuffer)
      self.usesPullRendering = true
    } else {
      self.usesPullRendering = false
    }
    _isMuted = isMuted
    renderer.volume = isMuted ? 0 : 1
    renderer.onConfigurationChange = { [weak self] in
      self?.restartAfterConfigurationChange()
    }
  }

  var state: State {
    stateLock.withLock { _state }
  }

  var isPlaybackHealthy: Bool {
    queue.sync { _state.isPlaying && renderer.isRunning }
  }

  internal var expectedGenerationForTesting: UInt8? {
    queue.sync { streamDecoder?.expectedGeneration }
  }

  internal var lastAutoAppliedCodecForTesting: AudioWireCodec? {
    queue.sync { lastAutoAppliedCodec }
  }

  var packetsDecoded: Int { stateLock.withLock { _packetsDecoded } }
  var packetsDropped: Int { stateLock.withLock { _packetsDropped } }
  var silenceResets: Int { stateLock.withLock { _silenceResets } }
  var framesRendered: Int { stateLock.withLock { _framesRendered } }
  var jitterStats: AudioJitterStats {
    let (rttFn, videoFn) = stateLock.withLock { (_rttProvider, _videoClockProvider) }
    return jitterBuffer.stats(
      rttMs: rttFn?() ?? 0,
      videoReference: videoFn?()
    )
  }
  var isAudioActivelyPlaying: Bool { jitterBuffer.stats.isAudioActivelyPlaying }

  var isMuted: Bool {
    get { stateLock.withLock { _isMuted } }
    set {
      stateLock.withLock { _isMuted = newValue }
      queue.async { [self] in
        renderer.volume = newValue ? 0 : 1
      }
    }
  }

  func applyAudioConfig(_ config: AudioStreamConfig) {
    queue.async { [self] in
      let previous = pendingAudioConfig
      pendingAudioConfig = config
      lastAutoAppliedCodec = config.codec
      let isMetadataOnlySwitch = previous.map { prev in
        prev.generation == config.generation
          && prev.codec == config.codec
          && prev.profile == config.profile
          && prev.deliveryMode == config.deliveryMode
          && prev.frameDurationMs == config.frameDurationMs
      } ?? false
      if isMetadataOnlySwitch {
        streamDecoder?.updateConfigMetadataWithoutReset(config)
        jitterBuffer.updateStreamMetadata(config: config)
        return
      }
      streamDecoder?.applyConfig(config)
      jitterBuffer.applyConfiguration(.preset(for: config), resetEstimator: false)
      jitterBuffer.updateStreamMetadata(config: config)
    }
  }

  func updateHardwareAudioInfo(sampleRateHz: Double, outputLatencyMs: Double) {
    jitterBuffer.updateHardwareAudioInfo(sampleRateHz: sampleRateHz, outputLatencyMs: outputLatencyMs)
  }

  /// Starts decoding + playback. Safe to call repeatedly; restarts the renderer if it stopped unexpectedly.
  @discardableResult
  func start() -> Bool {
    queue.sync {
      if _state.isPlaying && renderer.isRunning { return true }
      if _state.isPlaying && !renderer.isRunning {
        audioPlayerLog.notice("Audio renderer stopped while player state was .playing; restarting graph")
      }
      do {
        let decoder = try AudioStreamDecoder()
        if let pendingAudioConfig {
          decoder.applyConfig(pendingAudioConfig)
          lastAutoAppliedCodec = pendingAudioConfig.codec
          jitterBuffer.applyConfiguration(.preset(for: pendingAudioConfig), resetEstimator: true)
          jitterBuffer.updateStreamMetadata(config: pendingAudioConfig)
        } else {
          lastAutoAppliedCodec = .aacELD
          jitterBuffer.applyConfiguration(.legacyAACELD, resetEstimator: true)
        }
        jitterBuffer.reconfigure(
          sampleRate: AudioStreamDecoder.sampleRate,
          channels: Int(AudioStreamDecoder.channelCount)
        )
        jitterBuffer.reset(resetEstimator: true)
        if let pendingAudioConfig {
          jitterBuffer.applyConfiguration(.preset(for: pendingAudioConfig), resetEstimator: true)
          jitterBuffer.updateStreamMetadata(config: pendingAudioConfig)
        }
        try renderer.start(sampleRate: AudioStreamDecoder.sampleRate, channels: AudioStreamDecoder.channelCount)
        self.streamDecoder = decoder
        self.lastStatsLogAtSec = AdaptiveAudioJitterBuffer.monotonicNowSeconds()
        self.lastLoggedUnderruns = 0
        self.lastLoggedOverflows = 0
        self.lastSilenceLogAtSec = 0
        setState(.playing)
        let cfg = jitterBuffer.config
        audioPlayerLog.notice(
          "Audio playback started (48k stereo, pull=\(self.usesPullRendering), prebuffer=\(Int(cfg.initialTargetMs))ms, range=\(Int(cfg.minTargetMs))..\(Int(cfg.maxTargetMs))ms)"
        )
        return true
      } catch {
        let detail = (error as? AudioStreamDecoder.DecoderError)?.description
          ?? (error as? AACELDDecoder.DecoderError)?.description
          ?? error.localizedDescription
        self.streamDecoder = nil
        setState(.failed(detail))
        audioPlayerLog.error("Audio playback unavailable: \(detail, privacy: .public)")
        return false
      }
    }
  }

  func stop() {
    queue.sync {
      guard _state != .idle else { return }
      let finalStats = jitterStats
      renderer.stop()
      jitterBuffer.reset(resetEstimator: true)
      streamDecoder?.clearConfig()
      streamDecoder = nil
      pendingAudioConfig = nil
      lastAutoAppliedCodec = nil
      setState(.idle)
      audioPlayerLog.notice(
        "Audio playback stopped (codec=\(finalStats.codecDisplayLabel, privacy: .public), underruns=\(finalStats.underrunCount), trims=\(finalStats.overflowTrimCount), droppedFrames=\(finalStats.overflowFramesDropped), plcMs=\(Int(finalStats.plcFramesMs.rounded())), silences=\(finalStats.hostSilenceMarkerCount), finalTarget=\(Int(finalStats.targetLevelMs))ms)"
      )
    }
  }

  /// Resets decoder state without stopping the graph (silence marker or a new window's sound must not click).
  func resetDecoder() {
    queue.sync {
      streamDecoder?.reset()
      jitterBuffer.markHostSilence()
    }
  }

  /// Tears down and recreates the underlying audio graph after `AVAudioSession.mediaServicesWereReset`.
  func handleMediaServicesWereReset() {
    queue.sync {
      renderer.rebuildAfterMediaServicesReset()
      jitterBuffer.reset(resetEstimator: true)
      streamDecoder?.clearConfig()
      streamDecoder = nil
      lastAutoAppliedCodec = nil
      setState(.idle)
      audioPlayerLog.notice("Audio player reset after media services reset")
    }
  }

  /// Feeds one host audio packet (framed `AudioPacket` or legacy raw AAC-ELD; empty `Data()` is silence).
  func enqueue(packet: Data) {
    let arrivalTimeSec = AdaptiveAudioJitterBuffer.monotonicNowSeconds()
    let wireBytes = packet.count
    queue.async { [self] in
      guard _state.isPlaying, let streamDecoder else {
        stateLock.withLock { _packetsDropped += 1 }
        if case .failed = _state {
          notifyPlaybackNeedsRecovery(throttledAt: arrivalTimeSec)
        }
        return
      }
      if !renderer.isRunning {
        notifyPlaybackNeedsRecovery(throttledAt: arrivalTimeSec)
      }
      do {
        let outcome = try streamDecoder.decode(packet)
        switch outcome {
        case .ignoredStaleGeneration:
          return

        case .silence(let isFramed, let seq, _):
          jitterBuffer.markHostSilence(at: arrivalTimeSec, sequence: seq, isFramed: isFramed)
          stateLock.withLock {
            _silenceResets += 1
            _packetsDecoded += 1
          }
          if usesPullRendering, arrivalTimeSec - lastSilenceLogAtSec >= 1.0 {
            lastSilenceLogAtSec = arrivalTimeSec
            let snapshot = jitterStats
            audioJitterLog.notice(
              "[audio-jitter] event=host-silence codec=\(snapshot.codecDisplayLabel, privacy: .public) buf=\(Int(snapshot.bufferedMs.rounded()))/\(Int(snapshot.targetLevelMs.rounded()))ms sil=\(snapshot.hostSilenceMarkerCount) ur=\(snapshot.underrunCount) plc=\(Int(snapshot.plcFramesMs.rounded()))ms"
            )
          }

        case .emptyOutput:
          audioPlayerLog.error("Audio packet produced no frames; resetting the decoder")
          stateLock.withLock { _packetsDropped += 1 }
          streamDecoder.reset()

        case .pcm(
          let decodedFrames,
          let codec,
          let isFramed,
          let seq,
          let sentAtUs,
          let captureDelayUs,
          let discontinuity,
          let generation
        ):
          if pendingAudioConfig == nil, lastAutoAppliedCodec != codec {
            lastAutoAppliedCodec = codec
            if isFramed {
              let inferredFrameMs = max(1, Int((Double(decodedFrames) / AudioStreamDecoder.sampleRate * 1000.0).rounded()))
              let inferredDeliveryMode: AudioDeliveryMode? = (codec == .pcmInt16LE && decodedFrames >= 960)
                ? .qualityPriority
                : nil
              let inferredConfig = AudioStreamConfig(
                profile: codec == .pcmInt16LE ? .pcmLossless : (codec == .opus ? .opusHigh : .legacyAACELD),
                codec: codec,
                sampleRate: Int(AudioStreamDecoder.sampleRate),
                channels: Int(AudioStreamDecoder.channelCount),
                frameDurationMs: inferredFrameMs,
                bitrate: codec == .pcmInt16LE ? 1_536_000 : 192_000,
                primingFrames: codec == .pcmInt16LE ? 0 : (codec == .opus ? 312 : 240),
                generation: generation ?? 0,
                deliveryMode: inferredDeliveryMode
              )
              jitterBuffer.applyConfiguration(.preset(for: inferredConfig), resetEstimator: false)
              jitterBuffer.updateStreamMetadata(config: inferredConfig)
            }
          }

          if usesPullRendering {
            jitterBuffer.pushPlanar(
              streamDecoder.planarLeft,
              streamDecoder.planarRight,
              frameCount: decodedFrames,
              arrivalTimeSec: arrivalTimeSec,
              wireBytes: wireBytes,
              sequence: seq,
              sentAtUs: sentAtUs,
              captureDelayUs: captureDelayUs,
              discontinuity: discontinuity
            )
            logAdaptiveJitterStatsIfNeeded(nowSec: arrivalTimeSec)
          } else {
            guard let schedulable = AVAudioPCMBuffer(
              pcmFormat: Self.playbackFormat,
              frameCapacity: AVAudioFrameCount(decodedFrames)
            ),
                  let destData = schedulable.floatChannelData
            else {
              audioPlayerLog.error("Audio packet could not allocate planar buffer for playback")
              stateLock.withLock { _packetsDropped += 1 }
              return
            }
            schedulable.frameLength = AVAudioFrameCount(decodedFrames)
            destData[0].update(from: streamDecoder.planarLeft, count: decodedFrames)
            destData[1].update(from: streamDecoder.planarRight, count: decodedFrames)
            renderer.schedule(schedulable)
          }

          stateLock.withLock {
            _packetsDecoded += 1
            _framesRendered += decodedFrames
          }
        }
      } catch {
        let detail = (error as? AudioStreamDecoder.DecoderError)?.description
          ?? (error as? AACELDDecoder.DecoderError)?.description
          ?? error.localizedDescription
        audioPlayerLog.error("Dropped undecodable audio packet: \(detail, privacy: .public)")
        stateLock.withLock { _packetsDropped += 1 }
        streamDecoder.reset()
      }
    }
  }

  /// Blocks until every queued packet has been decoded — used by tests (and by teardown before stopping).
  func flush() {
    queue.sync {}
  }

  /// The format the audio graph runs in: 48 kHz stereo deinterleaved float32.
  static let playbackFormat: AVAudioFormat = AVAudioFormat(
    standardFormatWithSampleRate: AudioStreamDecoder.sampleRate,
    channels: AudioStreamDecoder.channelCount
  )!

  /// Copies interleaved float32 frames into a deinterleaved buffer of `format`.
  static func planarCopy(from source: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
    let frames = Int(source.frameLength)
    let channels = Int(format.channelCount)
    guard frames > 0, channels > 0, let sourceData = source.floatChannelData,
          let destination = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
          let destinationData = destination.floatChannelData
    else { return nil }
    destination.frameLength = AVAudioFrameCount(frames)
    if source.format.isInterleaved {
      for channel in 0..<channels {
        for frame in 0..<frames {
          destinationData[channel][frame] = sourceData[0][frame * channels + channel]
        }
      }
    } else {
      let copyable = min(channels, Int(source.format.channelCount))
      for channel in 0..<copyable {
        destinationData[channel].update(from: sourceData[channel], count: frames)
      }
    }
    return destination
  }

  private func logAdaptiveJitterStatsIfNeeded(nowSec: Double) {
    let snapshot = jitterStats
    let underrunOccurred = snapshot.underrunCount != lastLoggedUnderruns
    let trimOccurred = snapshot.overflowTrimCount != lastLoggedOverflows
    let periodicDue = (nowSec - lastStatsLogAtSec) >= 2.0
    guard underrunOccurred || trimOccurred || periodicDue else { return }

    let event: String
    if underrunOccurred && trimOccurred {
      event = "underrun+reposition"
    } else if underrunOccurred {
      event = "underrun"
    } else if trimOccurred {
      event = "reposition"
    } else {
      event = "periodic"
    }

    lastStatsLogAtSec = nowSec
    lastLoggedUnderruns = snapshot.underrunCount
    lastLoggedOverflows = snapshot.overflowTrimCount

    let lossStr = String(format: "%.1f", snapshot.effectiveLossPct)
    let rateStr = String(format: "%.4f", snapshot.resampleRatio)
    let avStr = snapshot.avSyncOffsetMs.map { String(format: "%+.0fms", $0) } ?? "n/a"
    let muteStr = snapshot.muteHostAudio.map { $0 ? "1" : "0" } ?? "n/a"
    let pathStr = snapshot.capturePath ?? "n/a"
    audioJitterLog.notice(
      "[audio-jitter] event=\(event, privacy: .public) codec=\(snapshot.codecDisplayLabel, privacy: .public) mode=\(snapshot.deliveryModeDisplayLabel, privacy: .public) muteMac=\(muteStr, privacy: .public) path=\(pathStr, privacy: .public) kbps=\(Int(snapshot.measuredBitrateKbps.rounded())) hwHz=\(Int(snapshot.hardwareSampleRateHz.rounded())) buf=\(Int(snapshot.bufferedMs.rounded()))/\(Int(snapshot.targetLevelMs.rounded()))ms ur=\(snapshot.underrunCount)(10s=\(snapshot.recentUnderrunCount)) repo=\(snapshot.overflowTrimCount) plc=\(Int(snapshot.plcFramesMs.rounded()))ms loss=\(lossStr, privacy: .public)% ooo=\(snapshot.outOfOrderPacketCount) drift=\(Int(snapshot.estimatedDriftPpm.rounded()))ppm rate=\(rateStr, privacy: .public) e2e=\(Int(snapshot.endToEndLatencyMs.rounded()))ms av=\(avStr, privacy: .public)"
    )
  }

  private func restartAfterConfigurationChange() {
    queue.async { [self] in
      guard _state != .idle else { return }
      do {
        jitterBuffer.reset(resetEstimator: false)
        try renderer.start(sampleRate: AudioStreamDecoder.sampleRate, channels: AudioStreamDecoder.channelCount)
        if streamDecoder == nil {
          let decoder = try AudioStreamDecoder()
          if let pendingAudioConfig {
            decoder.applyConfig(pendingAudioConfig)
            lastAutoAppliedCodec = pendingAudioConfig.codec
          }
          streamDecoder = decoder
        } else {
          streamDecoder?.reset()
        }
        setState(.playing)
        audioPlayerLog.notice("Audio graph restarted after configuration change")
      } catch {
        setState(.failed(error.localizedDescription))
        audioPlayerLog.error("Audio graph restart failed: \(error.localizedDescription, privacy: .public)")
        notifyPlaybackNeedsRecovery(throttledAt: nil)
      }
    }
  }

  private func notifyPlaybackNeedsRecovery(throttledAt nowSec: Double?) {
    if let nowSec {
      guard nowSec - lastRecoveryNotificationSec >= 0.5 else { return }
      lastRecoveryNotificationSec = nowSec
    } else {
      lastRecoveryNotificationSec = AdaptiveAudioJitterBuffer.monotonicNowSeconds()
    }
    guard let callback = stateLock.withLock({ _onPlaybackNeedsRecovery }) else { return }
    Task { @MainActor in
      callback()
    }
  }

  private func setState(_ newState: State) {
    stateLock.withLock { _state = newState }
  }
}
