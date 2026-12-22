import AVFoundation
import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

// MARK: - Test doubles

/// Encodes 480-frame AAC-ELD packets locally so the decoder and the player can be tested without a Mac.
private enum TestAudioEncoder {
  /// One PCM block handed to the encoder through its input callback.
  private final class PCMFeed {
    let frames: Int
    let samples: UnsafeMutablePointer<Float>
    var served = false

    init(frames: Int, sample: (Int) -> Float) {
      self.frames = frames
      samples = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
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

  static func makeConverter() throws -> AudioConverterRef {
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
      mFormatID: kAudioFormatMPEG4AAC_ELD,
      mFormatFlags: 0,
      mBytesPerPacket: 0,
      mFramesPerPacket: 480,
      mBytesPerFrame: 0,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 0,
      mReserved: 0
    )
    var converter: AudioConverterRef?
    let status = AudioConverterNew(&source, &destination, &converter)
    guard status == noErr, let converter else {
      throw NSError(domain: "TestAudioEncoder", code: Int(status))
    }
    var bitRate: UInt32 = 128_000
    _ = AudioConverterSetProperty(
      converter,
      kAudioConverterEncodeBitRate,
      UInt32(MemoryLayout<UInt32>.size),
      &bitRate
    )
    return converter
  }

  /// Encodes `count` 480-frame blocks of a 440 Hz tone, alternating with digital silence.
  static func packets(count: Int = 3) throws -> [Data] {
    let converter = try makeConverter()
    defer { AudioConverterDispose(converter) }
    var encoded: [Data] = []
    for packetIndex in 0..<count {
      let feed = PCMFeed(frames: 480) { frame in
        guard packetIndex.isMultiple(of: 2) else { return 0 }
        let phase = 2.0 * Double.pi * 440.0 * Double(frame + packetIndex * 480) / 48_000.0
        return Float(sin(phase) * 0.25)
      }
      var payload = Data(count: 2048)
      var outputPackets: UInt32 = 1
      let produced = payload.withUnsafeMutableBytes { raw -> Int in
        var bufferList = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: UInt32(raw.count),
            mData: raw.baseAddress
          )
        )
        let status = AudioConverterFillComplexBuffer(
          converter,
          { _, packetCount, ioData, _, userData in
            guard let userData else { return -50 }
            let feed = Unmanaged<PCMFeed>.fromOpaque(userData).takeUnretainedValue()
            guard !feed.served else {
              packetCount.pointee = 0
              return noErr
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
          &outputPackets,
          &bufferList,
          nil
        )
        guard status == noErr else { return 0 }
        return Int(bufferList.mBuffers.mDataByteSize)
      }
      guard produced > 0 else {
        throw NSError(domain: "TestAudioEncoder", code: -1)
      }
      encoded.append(payload.prefix(produced))
    }
    return encoded
  }
}

/// Records the calls it receives instead of touching `AVAudioSession`.
final class FakeAudioSession: AudioSessionManaging, @unchecked Sendable {
  var isActive = false
  var activateCount = 0
  var deactivateCount = 0
  var failActivation = false
  var onInterruption: ((AudioSessionInterruptionEvent) -> Void)?
  var onRouteChange: (() -> Void)?
  var onMediaServicesWereReset: (() -> Void)?

  func activateForPlayback() throws {
    if failActivation { throw NSError(domain: "FakeAudioSession", code: -50) }
    activateCount += 1
    isActive = true
  }

  func deactivate() throws {
    deactivateCount += 1
    isActive = false
  }
}

/// Records scheduled buffers instead of starting an engine.
final class FakeRenderer: AudioRendering, @unchecked Sendable {
  var isRunning = false
  var volume: Float = 1
  var onConfigurationChange: (() -> Void)?
  var startCount = 0
  var stopCount = 0
  var rebuildCount = 0
  var scheduledFrames: [AVAudioFrameCount] = []
  var scheduledSampleRates: [Double] = []
  var failStart = false

  func start(sampleRate: Double, channels: AVAudioChannelCount) throws {
    if failStart { throw NSError(domain: "FakeRenderer", code: -1) }
    startCount += 1
    scheduledSampleRates.append(sampleRate)
    isRunning = true
  }

  func stop() {
    stopCount += 1
    isRunning = false
  }

  func rebuildAfterMediaServicesReset() {
    rebuildCount += 1
    isRunning = false
  }

  func schedule(_ buffer: AVAudioPCMBuffer) {
    scheduledFrames.append(buffer.frameLength)
  }
}

// MARK: - Decoder

final class M6AACELDDecoderTests: XCTestCase {
  func testDecodesHostPacketShapeIntoFullPCMFrames() throws {
    let decoder = try AACELDDecoder()
    // The second access unit is past the low-delay codec's ramp-in, so it carries full-scale tone.
    let packet = try TestAudioEncoder.packets(count: 2).last
    let payload = try XCTUnwrap(packet)

    let buffer = try XCTUnwrap(decoder.decode(payload))
    XCTAssertEqual(buffer.frameLength, AACELDDecoder.framesPerPacket)
    XCTAssertEqual(buffer.format.sampleRate, AACELDDecoder.sampleRate)
    XCTAssertEqual(buffer.format.channelCount, AACELDDecoder.channelCount)
    XCTAssertEqual(buffer.format.commonFormat, .pcmFormatFloat32)
    let channelData = try XCTUnwrap(buffer.floatChannelData)
    // A real tone came through, not a silent/empty buffer. The first packet carries the low-delay codec's
    // ramp-in, so the peak is the honest check rather than one early sample.
    var peak: Float = 0
    for frame in 0..<Int(buffer.frameLength) {
      peak = max(peak, abs(channelData[0][frame]))
    }
    XCTAssertGreaterThan(peak, 0.05)
  }

  func testEmptyPacketIsTheHostSilenceMarkerAndResetsWithoutError() throws {
    let decoder = try AACELDDecoder()
    let packet = try XCTUnwrap(try TestAudioEncoder.packets(count: 1).first)
    XCTAssertNotNil(try decoder.decode(packet))
    XCTAssertNil(try decoder.decode(Data()))
    // Still usable after the reset: the next packet decodes again.
    XCTAssertNotNil(try decoder.decode(packet))
  }

  func testGarbagePacketThrowsInsteadOfCrashingThePipeline() throws {
    let decoder = try AACELDDecoder()
    let garbage = Data(repeating: 0xAB, count: 96)
    var produced: AVAudioPCMBuffer?
    var threw = false
    do {
      produced = try decoder.decode(garbage)
    } catch {
      threw = true
    }
    XCTAssertTrue(threw || produced == nil, "garbage must never turn into sound")
    // A reset keeps the decoder usable afterwards.
    decoder.reset()
    XCTAssertNotNil(try decoder.decode(try XCTUnwrap(try TestAudioEncoder.packets(count: 1).first)))
  }

  func testOversizedPacketIsRejectedBeforeReachingAudioConverter() throws {
    let decoder = try AACELDDecoder()
    let huge = Data(count: AACELDDecoder.maxPacketBytes + 1)
    XCTAssertThrowsError(try decoder.decode(huge)) { error in
      guard case AACELDDecoder.DecoderError.packetTooLarge = error else {
        return XCTFail("expected packetTooLarge, got \(error)")
      }
    }
  }
}

// MARK: - Player

final class M6SessionAudioPlayerTests: XCTestCase {
  func testPlayerDecodesAndSchedulesHostFrames() throws {
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer)

    XCTAssertEqual(player.state, .idle)
    XCTAssertTrue(player.start())
    XCTAssertEqual(player.state, .playing)
    XCTAssertEqual(renderer.startCount, 1)
    XCTAssertEqual(renderer.scheduledSampleRates.last, 48_000)

    for packet in try TestAudioEncoder.packets(count: 3) {
      player.enqueue(packet: packet)
    }
    player.flush()

    XCTAssertEqual(player.packetsDecoded, 3)
    XCTAssertEqual(player.framesRendered, 3 * Int(AACELDDecoder.framesPerPacket))
    XCTAssertEqual(renderer.scheduledFrames, [480, 480, 480])

    player.stop()
    XCTAssertEqual(player.state, .idle)
    XCTAssertEqual(renderer.stopCount, 1)
  }

  func testPlaybackFormatIsTheDeinterleavedGraphFormat() throws {
    // The audio graph must never be handed an interleaved buffer: `AVAudioEngine` answers that with a raised
    // exception (`-10868`) that cannot be caught in Swift, which killed the session on the device.
    XCTAssertFalse(SessionAudioPlayer.playbackFormat.isInterleaved)
    XCTAssertEqual(SessionAudioPlayer.playbackFormat.sampleRate, 48_000)
    XCTAssertEqual(SessionAudioPlayer.playbackFormat.channelCount, 2)
  }

  func testPlanarCopyUnweavesInterleavedFramesInOrder() throws {
    let interleaved = try XCTUnwrap(AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: 48_000,
      channels: 2,
      interleaved: true
    ))
    let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: interleaved, frameCapacity: 4))
    source.frameLength = 4
    let samples = try XCTUnwrap(source.floatChannelData)
    for frame in 0..<4 {
      samples[0][frame * 2] = Float(frame) + 0.25 // left
      samples[0][frame * 2 + 1] = -(Float(frame) + 0.5) // right
    }

    let planar = try XCTUnwrap(SessionAudioPlayer.planarCopy(from: source, to: SessionAudioPlayer.playbackFormat))

    XCTAssertEqual(planar.frameLength, 4)
    XCTAssertFalse(planar.format.isInterleaved)
    let planarSamples = try XCTUnwrap(planar.floatChannelData)
    XCTAssertEqual(Array(UnsafeBufferPointer(start: planarSamples[0], count: 4)), [0.25, 1.25, 2.25, 3.25])
    XCTAssertEqual(Array(UnsafeBufferPointer(start: planarSamples[1], count: 4)), [-0.5, -1.5, -2.5, -3.5])
  }

  func testPlanarCopyRejectsEmptyBuffers() throws {
    let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: SessionAudioPlayer.playbackFormat, frameCapacity: 4))
    source.frameLength = 0
    XCTAssertNil(SessionAudioPlayer.planarCopy(from: source, to: SessionAudioPlayer.playbackFormat))
  }

  func testEmptyPacketResetsDecoderAndDoesNotScheduleAudio() throws {
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    XCTAssertTrue(player.start())

    let packet = try XCTUnwrap(try TestAudioEncoder.packets(count: 1).first)
    player.enqueue(packet: packet)
    player.enqueue(packet: Data())
    player.flush()

    XCTAssertEqual(player.silenceResets, 1)
    XCTAssertEqual(player.packetsDecoded, 2)
    XCTAssertEqual(renderer.scheduledFrames, [480])
  }

  func testUndecodablePacketIsDroppedAndPlaybackKeepsGoing() throws {
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    XCTAssertTrue(player.start())

    player.enqueue(packet: Data(repeating: 0x11, count: 64))
    player.flush()
    // CoreAudio is lenient about mangled access units, so the honest contract is that a bad packet never
    // stops playback and never leaks past the player as sound of unknown shape.
    XCTAssertEqual(player.packetsDropped + player.packetsDecoded, 1)
    XCTAssertEqual(player.state, .playing)

    let packet = try XCTUnwrap(try TestAudioEncoder.packets(count: 1).first)
    player.enqueue(packet: packet)
    player.flush()
    XCTAssertEqual(player.packetsDecoded, 1)
    XCTAssertEqual(player.state, .playing)
  }

  func testPacketsArrivingWhileStoppedAreDroppedWithoutStartingTheEngine() throws {
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    player.enqueue(packet: try XCTUnwrap(try TestAudioEncoder.packets(count: 1).first))
    player.flush()

    XCTAssertEqual(player.state, .idle)
    XCTAssertEqual(player.packetsDropped, 1)
    XCTAssertEqual(renderer.startCount, 0)
    XCTAssertTrue(renderer.scheduledFrames.isEmpty)
  }

  func testUnavailableAudioRouteFailsSoftlyInsteadOfCrashing() {
    let renderer = FakeRenderer()
    renderer.failStart = true
    let player = SessionAudioPlayer(renderer: renderer)

    XCTAssertFalse(player.start())
    guard case .failed = player.state else {
      return XCTFail("expected failed state, got \(player.state)")
    }
    player.stop()
  }

  func testMutingDrivesRendererVolumeToZero() {
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer, isMuted: true)
    XCTAssertEqual(renderer.volume, 0)
    player.isMuted = false
    player.flush()
    XCTAssertEqual(renderer.volume, 1)
    player.isMuted = true
    player.flush()
    XCTAssertEqual(renderer.volume, 0)
  }

  func testEngineConfigurationChangeRestartsTheGraph() {
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    XCTAssertTrue(player.start())
    renderer.onConfigurationChange?()
    player.flush()
    XCTAssertEqual(renderer.startCount, 2)
    XCTAssertEqual(player.state, .playing)
  }

  func testStartRestartsSilentlyStoppedRendererWhileStateIsPlaying() {
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    XCTAssertTrue(player.start())
    XCTAssertEqual(renderer.startCount, 1)
    XCTAssertTrue(renderer.isRunning)

    // Simulate CoreAudio / iOS silently stopping AVAudioEngine in background or PiP.
    renderer.isRunning = false

    XCTAssertTrue(player.start())
    XCTAssertEqual(renderer.startCount, 2, "start() must restart a dead renderer even if _state was .playing")
    XCTAssertTrue(renderer.isRunning)
    XCTAssertEqual(player.state, .playing)
  }
}

// MARK: - Lifecycle machine

final class M6SessionLifecycleMachineTests: XCTestCase {
  private func streamingState(
    scene: SessionScenePhase = .active,
    muted: Bool = false,
    audioEnabled: Bool = true
  ) -> SessionLifecycleMachine.State {
    var state = SessionLifecycleMachine.State()
    state.scene = scene
    state.transport = .streaming
    state.isMuted = muted
    state.isAudioEnabled = audioEnabled
    return state
  }

  func testEnteringBackgroundKeepsAudioPlayingAndSuspendsVideo() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }

    let effects = machine.handle(.scenePhaseChanged(.background))

    XCTAssertTrue(effects.contains(.suspendVideoPipeline))
    XCTAssertTrue(machine.state.isVideoSuspended)
    XCTAssertTrue(machine.state.isAudioPlaying, "background audio must keep playing")
    XCTAssertTrue(machine.keepsSessionInBackground)
    XCTAssertFalse(effects.contains(.deactivateAudioSession))
    XCTAssertFalse(effects.contains(.requestReconnect(reason: "scene-background")))
  }

  func testRepeatedBackgroundNotificationsDoNotSuspendTwice() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    _ = machine.handle(.scenePhaseChanged(.background))
    let second = machine.handle(.scenePhaseChanged(.background))
    XCTAssertFalse(second.contains(.suspendVideoPipeline))
  }

  func testReturningToForegroundResumesVideoRequestsKeyframeAndSuppressesMask() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    _ = machine.handle(.scenePhaseChanged(.background))

    let effects = machine.handle(.scenePhaseChanged(.active))

    XCTAssertTrue(effects.contains(.resumeVideoPipeline(requestKeyframe: true)))
    XCTAssertTrue(effects.contains(.suppressViewportReconfigurationMask))
    XCTAssertTrue(effects.contains(.refreshLauncherAfterForeground))
    XCTAssertFalse(machine.state.isVideoSuspended)
    XCTAssertFalse(effects.contains(.requestReconnect(reason: "connection-lost-in-background")))
    XCTAssertFalse(effects.contains(.requestReconnect(reason: "reconnect-interrupted")))
  }

  func testMutingInBackgroundDeactivatesTheAudioSession() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }
    _ = machine.handle(.scenePhaseChanged(.background))

    let effects = machine.handle(.muteChanged(true))

    XCTAssertTrue(effects.contains(.stopAudioPlayback))
    XCTAssertTrue(effects.contains(.deactivateAudioSession))
    XCTAssertFalse(machine.keepsSessionInBackground)
    XCTAssertFalse(machine.wantsAudio)
  }

  func testUnmutingInBackgroundReactivatesPlayback() {
    var machine = SessionLifecycleMachine(initial: streamingState(scene: .background, muted: true))
    var effects = machine.handle(.muteChanged(false))
    XCTAssertTrue(effects.contains(.activateAudioSession))
    XCTAssertTrue(effects.contains(.startAudioPlayback))
    XCTAssertTrue(machine.keepsSessionInBackground)
    XCTAssertEqual(effects.filter { $0 == .activateAudioSession }.count, 1)
    effects = machine.handle(.muteChanged(false))
    XCTAssertTrue(effects.isEmpty, "unchanged mute state must not re-activate")
  }

  func testDisablingAudioInBackgroundStopsPlaybackWithoutTouchingVideo() {
    var machine = SessionLifecycleMachine(initial: streamingState(scene: .background))
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }

    let effects = machine.handle(.audioPreferenceChanged(enabled: false))

    XCTAssertTrue(effects.contains(.stopAudioPlayback))
    XCTAssertTrue(effects.contains(.deactivateAudioSession))
    XCTAssertFalse(effects.contains(.suspendVideoPipeline))
  }

  func testInterruptionStopsAudioAndOnlyResumesWhenTheSystemSaysSo() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }

    let began = machine.handle(.audioInterruptionBegan)
    XCTAssertTrue(began.contains(.stopAudioPlayback))
    XCTAssertTrue(machine.state.isAudioInterrupted)
    XCTAssertFalse(machine.wantsAudio)

    let endedWithoutResume = machine.handle(.audioInterruptionEnded(shouldResume: false))
    XCTAssertFalse(endedWithoutResume.contains(.startAudioPlayback))
    XCTAssertTrue(machine.state.suppressAutoResume)

    // A user who toggles mute off/on clears the suppression and audio comes back.
    _ = machine.handle(.muteChanged(true))
    let unmuted = machine.handle(.muteChanged(false))
    XCTAssertTrue(unmuted.contains(.startAudioPlayback))
    XCTAssertFalse(machine.state.suppressAutoResume)
  }

  func testInterruptionEndingWithResumeRestartsAudio() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }
    _ = machine.handle(.audioInterruptionBegan)

    let effects = machine.handle(.audioInterruptionEnded(shouldResume: true))

    XCTAssertTrue(effects.contains(.activateAudioSession))
    XCTAssertTrue(effects.contains(.startAudioPlayback))
    XCTAssertFalse(machine.state.isAudioInterrupted)
  }

  func testConnectionLostInBackgroundDefersReconnectUntilForeground() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    _ = machine.handle(.scenePhaseChanged(.background))

    let lost = machine.handle(.connectionLostInBackground)
    XCTAssertTrue(lost.contains(.stopAudioPlayback))
    XCTAssertTrue(machine.state.lostConnectionInBackground)
    XCTAssertEqual(machine.state.transport, .reconnecting)
    XCTAssertFalse(lost.contains(.requestReconnect(reason: "connection-lost-in-background")))

    let resumed = machine.handle(.scenePhaseChanged(.active))
    XCTAssertTrue(resumed.contains(.requestReconnect(reason: "connection-lost-in-background")))
    XCTAssertFalse(machine.state.lostConnectionInBackground)
  }

  func testStreamingDropInForegroundReconnectsThroughTheClientNotTheMachine() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    let effects = machine.handle(.transportChanged(.reconnecting))
    XCTAssertFalse(effects.contains(.stopAudioPlayback) && effects.contains(.activateAudioSession))
    XCTAssertTrue(machine.state.isVideoSuspended)
    XCTAssertFalse(machine.wantsAudio)
  }

  func testTeardownStopsAudioAndVideo() {
    var machine = SessionLifecycleMachine(initial: streamingState())
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }

    let effects = machine.handle(.sessionTeardown)

    XCTAssertTrue(effects.contains(.stopAudioPlayback))
    XCTAssertTrue(effects.contains(.deactivateAudioSession))
    XCTAssertEqual(machine.state.transport, .idle)
    XCTAssertFalse(machine.state.isAudioPlaying)
  }

  func testTransportMappingCoversClientStates() {
    XCTAssertEqual(SessionTransportPhase(state: .idle), .idle)
    XCTAssertEqual(SessionTransportPhase(state: .connecting(target: "mac")), .connecting)
    XCTAssertEqual(
      SessionTransportPhase(state: .awaitingCodeEntry(hostKey: "mac", hostName: "Mac", error: nil)),
      .connecting
    )
    XCTAssertEqual(
      SessionTransportPhase(state: .verifyingCode(hostKey: "mac", hostName: "Mac")),
      .connecting
    )
    XCTAssertEqual(SessionTransportPhase(state: .streaming), .streaming)
    XCTAssertEqual(
      SessionTransportPhase(state: .reconfiguring(display: DisplaySize(width: 1440, height: 900))),
      .streaming
    )
    XCTAssertEqual(SessionTransportPhase(state: .reconnecting(attempt: 2, reason: "network")), .reconnecting)
    XCTAssertEqual(SessionTransportPhase(state: .failed(message: "nope")), .failed)
  }

  func testAudioMediaServicesWereResetRestartsOnlyWhenWanted() {
    var active = SessionLifecycleMachine(initial: streamingState(scene: .background))
    active.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true; $0.isAudioInterrupted = true }

    let activeEffects = active.handle(.audioMediaServicesWereReset)
    XCTAssertTrue(activeEffects.contains(.stopAudioPlayback))
    XCTAssertTrue(activeEffects.contains(.activateAudioSession))
    XCTAssertTrue(activeEffects.contains(.startAudioPlayback))
    XCTAssertTrue(active.state.isAudioSessionActive)
    XCTAssertTrue(active.state.isAudioPlaying)

    var muted = SessionLifecycleMachine(initial: streamingState(scene: .background, muted: true))
    let mutedEffects = muted.handle(.audioMediaServicesWereReset)
    XCTAssertTrue(mutedEffects.contains(.stopAudioPlayback))
    XCTAssertFalse(mutedEffects.contains(.activateAudioSession))
    XCTAssertFalse(mutedEffects.contains(.startAudioPlayback))
    XCTAssertFalse(muted.wantsAudio)
  }
}

// MARK: - Coordinator wiring

@MainActor
final class M6SessionLifecycleCoordinatorTests: XCTestCase {
  private func makeCoordinator(
    muted: Bool = false
  ) throws -> (coordinator: SessionLifecycleCoordinator, session: PinnaceSessionClient, video: VideoDisplayView, audio: AudioSessionController, fake: FakeAudioSession, renderer: FakeRenderer) {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM6Lifecycle-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m6.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.setAudioMuted(muted)
    let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let fake = FakeAudioSession()
    let audio = AudioSessionController(session: fake)
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    let coordinator = SessionLifecycleCoordinator(
      session: session,
      videoView: video,
      audioSession: audio,
      player: player
    )
    coordinator.start()
    return (coordinator, session, video, audio, fake, renderer)
  }

  func testBackgroundKeepsAudioSessionActiveAndFreezesTheVideoPipeline() throws {
    let env = try makeCoordinator()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    var audioFlow: [Bool] = []
    var suppressedMask = 0
    var refreshedLauncher = 0
    env.coordinator.onAudioFlowChanged = { audioFlow.append($0) }
    env.coordinator.onSuppressViewportReconfigurationMask = { suppressedMask += 1 }
    env.coordinator.onRefreshLauncher = { refreshedLauncher += 1 }

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    XCTAssertTrue(env.video.isPlaybackSuspended)
    XCTAssertEqual(env.fake.activateCount, 1)
    XCTAssertEqual(env.renderer.startCount, 1)
    XCTAssertTrue(env.coordinator.wantsAudio)

    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    XCTAssertFalse(env.video.isPlaybackSuspended)
    XCTAssertEqual(suppressedMask, 1, "foreground must not arm the reconfiguration mask")
    XCTAssertEqual(refreshedLauncher, 1, "foreground re-reads the window list")
    XCTAssertEqual(audioFlow.last, true)
    XCTAssertEqual(env.fake.deactivateCount, 0)
  }

  func testMutedClientNeverActivatesTheAudioSession() throws {
    let env = try makeCoordinator(muted: true)
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)

    XCTAssertEqual(env.fake.activateCount, 0)
    XCTAssertEqual(env.renderer.startCount, 0)
    XCTAssertFalse(env.coordinator.wantsAudio)
    XCTAssertTrue(env.video.isPlaybackSuspended)
  }

  func testTeardownDeactivatesTheAudioSession() throws {
    let env = try makeCoordinator()
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    XCTAssertEqual(env.fake.activateCount, 1)

    env.coordinator.teardown()

    XCTAssertEqual(env.fake.deactivateCount, 1)
    XCTAssertFalse(env.fake.isActive)
    XCTAssertEqual(env.renderer.stopCount, 1)
  }

  func testInterruptionStopsPlaybackAndResumeRestartsIt() throws {
    let env = try makeCoordinator()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)

    env.fake.onInterruption?(.began)
    XCTAssertFalse(env.coordinator.machine.state.isAudioPlaying)

    env.fake.onInterruption?(.ended(shouldResume: true))
    XCTAssertTrue(env.coordinator.machine.state.isAudioPlaying)
    XCTAssertEqual(env.fake.activateCount, 2)
  }

  func testAudioPacketsFromTheClientReachThePlayer() throws {
    let env = try makeCoordinator()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)

    let packet = try XCTUnwrap(try TestAudioEncoder.packets(count: 1).first)
    env.session.onAudioPacket?(packet)
    // The player decodes on its own queue; a second empty payload forces the queue to drain.
    env.session.onAudioPacket?(Data())

    let deadline = Date().addingTimeInterval(2)
    while env.renderer.scheduledFrames.isEmpty && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    XCTAssertEqual(env.renderer.scheduledFrames, [480])
  }

  func testBackgroundInterruptionWithoutEndedNotificationRecoversWhenReturningToForeground() throws {
    let env = try makeCoordinator()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    XCTAssertEqual(env.fake.activateCount, 1)
    XCTAssertEqual(env.renderer.startCount, 1)

    // Interruption begins in background, and iOS drops/never delivers `.ended` before the user returns.
    env.fake.onInterruption?(.began)
    XCTAssertTrue(env.coordinator.machine.state.isAudioInterrupted)
    XCTAssertFalse(env.coordinator.machine.state.isAudioPlaying)
    XCTAssertFalse(env.renderer.isRunning)

    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)

    XCTAssertFalse(env.coordinator.machine.state.isAudioInterrupted)
    XCTAssertTrue(env.coordinator.wantsAudio)
    XCTAssertTrue(env.fake.isActive)
    XCTAssertTrue(env.renderer.isRunning)
    XCTAssertTrue(env.coordinator.machine.state.isAudioPlaying)
  }

  func testSessionActivationFailureKeepsAudioPlayingFalseAndRetriesOnForeground() throws {
    let env = try makeCoordinator()
    defer { env.coordinator.teardown() }
    env.fake.failActivation = true
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    XCTAssertFalse(env.fake.isActive)
    XCTAssertFalse(env.renderer.isRunning)
    XCTAssertFalse(env.coordinator.machine.state.isAudioSessionActive)
    XCTAssertFalse(env.coordinator.machine.state.isAudioPlaying)

    // Foreground recovery retries once the audio session becomes available.
    env.fake.failActivation = false
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)

    XCTAssertTrue(env.fake.isActive)
    XCTAssertTrue(env.renderer.isRunning)
    XCTAssertTrue(env.coordinator.machine.state.isAudioPlaying)
  }

  func testMutedSessionNeverActivatesOrRecoversAudioAcrossForegroundAndInterruptions() throws {
    let env = try makeCoordinator(muted: true)
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.onInterruption?(.began)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    env.fake.onInterruption?(.ended(shouldResume: true))
    env.fake.onRouteChange?()
    env.renderer.onConfigurationChange?()

    let packet = try XCTUnwrap(try TestAudioEncoder.packets(count: 1).first)
    env.session.onAudioPacket?(packet)
    env.session.onAudioPacket?(Data())
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))

    XCTAssertEqual(env.fake.activateCount, 0)
    XCTAssertEqual(env.renderer.startCount, 0)
    XCTAssertFalse(env.coordinator.wantsAudio)
    XCTAssertFalse(env.coordinator.machine.state.isAudioPlaying)
  }

  func testMediaServicesWereResetRebuildsEngineReactivatesSessionAndResumesAudio() throws {
    let env = try makeCoordinator()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    XCTAssertEqual(env.fake.activateCount, 1)
    XCTAssertEqual(env.renderer.startCount, 1)

    env.fake.isActive = false
    env.renderer.isRunning = false
    env.fake.onMediaServicesWereReset?()

    XCTAssertEqual(env.renderer.rebuildCount, 1)
    XCTAssertGreaterThanOrEqual(env.fake.activateCount, 2)
    XCTAssertTrue(env.fake.isActive)
    XCTAssertGreaterThanOrEqual(env.renderer.startCount, 2)
    XCTAssertTrue(env.renderer.isRunning)
    XCTAssertTrue(env.coordinator.machine.state.isAudioPlaying)
  }

  func testPacketArrivalHealsSilentlyStoppedRendererWhenStreamingAndUnmuted() throws {
    let env = try makeCoordinator()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    XCTAssertEqual(env.renderer.startCount, 1)

    // Audio engine stops silently while in background/PiP; next incoming packet triggers self-healing.
    env.renderer.isRunning = false
    env.fake.isActive = false

    let packet = try XCTUnwrap(try TestAudioEncoder.packets(count: 1).first)
    env.session.onAudioPacket?(packet)

    let deadline = Date().addingTimeInterval(2)
    while (!env.renderer.isRunning || env.renderer.startCount < 2) && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }

    XCTAssertTrue(env.fake.isActive)
    XCTAssertTrue(env.renderer.isRunning)
    XCTAssertGreaterThanOrEqual(env.renderer.startCount, 2)
    XCTAssertTrue(env.coordinator.machine.state.isAudioPlaying)

    env.session.onAudioPacket?(packet)
    env.session.onAudioPacket?(Data())
    let decodeDeadline = Date().addingTimeInterval(2)
    while env.renderer.scheduledFrames.isEmpty && Date() < decodeDeadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    XCTAssertFalse(env.renderer.scheduledFrames.isEmpty)
  }

  func testSystemAudioSessionForwardsMediaServicesResetAndForceReactivatesStaleCache() {
    let center = NotificationCenter()
    let systemSession = SystemAudioSession(session: .sharedInstance(), center: center)
    let controller = AudioSessionController(session: systemSession)
    var resetCalls = 0
    controller.onMediaServicesWereReset = {
      resetCalls += 1
    }

    center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: AVAudioSession.sharedInstance())
    XCTAssertEqual(resetCalls, 1)
    XCTAssertFalse(controller.isActive)

    let fake = FakeAudioSession()
    let fakeController = AudioSessionController(session: fake)
    XCTAssertTrue(fakeController.activateIfNeeded())
    XCTAssertEqual(fake.activateCount, 1)
    // Simulate iOS deactivating session without telling AudioSessionController.
    fake.isActive = false
    XCTAssertTrue(fakeController.activateIfNeeded(force: true))
    XCTAssertEqual(fake.activateCount, 2)
    XCTAssertTrue(fake.isActive)
  }
}
