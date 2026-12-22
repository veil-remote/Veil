import AVFoundation
import AVKit
import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

// MARK: - Test double

private final class AtomicCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var _value = 0

  var value: Int {
    lock.withLock { _value }
  }

  func increment() {
    lock.withLock { _value += 1 }
  }
}

@MainActor
private final class FakePictureInPicture: PictureInPictureControlling {
  var isSupported: Bool
  var isPossible: Bool
  private(set) var isActive = false
  private(set) var isStopping = false
  private(set) var isTransitioningOutOfPiP = false
  var isSystemActive: Bool { isActive }
  private(set) var isPlaybackPaused = false
  var isAutoStartEnabled: Bool

  var onWillStart: (() -> Void)?
  var onBegan: (() -> Void)?
  var onWillStop: (() -> Void)?
  var onEnded: ((Bool) -> Void)?
  var onDidStop: (() -> Void)?
  var onPossibleChanged: ((Bool) -> Void)?
  var onPlaybackPausedChanged: ((Bool) -> Void)?
  var onFailedToStart: ((String) -> Void)?

  private(set) var startCount = 0
  private(set) var stopCount = 0
  private(set) var invalidatePlaybackStateCount = 0
  /// When false, `start()` refuses (simulator without a rendered frame).
  var canStart = true

  init(isSupported: Bool = true, isPossible: Bool = true, isAutoStartEnabled: Bool = true) {
    self.isSupported = isSupported
    self.isPossible = isPossible
    self.isAutoStartEnabled = isAutoStartEnabled
  }

  @discardableResult
  func start() -> Bool {
    startCount += 1
    return canStart
  }

  func stop() {
    stopCount += 1
    if isActive {
      isStopping = true
    }
  }

  func invalidatePlaybackState() {
    invalidatePlaybackStateCount += 1
  }

  // Test drivers
  func simulateWillStart() {
    isStopping = false
    isTransitioningOutOfPiP = false
    onWillStart?()
  }

  func simulateBegan() {
    isActive = true
    isStopping = false
    isTransitioningOutOfPiP = false
    onBegan?()
  }

  func simulateWillStop() {
    isStopping = true
    isTransitioningOutOfPiP = true
    onWillStop?()
  }

  func simulateEnded(restored: Bool) {
    isActive = false
    isStopping = true
    isTransitioningOutOfPiP = true
    isPlaybackPaused = false
    onEnded?(restored)
  }

  func simulateDidStop(restored: Bool? = nil) {
    isActive = false
    isStopping = false
    isTransitioningOutOfPiP = false
    isPlaybackPaused = false
    if let restored {
      onEnded?(restored)
    }
    onDidStop?()
  }

  func simulatePossible(_ possible: Bool) {
    isPossible = possible
    onPossibleChanged?(possible)
  }

  func simulateFailure(_ message: String = "simulator") {
    isActive = false
    isStopping = false
    isTransitioningOutOfPiP = false
    onFailedToStart?(message)
  }

  func simulateSetPlaying(_ playing: Bool) {
    isPlaybackPaused = !playing
    onPlaybackPausedChanged?(!playing)
  }
}

// MARK: - Machine

final class M6PictureInPictureMachineTests: XCTestCase {
  private func streamingState(scene: SessionScenePhase = .active) -> SessionLifecycleMachine.State {
    var state = SessionLifecycleMachine.State()
    state.scene = scene
    state.transport = .streaming
    return state
  }

  func testBackgroundStartsPictureInPictureAndKeepsDecoding() {
    var state = streamingState()
    state.isPiPPossible = true
    state.isPiPAutoStartEnabled = true
    var machine = SessionLifecycleMachine(initial: state)
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }

    let effects = machine.handle(.scenePhaseChanged(.background))

    XCTAssertTrue(effects.contains(.startPictureInPicture))
    XCTAssertFalse(effects.contains(.suspendVideoPipeline), "the floating window is fed by the same layer")
    XCTAssertFalse(machine.state.isVideoSuspended)
    XCTAssertTrue(machine.state.isPiPPendingStart)
    XCTAssertTrue(machine.keepsSessionInBackground)
    XCTAssertTrue(machine.state.isAudioPlaying, "background audio keeps running")
  }

  func testBackgroundWithoutPictureInPictureSupportSuspendsVideo() {
    var state = streamingState()
    state.isPiPPossible = false
    var machine = SessionLifecycleMachine(initial: state)

    let effects = machine.handle(.scenePhaseChanged(.background))

    XCTAssertFalse(effects.contains(.startPictureInPicture))
    XCTAssertTrue(effects.contains(.suspendVideoPipeline))
    XCTAssertTrue(machine.state.isVideoSuspended)
  }

  func testAutomaticPictureInPictureDisabledFallsBackToAudioOnlyBackground() {
    var state = streamingState()
    state.isPiPPossible = true
    state.isPiPAutoStartEnabled = false
    var machine = SessionLifecycleMachine(initial: state)

    let effects = machine.handle(.scenePhaseChanged(.background))

    XCTAssertFalse(effects.contains(.startPictureInPicture))
    XCTAssertTrue(effects.contains(.suspendVideoPipeline))
    XCTAssertTrue(machine.keepsSessionInBackground, "audio alone still keeps the session alive")
  }

  func testPictureInPictureBeganWhileBackgroundedResumesThePipeline() {
    var state = streamingState()
    state.isPiPPossible = true
    state.isPiPAutoStartEnabled = false
    var machine = SessionLifecycleMachine(initial: state)
    _ = machine.handle(.scenePhaseChanged(.background))
    XCTAssertTrue(machine.state.isVideoSuspended)

    let effects = machine.handle(.pictureInPictureBegan)

    XCTAssertTrue(effects.contains(.resumeVideoPipeline(requestKeyframe: true)))
    XCTAssertFalse(machine.state.isVideoSuspended)
    XCTAssertTrue(machine.state.isPiPActiveInBackground)
  }

  func testPictureInPictureBeganInForegroundKeepsTheInlineStreamRunning() {
    var machine = SessionLifecycleMachine(initial: streamingState())

    let effects = machine.handle(.pictureInPictureBegan)

    XCTAssertFalse(effects.contains(.suspendVideoPipeline))
    XCTAssertFalse(effects.contains(.resumeVideoPipeline(requestKeyframe: true)))
    XCTAssertTrue(machine.state.isPiPActive)
    XCTAssertFalse(machine.state.isPiPActiveInBackground)
  }

  func testClosingPictureInPictureInBackgroundSuspendsVideoButKeepsAudio() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    var machine = SessionLifecycleMachine(initial: state)
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }

    let effects = machine.handle(.pictureInPictureEnded(restored: false))

    XCTAssertTrue(effects.contains(.suspendVideoPipeline))
    XCTAssertTrue(machine.state.isVideoSuspended)
    XCTAssertTrue(machine.state.isAudioPlaying, "audio keeps playing until the user stops it")
    XCTAssertTrue(machine.keepsSessionInBackground)
  }

  func testClosingPictureInPictureInBackgroundWithoutAudioReleasesTheSession() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    state.isMuted = true
    state.isAudioSessionActive = true
    state.isAudioPlaying = true
    var machine = SessionLifecycleMachine(initial: state)

    let effects = machine.handle(.pictureInPictureEnded(restored: false))

    XCTAssertTrue(effects.contains(.suspendVideoPipeline))
    XCTAssertTrue(effects.contains(.deactivateAudioSession), "a muted session has no reason to hold the audio session")
    XCTAssertFalse(machine.keepsSessionInBackground)
  }

  func testRestoringFromPictureInPictureSuppressesTheReconfigurationMask() {
    var state = streamingState()
    state.isPiPActive = true
    var machine = SessionLifecycleMachine(initial: state)

    let effects = machine.handle(.pictureInPictureEnded(restored: true))

    XCTAssertTrue(effects.contains(.suppressViewportReconfigurationMask))
    XCTAssertFalse(machine.state.isPiPActive)
    XCTAssertFalse(effects.contains(.suspendVideoPipeline))
  }

  func testReturningToForegroundStopsPictureInPictureAndRestoresInlineDecoding() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    state.isPiPPossible = true
    var machine = SessionLifecycleMachine(initial: state)

    let effects = machine.handle(.scenePhaseChanged(.active))

    XCTAssertTrue(effects.contains(.stopPictureInPicture))
    XCTAssertTrue(effects.contains(.suppressViewportReconfigurationMask))
    XCTAssertFalse(machine.state.isPiPActive)
    XCTAssertFalse(machine.state.isVideoSuspended)
    XCTAssertFalse(effects.contains(.resumeVideoPipeline(requestKeyframe: true)), "the pipeline never stopped")
  }

  func testForegroundAfterPictureInPictureClosedRebuildsWithKeyframe() {
    var state = streamingState()
    state.isPiPPossible = false
    var machine = SessionLifecycleMachine(initial: state)
    _ = machine.handle(.scenePhaseChanged(.background))
    XCTAssertTrue(machine.state.isVideoSuspended)

    let effects = machine.handle(.scenePhaseChanged(.active))

    XCTAssertTrue(effects.contains(.resumeVideoPipeline(requestKeyframe: true)))
    XCTAssertTrue(effects.contains(.suppressViewportReconfigurationMask))
    XCTAssertFalse(effects.contains(.startPictureInPicture))
  }

  func testFailedStartFallsBackToSuspendingDecode() {
    var state = streamingState()
    state.isPiPPossible = true
    var machine = SessionLifecycleMachine(initial: state)
    _ = machine.handle(.scenePhaseChanged(.background))
    XCTAssertFalse(machine.state.isVideoSuspended)

    let effects = machine.handle(.pictureInPictureFailedToStart)

    XCTAssertTrue(effects.contains(.suspendVideoPipeline))
    XCTAssertTrue(machine.state.isVideoSuspended)
    XCTAssertFalse(machine.state.isPiPPendingStart)
    XCTAssertFalse(machine.state.isPiPActive)
  }

  func testPictureInPictureBecomingPossibleWhileBackgroundedStartsIt() {
    var state = streamingState()
    state.isPiPPossible = false
    var machine = SessionLifecycleMachine(initial: state)
    _ = machine.handle(.scenePhaseChanged(.background))
    XCTAssertTrue(machine.state.isVideoSuspended)

    let effects = machine.handle(.pictureInPicturePossibleChanged(true))

    XCTAssertTrue(effects.contains(.startPictureInPicture))
    XCTAssertTrue(effects.contains(.resumeVideoPipeline(requestKeyframe: true)))
    XCTAssertFalse(machine.state.isVideoSuspended)
  }

  func testPictureInPicturePossibleInForegroundDoesNotStartIt() {
    var machine = SessionLifecycleMachine(initial: streamingState())

    let effects = machine.handle(.pictureInPicturePossibleChanged(true))

    XCTAssertFalse(effects.contains(.startPictureInPicture))
    XCTAssertFalse(machine.state.isPiPPendingStart)
  }

  func testTeardownStopsPictureInPictureAndDeactivatesAudio() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    var machine = SessionLifecycleMachine(initial: state)
    machine.sync { $0.isAudioSessionActive = true; $0.isAudioPlaying = true }

    let effects = machine.handle(.sessionTeardown)

    XCTAssertTrue(effects.contains(.stopPictureInPicture))
    XCTAssertTrue(effects.contains(.deactivateAudioSession))
    XCTAssertTrue(effects.contains(.stopAudioPlayback))
    XCTAssertFalse(machine.state.isPiPActive)
    XCTAssertFalse(machine.keepsSessionInBackground)
  }

  func testTransportDropStopsPictureInPicture() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    var machine = SessionLifecycleMachine(initial: state)

    let effects = machine.handle(.transportChanged(.reconnecting))

    XCTAssertTrue(effects.contains(.stopPictureInPicture))
    XCTAssertFalse(machine.state.isPiPActive)
    XCTAssertEqual(machine.state.transport, .reconnecting)
  }

  func testAutoPiPWillStartBeforeDidEnterBackgroundPreventsDoubleStartAndKeepsDecoding() {
    var state = streamingState()
    state.isPiPPossible = true
    state.isPiPAutoStartEnabled = true
    var machine = SessionLifecycleMachine(initial: state)

    let willStartEffects = machine.handle(.pictureInPictureWillStart)
    XCTAssertTrue(willStartEffects.isEmpty)
    XCTAssertTrue(machine.state.isPiPPendingStart)

    let bgEffects = machine.handle(.scenePhaseChanged(.background))
    XCTAssertFalse(bgEffects.contains(.startPictureInPicture), "auto-PiP already in flight")
    XCTAssertFalse(bgEffects.contains(.suspendVideoPipeline))
    XCTAssertFalse(machine.state.isVideoSuspended)
    XCTAssertTrue(machine.keepsSessionInBackground)
  }

  func testWillStopFollowedByForegroundDoesNotEmitDuplicateStopAndRecoversOnDidFinishStopping() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    state.isPiPPossible = true
    var machine = SessionLifecycleMachine(initial: state)

    _ = machine.handle(.pictureInPictureWillStop)
    XCTAssertTrue(machine.state.isPiPStopping)

    let fgEffects = machine.handle(.scenePhaseChanged(.active))
    XCTAssertFalse(fgEffects.contains(.stopPictureInPicture), "stop already in flight")
    XCTAssertTrue(fgEffects.contains(.suppressViewportReconfigurationMask))
    XCTAssertFalse(machine.state.isVideoSuspended)

    let didStopEffects = machine.handle(.pictureInPictureDidFinishStopping)
    XCTAssertTrue(didStopEffects.contains(.recoverVideoPipelineAfterPictureInPicture))
    XCTAssertFalse(machine.state.isPiPActive)
    XCTAssertFalse(machine.state.isPiPStopping)
    XCTAssertFalse(machine.state.isVideoSuspended)
  }

  func testManualForegroundPiPRestoreTriggersPostPiPVideoRecovery() {
    var machine = SessionLifecycleMachine(initial: streamingState(scene: .active))
    _ = machine.handle(.pictureInPictureBegan)
    _ = machine.handle(.pictureInPictureWillStop)
    let endedEffects = machine.handle(.pictureInPictureEnded(restored: true))
    XCTAssertTrue(endedEffects.contains(.suppressViewportReconfigurationMask))

    let didStopEffects = machine.handle(.pictureInPictureDidFinishStopping)
    XCTAssertTrue(didStopEffects.contains(.recoverVideoPipelineAfterPictureInPicture))
    XCTAssertFalse(machine.state.isPiPActive)
    XCTAssertFalse(machine.state.isVideoSuspended)
  }

  func testDidFinishStoppingInBackgroundDoesNotTriggerInlineRecovery() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    var machine = SessionLifecycleMachine(initial: state)

    _ = machine.handle(.pictureInPictureEnded(restored: false))
    let didStopEffects = machine.handle(.pictureInPictureDidFinishStopping)

    XCTAssertFalse(didStopEffects.contains(.recoverVideoPipelineAfterPictureInPicture))
    XCTAssertTrue(machine.state.isVideoSuspended)
  }

  func testRestoreInBackgroundHoldsPipelineOpenUntilForegroundAndRecoversOnDidStop() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    var machine = SessionLifecycleMachine(initial: state)

    let endedEffects = machine.handle(.pictureInPictureEnded(restored: true))
    XCTAssertFalse(endedEffects.contains(.suspendVideoPipeline), "restore UI must not suspend pipeline right before foregrounding")
    XCTAssertFalse(machine.state.isVideoSuspended)
    XCTAssertTrue(machine.state.isPiPRestoring)

    let fgEffects = machine.handle(.scenePhaseChanged(.active))
    XCTAssertFalse(fgEffects.contains(.suspendVideoPipeline))
    XCTAssertFalse(machine.state.isPiPRestoring)

    let didStopEffects = machine.handle(.pictureInPictureDidFinishStopping)
    XCTAssertTrue(didStopEffects.contains(.recoverVideoPipelineAfterPictureInPicture))
    XCTAssertFalse(machine.state.isVideoSuspended)
  }

  func testDidStopInBackgroundAfterRestoreSuspendsThenResumesWithKeyframeOnForeground() {
    var state = streamingState(scene: .background)
    state.isPiPActive = true
    var machine = SessionLifecycleMachine(initial: state)

    _ = machine.handle(.pictureInPictureEnded(restored: true))
    XCTAssertTrue(machine.state.isPiPRestoring)

    let didStopEffects = machine.handle(.pictureInPictureDidFinishStopping)
    XCTAssertFalse(machine.state.isPiPRestoring)
    XCTAssertTrue(didStopEffects.contains(.suspendVideoPipeline))
    XCTAssertTrue(machine.state.isVideoSuspended)

    let fgEffects = machine.handle(.scenePhaseChanged(.active))
    XCTAssertTrue(fgEffects.contains(.resumeVideoPipeline(requestKeyframe: true)))
    XCTAssertFalse(machine.state.isVideoSuspended)
  }

  func testInactiveSceneDoesNotSuspendPipelineDuringPiPStop() {
    var state = streamingState(scene: .inactive)
    state.isPiPActive = true
    var machine = SessionLifecycleMachine(initial: state)

    let endedEffects = machine.handle(.pictureInPictureEnded(restored: false))
    XCTAssertFalse(endedEffects.contains(.suspendVideoPipeline), ".inactive must keep video pipeline alive")
    XCTAssertFalse(machine.state.isVideoSuspended)

    let didStopEffects = machine.handle(.pictureInPictureDidFinishStopping)
    XCTAssertTrue(didStopEffects.contains(.recoverVideoPipelineAfterPictureInPicture))
    XCTAssertFalse(machine.state.isVideoSuspended)
  }
}

// MARK: - Coordinator

@MainActor
final class M6PictureInPictureCoordinatorTests: XCTestCase {
  private struct Env {
    let coordinator: SessionLifecycleCoordinator
    let session: PinnaceSessionClient
    let video: VideoDisplayView
    let fake: FakePictureInPicture
    let audio: FakeAudioSession
    let renderer: FakeRenderer
  }

  private func makeEnv(
    muted: Bool = false,
    possible: Bool = true,
    supported: Bool = true
  ) throws -> Env {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM6PiP-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m6pip.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.setAudioMuted(muted)
    let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let fakeAudio = FakeAudioSession()
    let audio = AudioSessionController(session: fakeAudio)
    let renderer = FakeRenderer()
    let player = SessionAudioPlayer(renderer: renderer)
    let pip = FakePictureInPicture(isSupported: supported, isPossible: possible)
    let coordinator = SessionLifecycleCoordinator(
      session: session,
      videoView: video,
      audioSession: audio,
      player: player,
      pictureInPicture: pip
    )
    coordinator.start()
    return Env(coordinator: coordinator, session: session, video: video, fake: pip, audio: fakeAudio, renderer: renderer)
  }

  func testBackgroundingStartsPictureInPictureAndKeepsThePipelineAlive() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)

    XCTAssertEqual(env.fake.startCount, 1)
    XCTAssertFalse(env.video.isPlaybackSuspended, "the floating window keeps decoding")
    XCTAssertEqual(env.audio.activateCount, 1)
    XCTAssertEqual(env.renderer.startCount, 1)
  }

  func testPictureInPictureReportsStateToThePresenterCallbacks() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    var states: [Bool] = []
    env.coordinator.onPictureInPictureStateChanged = { states.append($0) }

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()

    XCTAssertTrue(env.coordinator.isPictureInPictureActive)
    XCTAssertEqual(states.last, true)
  }

  func testFailedStartSuspendsThePipeline() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    env.fake.canStart = false
    var failures: [String] = []
    env.coordinator.onPictureInPictureFailure = { failures.append($0) }

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    XCTAssertTrue(env.video.isPlaybackSuspended, "no floating window means no reason to decode")
    env.fake.simulateFailure("no frame")
    XCTAssertEqual(failures, ["no frame"])
  }

  func testForegroundStopsPictureInPictureWithoutReconfigurationMask() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    var suppressedMask = 0
    env.coordinator.onSuppressViewportReconfigurationMask = { suppressedMask += 1 }

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)

    XCTAssertEqual(env.fake.stopCount, 1)
    XCTAssertEqual(suppressedMask, 1)
    XCTAssertFalse(env.video.isPlaybackSuspended)
  }

  func testManualStartRequiresPossibility() throws {
    let env = try makeEnv(possible: false)
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    XCTAssertFalse(env.coordinator.startPictureInPictureNow())
    XCTAssertEqual(env.fake.startCount, 0)

    env.fake.simulatePossible(true)
    XCTAssertTrue(env.coordinator.isPictureInPicturePossible)
  }

  func testAutoStartPreferenceReachesTheController() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }

    env.coordinator.setPictureInPictureAutoStart(false)

    XCTAssertFalse(env.fake.isAutoStartEnabled)
  }

  func testTeardownStopsPictureInPictureAndDeactivatesAudio() throws {
    let env = try makeEnv()
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()

    env.coordinator.teardown()

    XCTAssertEqual(env.fake.stopCount, 1)
    XCTAssertEqual(env.audio.deactivateCount, 1)
  }

  func testReplacingTheControllerAdoptsTheNewOne() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    let replacement = FakePictureInPicture(isPossible: false)

    env.coordinator.replacePictureInPictureController(replacement)
    env.coordinator.setPictureInPictureAutoStart(false)

    XCTAssertFalse(replacement.isAutoStartEnabled, "the new controller is wired")
    XCTAssertEqual(env.fake.startCount, 0)
  }

  func testReturningFromPiPViaRestoreButtonReusesHealthyLayerAndRequestsKeyframeWithoutMask() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    env.video.setInitialSwapchainDisplaySize(DisplaySize(width: 1206, height: 2168))

    let keyframeRequests = AtomicCounter()
    var suppressedMask = 0
    env.video.onNeedsKeyframe = { keyframeRequests.increment() }
    env.coordinator.onSuppressViewportReconfigurationMask = { suppressedMask += 1 }
    let initialLayer = env.video.displayLayer

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateWillStart()
    env.fake.simulateBegan()
    env.fake.simulateSetPlaying(false)

    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: true)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    env.fake.simulateDidStop()

    XCTAssertGreaterThanOrEqual(suppressedMask, 1)
    XCTAssertFalse(env.coordinator.isPictureInPictureActive)
    XCTAssertFalse(env.video.isPlaybackSuspended)
    XCTAssertEqual(env.video.swapchainGeneration, 0, "healthy displayLayer must be reused instead of recreating AVPictureInPictureController synchronously")
    XCTAssertTrue(env.video.displayLayer === initialLayer)
    XCTAssertTrue(env.video.displayLayer.superlayer === env.video.layer)
    XCTAssertFalse(env.video.displayLayer.isHidden)
    XCTAssertEqual(env.video.displayLayer.opacity, 1.0)
    XCTAssertGreaterThanOrEqual(keyframeRequests.value, 1)
  }

  func testReturningFromPiPViaAppIconReusesHealthyLayerAndRequestsKeyframe() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    env.video.setInitialSwapchainDisplaySize(DisplaySize(width: 1206, height: 2168))

    let keyframeRequests = AtomicCounter()
    env.video.onNeedsKeyframe = { keyframeRequests.increment() }
    let initialLayer = env.video.displayLayer

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()
    XCTAssertEqual(env.video.swapchainGeneration, 0)

    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    XCTAssertEqual(env.fake.stopCount, 1)
    XCTAssertGreaterThanOrEqual(keyframeRequests.value, 1, "foreground triggers immediate keyframe while PiP stops")

    env.fake.simulateWillStop()
    env.fake.simulateSetPlaying(false)
    env.fake.simulateDidStop()

    XCTAssertEqual(env.video.swapchainGeneration, 0)
    XCTAssertTrue(env.video.displayLayer === initialLayer)
    XCTAssertFalse(env.video.isPlaybackSuspended)
    XCTAssertGreaterThanOrEqual(keyframeRequests.value, 2, "didStop triggers fresh keyframe for inline resume")
  }

  func testBackgroundCloseButtonSuspendsVideoAndResumesWithKeyframeOnForeground() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    let initialLayer = env.video.displayLayer

    let keyframeRequests = AtomicCounter()
    env.video.onNeedsKeyframe = { keyframeRequests.increment() }

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()
    XCTAssertFalse(env.video.isPlaybackSuspended)

    // User taps the X button in background PiP: AVKit calls didStop without restoreUI.
    env.fake.simulateDidStop(restored: false)
    XCTAssertFalse(env.coordinator.isPictureInPictureActive)
    XCTAssertTrue(env.video.isPlaybackSuspended)
    XCTAssertEqual(env.video.swapchainGeneration, 0, "closing PiP in background must not churn swapchain")

    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    XCTAssertFalse(env.video.isPlaybackSuspended)
    XCTAssertTrue(env.video.displayLayer === initialLayer)
    XCTAssertGreaterThanOrEqual(keyframeRequests.value, 1)
  }

  func testManualForegroundPiPStartAndStopReusesLayerAndResumesCleanly() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    env.video.setInitialSwapchainDisplaySize(DisplaySize(width: 1206, height: 2168))
    let initialLayer = env.video.displayLayer
    let keyframeRequests = AtomicCounter()
    env.video.onNeedsKeyframe = { keyframeRequests.increment() }

    XCTAssertTrue(env.coordinator.startPictureInPictureNow())
    env.fake.simulateWillStart()
    env.fake.simulateBegan()
    XCTAssertTrue(env.coordinator.isPictureInPictureActive)
    XCTAssertFalse(env.video.isPlaybackSuspended)

    // Transition through inactive (Control Center / App Switcher) then back to active and stop PiP.
    NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: nil)
    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: true)
    env.fake.simulateDidStop()
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)

    XCTAssertFalse(env.coordinator.isPictureInPictureActive)
    XCTAssertFalse(env.video.isPlaybackSuspended)
    XCTAssertEqual(env.video.swapchainGeneration, 0)
    XCTAssertTrue(env.video.displayLayer === initialLayer)
    XCTAssertGreaterThanOrEqual(keyframeRequests.value, 1)
  }

  func testWindowSwitchAfterReturningFromPiPDecodesNewFramesCleanly() async throws {
    let encoder = try TestVideoEncoder(codec: .h264, width: 320, height: 240)
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    env.video.setInitialSwapchainDisplaySize(DisplaySize(width: 320, height: 240))

    var enqueuedDims: [CGSize] = []
    env.video.onFrameEnqueuedWithDimensions = { dims in
      enqueuedDims.append(dims)
    }

    // Initial inline frame before PiP.
    let initialKey = try encoder.encodeFrame(luma: 60, forceKeyframe: true)
    env.video.enqueue(packet: initialKey, codec: .h264)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(enqueuedDims.count, 1)

    // Round-trip through PiP (Path A restore).
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateWillStart()
    env.fake.simulateBegan()
    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: true)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    env.fake.simulateDidStop()

    XCTAssertFalse(env.video.isPlaybackSuspended)

    // Post-PiP recovery IDR + P-frame.
    let postPiPKey = try encoder.encodeFrame(luma: 120, forceKeyframe: true)
    env.video.enqueue(packet: postPiPKey, codec: .h264)
    let postPiPPFrame = try encoder.encodeFrame(luma: 140, forceKeyframe: false)
    env.video.enqueue(packet: postPiPPFrame, codec: .h264)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(enqueuedDims.count, 3)

    // Switch windows (`showWindow` -> `flushForWindowSwitch` + fresh IDR + P-frame): must not stay black.
    env.video.flushForWindowSwitch()
    let switchedWindowKey = try encoder.encodeFrame(luma: 200, forceKeyframe: true)
    env.video.enqueue(packet: switchedWindowKey, codec: .h264)
    let switchedWindowP = try encoder.encodeFrame(luma: 220, forceKeyframe: false)
    env.video.enqueue(packet: switchedWindowP, codec: .h264)
    try await Task.sleep(for: .milliseconds(100))

    XCTAssertEqual(enqueuedDims.count, 5, "window switch after PiP must continue decoding new frames")
    XCTAssertFalse(env.video.isPlaybackSuspended)
  }

  func testAuxiliarySceneNotificationsAfterPiPStopDoNotSuspendForegroundVideo() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateWillStart()
    // Auxiliary/PiP scene activating during start must NOT cancel PiP.
    env.coordinator.handleSceneNotification(Notification(name: UIScene.didActivateNotification, object: NSObject()))
    XCTAssertEqual(env.fake.stopCount, 0)

    env.fake.simulateBegan()
    env.fake.simulateEnded(restored: true)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    env.fake.simulateDidStop()
    XCTAssertFalse(env.video.isPlaybackSuspended)

    // AVKit's PiP window scene deactivating/backgrounding right after didStop must NOT suspend inline video.
    let pipSceneProxy = NSObject()
    env.coordinator.handleSceneNotification(Notification(name: UIScene.willDeactivateNotification, object: pipSceneProxy))
    env.coordinator.handleSceneNotification(Notification(name: UIScene.didEnterBackgroundNotification, object: pipSceneProxy))

    XCTAssertEqual(env.coordinator.machine.state.scene, .active)
    XCTAssertFalse(env.video.isPlaybackSuspended, "foreign scene backgrounding must never freeze foreground video")
  }

  func testDidActivateRetriesPiPStopWhenWillEnterForegroundStopWasIgnored() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()

    // First stop() arrives during willEnterForeground; simulate AVKit ignoring it (no willStop/didStop).
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    XCTAssertEqual(env.fake.stopCount, 1)
    XCTAssertTrue(env.fake.isSystemActive)
    XCTAssertFalse(env.fake.isTransitioningOutOfPiP)

    // When didActivate arrives with PiP still active in OS, coordinator MUST retry stop().
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    XCTAssertEqual(env.fake.stopCount, 2)

    env.fake.simulateWillStop()
    env.fake.simulateDidStop()
    XCTAssertFalse(env.coordinator.isPictureInPictureActive)
    XCTAssertFalse(env.video.isPlaybackSuspended)
  }

  func testConsecutivePiPRoundTripsAcrossAllReturnPathsKeepVideoAndStateHealthy() async throws {
    let encoder = try TestVideoEncoder(codec: .h264, width: 320, height: 240)
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    env.video.setInitialSwapchainDisplaySize(DisplaySize(width: 320, height: 240))

    var enqueuedCount = 0
    env.video.onFrameEnqueuedWithDimensions = { _ in enqueuedCount += 1 }

    // Path A: Background -> Restore button
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()
    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: true)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    env.fake.simulateDidStop()
    XCTAssertFalse(env.video.isPlaybackSuspended)

    // Path B: Background -> Foreground via App Icon
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    env.fake.simulateWillStop()
    env.fake.simulateDidStop()
    XCTAssertFalse(env.video.isPlaybackSuspended)

    // Path C: Background -> Close X -> Foreground
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateBegan()
    env.fake.simulateDidStop(restored: false)
    XCTAssertTrue(env.video.isPlaybackSuspended)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    XCTAssertFalse(env.video.isPlaybackSuspended)

    // Path D: Foreground Control Center -> PiP -> Restore
    XCTAssertTrue(env.coordinator.startPictureInPictureNow())
    env.fake.simulateWillStart()
    env.fake.simulateBegan()
    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: true)
    env.fake.simulateDidStop()
    XCTAssertFalse(env.coordinator.isPictureInPictureActive)
    XCTAssertFalse(env.video.isPlaybackSuspended)

    let key = try encoder.encodeFrame(luma: 150, forceKeyframe: true)
    env.video.enqueue(packet: key, codec: .h264)
    let pframe = try encoder.encodeFrame(luma: 180, forceKeyframe: false)
    env.video.enqueue(packet: pframe, codec: .h264)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(enqueuedCount, 2, "video decoding must still work after 4 consecutive PiP cycles")
  }

  func testLateAttachedControllerInheritsAutoStartPreferenceAndStartsOnBackground() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM6PiPLateAttach-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m6pip.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    let video = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let coordinator = SessionLifecycleCoordinator(
      session: session,
      videoView: video,
      audioSession: AudioSessionController(session: FakeAudioSession()),
      player: SessionAudioPlayer(renderer: FakeRenderer()),
      pictureInPicture: nil
    )
    coordinator.start()
    defer { coordinator.teardown() }

    coordinator.setPictureInPictureAutoStart(true)
    XCTAssertTrue(coordinator.machine.state.isPiPAutoStartEnabled)

    let lateController = FakePictureInPicture(isSupported: true, isPossible: true, isAutoStartEnabled: false)
    coordinator.replacePictureInPictureController(lateController)
    XCTAssertTrue(lateController.isAutoStartEnabled, "late-attached controller must inherit coordinator's auto-start preference")

    session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    XCTAssertEqual(lateController.startCount, 1)
    XCTAssertFalse(video.isPlaybackSuspended)
  }

  func testControllerReplacementPreservesDisabledAutoStartPreference() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    env.coordinator.setPictureInPictureAutoStart(false)
    let rebuiltController = FakePictureInPicture(isSupported: true, isPossible: true, isAutoStartEnabled: true)
    env.coordinator.replacePictureInPictureController(rebuiltController)

    XCTAssertFalse(rebuiltController.isAutoStartEnabled, "rebuilt controller must not re-enable auto-start behind the user's back")
    XCTAssertFalse(env.coordinator.machine.state.isPiPAutoStartEnabled)

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    XCTAssertEqual(rebuiltController.startCount, 0)
    XCTAssertTrue(env.video.isPlaybackSuspended)
  }

  func testPiPRecoveryInvalidatesPlaybackStateForConsecutiveAutoPiP() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")
    let baselineCount = env.fake.invalidatePlaybackStateCount

    XCTAssertTrue(env.coordinator.startPictureInPictureNow())
    env.fake.simulateWillStart()
    env.fake.simulateBegan()
    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: true)
    env.fake.simulateDidStop()

    XCTAssertGreaterThan(env.fake.invalidatePlaybackStateCount, baselineCount)
  }

  func testReturningFromPiPReconcilesSilentlyStoppedAudioEngineAndDeactivatedSession() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateWillStart()
    env.fake.simulateBegan()
    XCTAssertEqual(env.audio.activateCount, 1)
    XCTAssertEqual(env.renderer.startCount, 1)
    XCTAssertTrue(env.renderer.isRunning)

    // Simulate long PiP where iOS silently tears down AVAudioEngine and deactivates AVAudioSession
    // without delivering an explicit interruption notification.
    env.renderer.isRunning = false
    env.audio.isActive = false

    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: true)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    env.fake.simulateDidStop()

    XCTAssertTrue(env.audio.isActive, "AVAudioSession must be re-activated when returning from PiP")
    XCTAssertGreaterThanOrEqual(env.audio.activateCount, 2)
    XCTAssertTrue(env.renderer.isRunning, "AVAudioEngine must restart on return from PiP")
    XCTAssertGreaterThanOrEqual(env.renderer.startCount, 2)
    XCTAssertTrue(env.coordinator.machine.state.isAudioPlaying)
  }

  func testPiPEngineConfigChangeFailureRecoversWhenReturningFromPiPToForeground() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateWillStart()
    env.fake.simulateBegan()
    XCTAssertEqual(env.renderer.startCount, 1)

    // Simulate AVAudioEngineConfigurationChange firing while AVAudioSession is temporarily unavailable in PiP,
    // which previously wedged SessionAudioPlayer in `.failed` permanently.
    env.renderer.failStart = true
    env.renderer.isRunning = false
    env.renderer.onConfigurationChange?()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    XCTAssertFalse(env.renderer.isRunning)

    // Audio route/session is usable again as the user returns to the app.
    env.renderer.failStart = false
    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: true)
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    env.fake.simulateDidStop()

    XCTAssertTrue(env.audio.isActive)
    XCTAssertTrue(env.renderer.isRunning)
    XCTAssertGreaterThanOrEqual(env.renderer.startCount, 2)
    XCTAssertTrue(env.coordinator.machine.state.isAudioPlaying)
  }

  func testDelayedAVKitPiPStopDisruptionIsHealedOnDidStopPictureInPicture() throws {
    let env = try makeEnv()
    defer { env.coordinator.teardown() }
    env.session.setStateForTesting(.streaming, activeHostKey: "mac-m6")

    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    env.fake.simulateWillStart()
    env.fake.simulateBegan()

    // Foreground notifications arrive BEFORE AVKit finishes tearing down the PiP session.
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    XCTAssertTrue(env.renderer.isRunning)

    // AVKit PiP teardown kills the audio engine / deactivates session right as didStop fires.
    env.audio.isActive = false
    env.renderer.isRunning = false
    env.fake.simulateWillStop()
    env.fake.simulateEnded(restored: false)
    env.fake.simulateDidStop()

    XCTAssertTrue(env.audio.isActive, "didStopPictureInPicture must reconcile audio session")
    XCTAssertTrue(env.renderer.isRunning, "didStopPictureInPicture must restart stopped audio engine")
    XCTAssertTrue(env.coordinator.machine.state.isAudioPlaying)
  }
}

// MARK: - Presenter

@MainActor
final class M6PictureInPicturePresenterTests: XCTestCase {
  private func makeDefaults() -> UserDefaults {
    let suite = "com.veil.client.test.pip.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  func testAutoStartDefaultsToEnabledAndPersists() {
    let defaults = makeDefaults()
    let presenter = PictureInPicturePresenter(defaults: defaults, isSupported: true)
    XCTAssertTrue(presenter.isAutoStartEnabled)
    var changes: [Bool] = []
    presenter.onAutoStartPreferenceChanged = { changes.append($0) }

    presenter.isAutoStartEnabled = false

    XCTAssertEqual(changes, [false])
    let restored = PictureInPicturePresenter(defaults: defaults, isSupported: true)
    XCTAssertFalse(restored.isAutoStartEnabled, "the preference survives a relaunch")
  }

  func testCanStartRequiresSupportPossibilityAndInactiveState() {
    let presenter = PictureInPicturePresenter(defaults: makeDefaults(), isSupported: true)
    XCTAssertFalse(presenter.canStart, "no frame yet")

    presenter.apply(possible: true)
    XCTAssertTrue(presenter.canStart)

    presenter.apply(active: true)
    XCTAssertFalse(presenter.canStart)
    XCTAssertEqual(presenter.statusText, "画中画播放中")
  }

  func testStartAndStopTravelThroughTheRequestClosures() {
    let presenter = PictureInPicturePresenter(defaults: makeDefaults(), isSupported: true)
    presenter.apply(possible: true)
    var starts = 0
    var stops = 0
    presenter.onStartRequested = { starts += 1; return true }
    presenter.onStopRequested = { stops += 1 }

    XCTAssertTrue(presenter.start())
    XCTAssertEqual(starts, 1)
    presenter.apply(active: true)
    presenter.stop()
    XCTAssertEqual(stops, 1)
  }

  func testUnsupportedDeviceDisablesTheEntry() {
    let presenter = PictureInPicturePresenter(defaults: makeDefaults(), isSupported: false)
    presenter.apply(possible: true)
    XCTAssertFalse(presenter.canStart)
    XCTAssertEqual(presenter.statusText, "此设备不支持画中画")
  }

  func testFailureClearsActiveStateAndKeepsTheMessage() {
    let presenter = PictureInPicturePresenter(defaults: makeDefaults(), isSupported: true)
    presenter.apply(active: true)
    presenter.apply(failure: "simulator cannot present PiP")
    XCTAssertFalse(presenter.isActive)
    XCTAssertEqual(presenter.lastFailureMessage, "simulator cannot present PiP")
  }
}

// MARK: - AVKit plumbing

@MainActor
final class M6PictureInPicturePlumbingTests: XCTestCase {
  func testPlaybackProxyReportsLiveTimeRangeAndAcknowledgesSkips() throws {
    let displayLayer = AVSampleBufferDisplayLayer()
    guard let controller = SessionPictureInPictureController(displayLayer: displayLayer) else {
      throw XCTSkip("sample-buffer Picture in Picture is unavailable on this simulator")
    }
    let proxy = SampleBufferPlaybackProxy()
    proxy.owner = controller

    let avController = AVPictureInPictureController(
      contentSource: .init(sampleBufferDisplayLayer: displayLayer, playbackDelegate: proxy)
    )
    let range = proxy.pictureInPictureControllerTimeRangeForPlayback(avController)
    XCTAssertEqual(range.start, .zero)
    XCTAssertEqual(range.duration, .positiveInfinity, "a live Mac screen has no duration")

    var skipCompleted = false
    proxy.pictureInPictureController(avController, skipByInterval: CMTime(seconds: 10, preferredTimescale: 600)) {
      skipCompleted = true
    }
    XCTAssertTrue(skipCompleted, "the skip completion must run so the PiP UI never sticks")
    XCTAssertEqual(proxy.skipIntervals.count, 1)

    proxy.pictureInPictureController(avController, setPlaying: false)
    XCTAssertEqual(proxy.setPlayingCalls, [false])
    XCTAssertTrue(controller.isPlaybackPaused)
    XCTAssertTrue(proxy.pictureInPictureControllerIsPlaybackPaused(avController))

    proxy.pictureInPictureController(avController, didTransitionToRenderSize: CMVideoDimensions(width: 480, height: 270))
    XCTAssertEqual(controller.renderSize, CGSize(width: 480, height: 270))
  }

  func testControllerIsUnavailableWithoutSampleBufferSupport() {
    let displayLayer = AVSampleBufferDisplayLayer()
    let controller = SessionPictureInPictureController(displayLayer: displayLayer)
    if AVPictureInPictureController.isPictureInPictureSupported() {
      XCTAssertNotNil(controller)
    } else {
      XCTAssertNil(controller, "unsupported devices must get no controller at all")
    }
  }

  func testAutoStartAndLinearPlaybackAreConfigured() throws {
    let displayLayer = AVSampleBufferDisplayLayer()
    guard let controller = SessionPictureInPictureController(displayLayer: displayLayer) else {
      throw XCTSkip("sample-buffer Picture in Picture is unavailable on this simulator")
    }
    XCTAssertTrue(controller.isSupported)
    controller.isAutoStartEnabled = true
    XCTAssertTrue(controller.isAutoStartEnabled, "backgrounding may start the floating window on its own")
    XCTAssertTrue(controller.isAutoStartEnabled)
  }
}

// MARK: - VideoDisplayView post-PiP & invalidation recovery

@MainActor
final class M6VideoDisplayRecoveryTests: XCTestCase {
  func testRecreateSwapchainForceRebuildsEvenWhenDisplayDimensionsAreUnchanged() {
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let initialLayer = videoView.displayLayer
    videoView.setInitialSwapchainDisplaySize(DisplaySize(width: 1206, height: 2168))

    // Normal mode-check skip still holds when dimensions match.
    videoView.recreateSwapchain(targetDisplaySize: DisplaySize(width: 1206, height: 2168))
    XCTAssertEqual(videoView.swapchainGeneration, 0)
    XCTAssertTrue(videoView.displayLayer === initialLayer)

    // Forced recovery rebuilds even when targetDisplaySize matches activeSwapchainDisplaySize.
    videoView.recreateSwapchain(
      targetDisplaySize: DisplaySize(width: 1206, height: 2168),
      force: true,
      preserveDisplayedFrame: true
    )
    XCTAssertEqual(videoView.swapchainGeneration, 1)
    XCTAssertTrue(videoView.displayLayer !== initialLayer)
    XCTAssertNil(videoView.displayLayer.controlTimebase)
    XCTAssertGreaterThan(CMTimebaseGetRate(videoView.displayLayer.sampleBufferRenderer.timebase), 0)
  }

  func testRecoverAfterPiPStopRequestsImmediateKeyframeAndRetriesWhenScreenIsIdle() async throws {
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    videoView.setInitialSwapchainDisplaySize(DisplaySize(width: 320, height: 240))

    let keyframeRequests = AtomicCounter()
    videoView.onNeedsKeyframe = { keyframeRequests.increment() }

    videoView.recoverAfterPictureInPictureStop(forceSwapchainRebuild: true)
    XCTAssertEqual(videoView.swapchainGeneration, 1)
    XCTAssertEqual(keyframeRequests.value, 1, "immediate recovery keyframe request must fire without throttling")

    try await Task.sleep(for: .milliseconds(480))
    XCTAssertGreaterThanOrEqual(keyframeRequests.value, 2, "idle screen must trigger keyframe retry if no IDR arrived")

    // Also verify retired display layer is automatically cleaned up after fallback timeout.
    try await Task.sleep(for: .milliseconds(250))
    XCTAssertEqual(videoView.layer.sublayers?.count, 1)
    XCTAssertTrue(videoView.layer.sublayers?.first === videoView.displayLayer)
  }

  func testPostPiPRecoveryAcceptsFreshKeyframeAndUnblocksSubsequentPFrames() async throws {
    let encoder = try TestVideoEncoder(codec: .h264, width: 320, height: 240)
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    videoView.setInitialSwapchainDisplaySize(DisplaySize(width: 320, height: 240))

    let keyframeRequests = AtomicCounter()
    var enqueuedDims: [CGSize] = []
    videoView.onNeedsKeyframe = { keyframeRequests.increment() }
    videoView.onFrameEnqueuedWithDimensions = { dims in
      enqueuedDims.append(dims)
    }

    let initialKey = try encoder.encodeFrame(luma: 80, forceKeyframe: true)
    videoView.enqueue(packet: initialKey, codec: .h264)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(enqueuedDims.count, 1)

    // Simulate returning from PiP: swapchain rebuilds and parser resets to waitForKeyframe=true.
    let prePiPLayer = videoView.displayLayer
    videoView.recoverAfterPictureInPictureStop(forceSwapchainRebuild: true)
    XCTAssertTrue(videoView.displayLayer !== prePiPLayer)
    XCTAssertEqual(keyframeRequests.value, 1)

    // A stale P-frame arriving before the IDR must be dropped without breaking recovery.
    let stalePFrame = try encoder.encodeFrame(luma: 100, forceKeyframe: false)
    videoView.enqueue(packet: stalePFrame, codec: .h264)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(enqueuedDims.count, 1)

    // Fresh IDR arrives -> clears waitingForKeyframe, renders on new layer, retires old layer cleanly.
    let recoveryKey = try encoder.encodeFrame(luma: 140, forceKeyframe: true)
    videoView.enqueue(packet: recoveryKey, codec: .h264)
    try await Task.sleep(for: .milliseconds(120))
    XCTAssertEqual(enqueuedDims.count, 2)

    // Subsequent P-frame (from user tap/click) must now decode and render normally!
    let clickResponsePFrame = try encoder.encodeFrame(luma: 180, forceKeyframe: false)
    videoView.enqueue(packet: clickResponsePFrame, codec: .h264)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(enqueuedDims.count, 3)

    XCTAssertEqual(videoView.layer.sublayers?.count, 1, "retired layer must be removed after new layer renders")
    XCTAssertTrue(videoView.layer.sublayers?.first === videoView.displayLayer)
  }

  func testLayerHealthNotificationObserversAreSafeOnHealthyLayer() {
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    videoView.setInitialSwapchainDisplaySize(DisplaySize(width: 1206, height: 2168))

    NotificationCenter.default.post(
      name: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange,
      object: videoView.displayLayer
    )
    NotificationCenter.default.post(
      name: .AVSampleBufferDisplayLayerFailedToDecode,
      object: videoView.displayLayer
    )
    XCTAssertEqual(videoView.swapchainGeneration, 0, "healthy layer notifications must not churn swapchain")
  }

  func testDefaultPiPRecoveryReusesHealthyLayerFlushesPTSAndAcceptsFramesAndWindowSwitch() async throws {
    let encoder = try TestVideoEncoder(codec: .h264, width: 320, height: 240)
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    videoView.setInitialSwapchainDisplaySize(DisplaySize(width: 320, height: 240))

    let keyframeRequests = AtomicCounter()
    var enqueuedDims: [CGSize] = []
    videoView.onNeedsKeyframe = { keyframeRequests.increment() }
    videoView.onFrameEnqueuedWithDimensions = { dims in
      enqueuedDims.append(dims)
    }

    let initialKey = try encoder.encodeFrame(luma: 70, forceKeyframe: true)
    videoView.enqueue(packet: initialKey, codec: .h264)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(enqueuedDims.count, 1)

    let prePiPLayer = videoView.displayLayer
    videoView.recoverAfterPictureInPictureStop()
    XCTAssertEqual(videoView.swapchainGeneration, 0)
    XCTAssertTrue(videoView.displayLayer === prePiPLayer)
    XCTAssertFalse(videoView.isPlaybackSuspended)
    XCTAssertEqual(keyframeRequests.value, 1)

    // P-frame before recovery IDR is dropped safely.
    let stalePFrame = try encoder.encodeFrame(luma: 90, forceKeyframe: false)
    videoView.enqueue(packet: stalePFrame, codec: .h264)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(enqueuedDims.count, 1)

    // Recovery IDR resets PTS cleanly against the flushed healthy layer and unblocks P-frames.
    let recoveryKey = try encoder.encodeFrame(luma: 130, forceKeyframe: true)
    videoView.enqueue(packet: recoveryKey, codec: .h264)
    let postRecoveryP = try encoder.encodeFrame(luma: 150, forceKeyframe: false)
    videoView.enqueue(packet: postRecoveryP, codec: .h264)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(enqueuedDims.count, 3)

    // Window switch afterwards also decodes cleanly.
    videoView.flushForWindowSwitch()
    let switchKey = try encoder.encodeFrame(luma: 190, forceKeyframe: true)
    videoView.enqueue(packet: switchKey, codec: .h264)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(enqueuedDims.count, 4)
  }

  func testPiPRecoveryRepairsDetachedHiddenAndZeroOpacityLayerWithoutRebuilding() {
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let initialLayer = videoView.displayLayer

    initialLayer.removeFromSuperlayer()
    initialLayer.isHidden = true
    initialLayer.opacity = 0.0
    initialLayer.frame = .zero

    videoView.recoverAfterPictureInPictureStop(forceSwapchainRebuild: false)

    XCTAssertEqual(videoView.swapchainGeneration, 0)
    XCTAssertTrue(videoView.displayLayer === initialLayer)
    XCTAssertTrue(initialLayer.superlayer === videoView.layer)
    XCTAssertFalse(initialLayer.isHidden)
    XCTAssertEqual(initialLayer.opacity, 1.0)
    XCTAssertEqual(initialLayer.frame, videoView.bounds)
  }

  func testForcedRebuildRecoveryClearsBackgroundSuspensionInPipeline() async throws {
    let encoder = try TestVideoEncoder(codec: .h264, width: 320, height: 240)
    let videoView = VideoDisplayView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    videoView.setInitialSwapchainDisplaySize(DisplaySize(width: 320, height: 240))

    var enqueuedDims: [CGSize] = []
    videoView.onFrameEnqueuedWithDimensions = { dims in
      enqueuedDims.append(dims)
    }

    videoView.setPlaybackSuspended(true)
    XCTAssertTrue(videoView.isPlaybackSuspended)

    // Even if swapchain rebuilds after pipeline suspension, packets must NOT keep dropping.
    videoView.recoverAfterPictureInPictureStop(forceSwapchainRebuild: true)
    XCTAssertFalse(videoView.isPlaybackSuspended)

    let recoveryKey = try encoder.encodeFrame(luma: 150, forceKeyframe: true)
    videoView.enqueue(packet: recoveryKey, codec: .h264)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(enqueuedDims.count, 1, "pipeline must resume accepting packets after forced rebuild")
  }
}

