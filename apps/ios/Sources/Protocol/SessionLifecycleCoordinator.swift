import Foundation
import os
import PinnaceProtocol
import UIKit

private let lifecycleLog = Logger(subsystem: "com.veil.client", category: "Lifecycle")

/// Applies `SessionLifecycleMachine` effects to the real session, video pipeline and audio stack, and mirrors UIKit's
/// `UIScene` notifications plus the client's transport state into the machine.
@MainActor
final class SessionLifecycleCoordinator {
  /// Called when the foreground transition must not open the "正在调整画面…" mask.
  var onSuppressViewportReconfigurationMask: (() -> Void)?
  /// Called on resume so the drawer shows the window list the Mac has now, not the one from before backgrounding.
  var onRefreshLauncher: (() -> Void)?
  /// Called when the machine believes the transport died and must be re-dialed.
  var onRequestReconnect: ((String) -> Void)?
  /// Called with `true` while Mac audio is flowing, so the UI can reflect it.
  var onAudioFlowChanged: ((Bool) -> Void)?
  /// Called after every PiP transition, so the UI presenter can mirror the new state.
  var onPictureInPictureStateChanged: ((Bool) -> Void)?
  /// Called when `isPictureInPicturePossible` flips.
  var onPictureInPicturePossibilityChanged: ((Bool) -> Void)?
  /// Called when AVKit refused to present the floating window.
  var onPictureInPictureFailure: ((String) -> Void)?

  private(set) var machine = SessionLifecycleMachine()
  private let audioSession: AudioSessionController
  private let player: SessionAudioPlayer
  private(set) var pictureInPicture: (any PictureInPictureControlling)?
  private weak var videoView: VideoDisplayView?
  private weak var session: PinnaceSessionClient?

  private var sceneObservers: [NSObjectProtocol] = []
  private var isStarted = false
  private var foregroundReconcileTask: Task<Void, Never>?
  private var audioRecoveryRetryTask: Task<Void, Never>?

  init(
    session: PinnaceSessionClient,
    videoView: VideoDisplayView,
    audioSession: AudioSessionController,
    player: SessionAudioPlayer,
    pictureInPicture: (any PictureInPictureControlling)? = nil
  ) {
    self.session = session
    self.videoView = videoView
    self.audioSession = audioSession
    self.player = player
    self.pictureInPicture = pictureInPicture
    let muted = session.audioMuted
    player.isMuted = muted
    let transport = SessionTransportPhase(state: session.state)
    let pipActive = pictureInPicture?.isActive ?? false
    let pipPossible = pictureInPicture?.isPossible ?? false
    let pipAutoStart = pictureInPicture?.isAutoStartEnabled ?? true
    machine.sync { state in
      state.isMuted = muted
      state.transport = transport
      state.isPiPActive = pipActive
      state.isPiPPossible = pipPossible
      state.isPiPAutoStartEnabled = pipAutoStart
    }
  }

  /// Whether the floating window is on screen right now.
  var isPictureInPictureActive: Bool { machine.state.isPiPActive }
  var isPictureInPicturePossible: Bool { machine.state.isPiPPossible }
  var isPictureInPictureSupported: Bool { pictureInPicture?.isSupported ?? false }

  /// The Control Center "画中画" entry: present the floating window immediately.
  @discardableResult
  func startPictureInPictureNow() -> Bool {
    guard let pictureInPicture, pictureInPicture.isPossible, !pictureInPicture.isActive else { return false }
    return pictureInPicture.start()
  }

  func stopPictureInPicture() {
    pictureInPicture?.stop()
  }

  /// Adopts a freshly built controller (the canvas rebuilds it whenever the display layer changes).
  func replacePictureInPictureController(_ controller: (any PictureInPictureControlling)?) {
    unwirePictureInPicture()
    pictureInPicture = controller
    controller?.isAutoStartEnabled = machine.state.isPiPAutoStartEnabled
    if controller != nil {
      wirePictureInPicture()
    }
    handle(.pictureInPictureControllerReplaced(
      isActive: controller?.isActive ?? false,
      isStopping: controller?.isStopping ?? false,
      isPossible: controller?.isPossible ?? false
    ))
    lifecycleLog.debug(
      "[pip] replaced controller hasController=\(controller != nil, privacy: .public) active=\(self.machine.state.isPiPActive, privacy: .public) possible=\(self.machine.state.isPiPPossible, privacy: .public) autoStart=\(self.machine.state.isPiPAutoStartEnabled, privacy: .public)"
    )
  }

  func setPictureInPictureAutoStart(_ enabled: Bool) {
    pictureInPicture?.isAutoStartEnabled = enabled
    handle(.autoPictureInPictureChanged(enabled: enabled))
  }

  func invalidatePictureInPicturePlaybackState() {
    pictureInPicture?.invalidatePlaybackState()
  }

  func setAllowAudioMixWithOthers(_ allow: Bool) {
    audioSession.setAllowMixWithOthers(allow)
    player.updateHardwareAudioInfo(
      sampleRateHz: audioSession.actualSampleRate,
      outputLatencyMs: audioSession.outputLatencySeconds * 1000.0
    )
  }

  /// The machine's current audio expectation, for tests and for wiring the settings toggle.
  var wantsAudio: Bool { machine.wantsAudio }

  func start() {
    guard !isStarted else { return }
    isStarted = true

    let center = NotificationCenter.default
    sceneObservers.append(center.addObserver(
      forName: UIScene.willDeactivateNotification, object: nil, queue: .main
    ) { [weak self] note in
      nonisolated(unsafe) let note = note
      MainActor.assumeIsolated { self?.handleSceneNotification(note) }
    })
    sceneObservers.append(center.addObserver(
      forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] note in
      nonisolated(unsafe) let note = note
      MainActor.assumeIsolated { self?.handleSceneNotification(note) }
    })
    sceneObservers.append(center.addObserver(
      forName: UIScene.willEnterForegroundNotification, object: nil, queue: .main
    ) { [weak self] note in
      nonisolated(unsafe) let note = note
      MainActor.assumeIsolated { self?.handleSceneNotification(note) }
    })
    sceneObservers.append(center.addObserver(
      forName: UIScene.didActivateNotification, object: nil, queue: .main
    ) { [weak self] note in
      nonisolated(unsafe) let note = note
      MainActor.assumeIsolated { self?.handleSceneNotification(note) }
    })

    audioSession.onInterruption = { [weak self] event in
      MainActor.assumeIsolated {
        guard let self else { return }
        switch event {
        case .began: self.handle(.audioInterruptionBegan)
        case .ended(let shouldResume): self.handle(.audioInterruptionEnded(shouldResume: shouldResume))
        }
      }
    }
    audioSession.onRouteChange = { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.player.updateHardwareAudioInfo(
          sampleRateHz: self.audioSession.actualSampleRate,
          outputLatencyMs: self.audioSession.outputLatencySeconds * 1000.0
        )
        self.handle(.audioRouteChanged)
      }
    }
    audioSession.onMediaServicesWereReset = { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.isStarted else { return }
        self.player.handleMediaServicesWereReset()
        self.handle(.audioMediaServicesWereReset)
        self.reconcileAudioPlaybackIfNeeded(reason: "media-services-reset", forceSessionReassertion: true)
      }
    }
    player.onPlaybackNeedsRecovery = { [weak self] in
      guard let self, self.isStarted else { return }
      self.reconcileAudioPlaybackIfNeeded(reason: "player-recovery", forceSessionReassertion: true)
    }

    session?.onAudioPacket = { [player] payload in
      player.enqueue(packet: payload)
    }
    session?.onAudioConfigApplied = { [player] config in
      player.applyAudioConfig(config)
    }
    if let existingConfig = session?.activeAudioConfig {
      player.applyAudioConfig(existingConfig)
    }
    player.rttProvider = { [weak session] in
      session?.currentAudioRttMs() ?? 0
    }
    player.videoClockProvider = { [weak session] in
      session?.currentVideoClockReference()
    }
    player.updateHardwareAudioInfo(
      sampleRateHz: audioSession.actualSampleRate,
      outputLatencyMs: audioSession.outputLatencySeconds * 1000.0
    )
    session?.audioJitterStatsProvider = { [player] in
      player.jitterStats
    }
    session?.onStateChanged = { [weak self] state in
      guard let self else { return }
      let phase = SessionTransportPhase(state: state)
      let wasStreaming = self.machine.state.transport.isStreaming
      self.handle(.transportChanged(phase))
      if wasStreaming, phase == .reconnecting, self.machine.state.scene != .active {
        self.handle(.connectionLostInBackground)
      }
    }
    session?.onAudioMuteChanged = { [weak self] muted in
      guard let self else { return }
      self.player.isMuted = muted
      self.handle(.muteChanged(muted))
    }
    videoView?.onRecoveryFrameEnqueued = { [weak self] in
      guard let self, self.isStarted else { return }
      self.pictureInPicture?.invalidatePlaybackState()
    }
    wirePictureInPicture()

    // Bring the machine in line with whatever the session is already doing when the view mounts mid-stream.
    if session?.isActiveStreamingSession == true {
      handle(.transportChanged(.streaming))
    }
  }

  private func wirePictureInPicture() {
    guard let pictureInPicture else { return }
    pictureInPicture.onWillStart = { [weak self] in
      self?.handle(.pictureInPictureWillStart)
    }
    pictureInPicture.onBegan = { [weak self] in
      self?.handle(.pictureInPictureBegan)
    }
    pictureInPicture.onWillStop = { [weak self] in
      self?.handle(.pictureInPictureWillStop)
    }
    pictureInPicture.onEnded = { [weak self] restored in
      self?.handle(.pictureInPictureEnded(restored: restored))
    }
    pictureInPicture.onDidStop = { [weak self] in
      self?.handle(.pictureInPictureDidFinishStopping)
    }
    pictureInPicture.onPossibleChanged = { [weak self] possible in
      guard let self else { return }
      self.onPictureInPicturePossibilityChanged?(possible)
      self.handle(.pictureInPicturePossibleChanged(possible))
    }
    pictureInPicture.onPlaybackPausedChanged = { [weak self] paused in
      lifecycleLog.notice("[pip] playback paused=\(paused, privacy: .public)")
      if !paused {
        self?.reconcileAudioPlaybackIfNeeded(reason: "pip-playback-resumed", forceSessionReassertion: true)
      }
    }
    pictureInPicture.onFailedToStart = { [weak self] message in
      lifecycleLog.notice("[pip] Picture in Picture failed to start: \(message, privacy: .public)")
      self?.onPictureInPictureFailure?(message)
      self?.handle(.pictureInPictureFailedToStart)
    }
  }

  private func unwirePictureInPicture() {
    pictureInPicture?.onWillStart = nil
    pictureInPicture?.onBegan = nil
    pictureInPicture?.onWillStop = nil
    pictureInPicture?.onEnded = nil
    pictureInPicture?.onDidStop = nil
    pictureInPicture?.onPossibleChanged = nil
    pictureInPicture?.onPlaybackPausedChanged = nil
    pictureInPicture?.onFailedToStart = nil
  }

  func stop() {
    guard isStarted else { return }
    isStarted = false
    foregroundReconcileTask?.cancel()
    foregroundReconcileTask = nil
    audioRecoveryRetryTask?.cancel()
    audioRecoveryRetryTask = nil
    for observer in sceneObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    sceneObservers.removeAll()
    audioSession.onInterruption = nil
    audioSession.onRouteChange = nil
    audioSession.onMediaServicesWereReset = nil
    player.onPlaybackNeedsRecovery = nil
    session?.onStateChanged = nil
    session?.onAudioMuteChanged = nil
    session?.onAudioPacket = nil
    session?.onAudioConfigApplied = nil
    session?.audioJitterStatsProvider = nil
    player.rttProvider = nil
    player.videoClockProvider = nil
    videoView?.onRecoveryFrameEnqueued = nil
    unwirePictureInPicture()
    player.stop()
    audioSession.deactivateIfNeeded()
  }

  func handleSceneNotification(_ notification: Notification) {
    guard isStarted, shouldHandleSceneNotification(notification) else { return }
    switch notification.name {
    case UIScene.willDeactivateNotification:
      if machine.state.transport.isStreaming,
         machine.state.isPiPAutoStartEnabled,
         !machine.state.isPiPActive,
         !machine.state.isPiPPendingStart
      {
        pictureInPicture?.invalidatePlaybackState()
      }
      handle(.scenePhaseChanged(.inactive))
    case UIScene.didEnterBackgroundNotification:
      foregroundReconcileTask?.cancel()
      foregroundReconcileTask = nil
      audioRecoveryRetryTask?.cancel()
      audioRecoveryRetryTask = nil
      handle(.scenePhaseChanged(.background))
    case UIScene.willEnterForegroundNotification:
      handle(.scenePhaseChanged(.active))
      reconcileAudioPlaybackIfNeeded(reason: "willEnterForeground", forceSessionReassertion: false)
    case UIScene.didActivateNotification:
      handle(.scenePhaseChanged(.active))
      reconcileActiveForegroundState(forceAudioSessionReassertion: true)
      scheduleForegroundReconciliation()
    default:
      break
    }
  }

  private func shouldHandleSceneNotification(_ notification: Notification) -> Bool {
    let hostScene = videoView?.window?.windowScene
    // When videoView is routed to an external non-interactive display scene, foreground/background
    // lifecycle events still come from the main `.windowApplication` scene.
    let mainAppHostScene = (hostScene?.session.role == .windowApplication) ? hostScene : nil
    if let object = notification.object {
      guard let scene = object as? UIScene,
            scene.session.role == .windowApplication
      else {
        return false
      }
      if let mainAppHostScene, scene !== mainAppHostScene {
        return false
      }
    }
    if notification.name == UIScene.didEnterBackgroundNotification,
       let mainAppHostScene,
       mainAppHostScene.activationState == .foregroundActive
    {
      return false
    }
    return true
  }

  private func reconcileActiveForegroundState(forceAudioSessionReassertion: Bool = false) {
    guard isStarted, machine.state.scene == .active else { return }
    onSuppressViewportReconfigurationMask?()
    if let pictureInPicture,
       pictureInPicture.isSystemActive,
       !pictureInPicture.isTransitioningOutOfPiP
    {
      lifecycleLog.notice("[pip] foreground reconcile stopping still-active Picture in Picture")
      pictureInPicture.stop()
      if machine.state.transport.isStreaming {
        videoView?.prepareForForegroundFromPictureInPicture(requestKeyframe: true)
      }
    }
    if machine.state.transport.isStreaming, videoView?.isPlaybackSuspended == true {
      lifecycleLog.notice("[video-lifecycle] foreground reconcile resuming unexpectedly suspended video pipeline")
      machine.sync { $0.isVideoSuspended = false }
      videoView?.resumeAfterBackground(forceKeyframe: true)
    }
    reconcileAudioPlaybackIfNeeded(
      reason: "foreground-reconcile",
      forceSessionReassertion: forceAudioSessionReassertion
    )
  }

  private func scheduleForegroundReconciliation() {
    foregroundReconcileTask?.cancel()
    foregroundReconcileTask = Task { @MainActor [weak self] in
      for delayMs in [250, 650] {
        try? await Task.sleep(for: .milliseconds(delayMs))
        guard !Task.isCancelled, let self, self.isStarted, self.machine.state.scene == .active else { return }
        self.reconcileActiveForegroundState(forceAudioSessionReassertion: false)
      }
    }
  }

  private func scheduleAudioRecoveryRetryIfNeeded(reason: String) {
    guard isStarted, machine.wantsAudio else { return }
    audioRecoveryRetryTask?.cancel()
    audioRecoveryRetryTask = Task { @MainActor [weak self] in
      for delayMs in [250, 650] {
        try? await Task.sleep(for: .milliseconds(delayMs))
        guard !Task.isCancelled, let self, self.isStarted, self.machine.wantsAudio else { return }
        if self.audioSession.isActive && self.player.isPlaybackHealthy {
          self.audioRecoveryRetryTask = nil
          return
        }
        self.reconcileAudioPlaybackIfNeeded(reason: reason, forceSessionReassertion: true)
      }
    }
  }

  private func reconcileAudioPlaybackIfNeeded(
    reason: String,
    forceSessionReassertion: Bool
  ) {
    guard isStarted else { return }

    if session?.audioMuted == true, !machine.state.isMuted {
      player.isMuted = true
      handle(.muteChanged(true))
      return
    }

    guard machine.wantsAudio else {
      audioRecoveryRetryTask?.cancel()
      audioRecoveryRetryTask = nil
      if player.state != .idle || audioSession.isActive {
        lifecycleLog.notice("[audio-lifecycle] reconcile(\(reason, privacy: .public)) stopping unwanted audio")
        player.stop()
        audioSession.deactivateIfNeeded()
        machine.sync {
          $0.isAudioSessionActive = false
          $0.isAudioPlaying = false
        }
        onAudioFlowChanged?(false)
      }
      return
    }

    let sessionWasActive = audioSession.isActive
    let playerWasHealthy = player.isPlaybackHealthy
    guard forceSessionReassertion || !sessionWasActive || !playerWasHealthy else {
      return
    }

    let sessionReady = audioSession.activateIfNeeded(force: forceSessionReassertion)
    guard sessionReady else {
      lifecycleLog.error("[audio-lifecycle] reconcile(\(reason, privacy: .public)) audio session activation failed")
      machine.sync {
        $0.isAudioSessionActive = false
        $0.isAudioPlaying = false
      }
      onAudioFlowChanged?(false)
      scheduleAudioRecoveryRetryIfNeeded(reason: "\(reason)-session-retry")
      return
    }

    player.updateHardwareAudioInfo(
      sampleRateHz: audioSession.actualSampleRate,
      outputLatencyMs: audioSession.outputLatencySeconds * 1000.0
    )

    var playerHealthy = player.isPlaybackHealthy
    if !playerHealthy {
      if let activeConfig = session?.activeAudioConfig {
        player.applyAudioConfig(activeConfig)
      }
      player.isMuted = machine.state.isMuted
      playerHealthy = player.start()
      lifecycleLog.notice(
        "[audio-lifecycle] reconcile(\(reason, privacy: .public)) restarted audio player healthy=\(playerHealthy, privacy: .public) (wasActive=\(sessionWasActive, privacy: .public) wasHealthy=\(playerWasHealthy, privacy: .public))"
      )
    } else if !sessionWasActive {
      lifecycleLog.notice("[audio-lifecycle] reconcile(\(reason, privacy: .public)) reactivated audio session while engine remained running")
    }

    machine.sync {
      $0.isAudioSessionActive = audioSession.isActive
      $0.isAudioPlaying = audioSession.isActive && playerHealthy
    }
    if playerHealthy {
      audioRecoveryRetryTask?.cancel()
      audioRecoveryRetryTask = nil
    } else {
      scheduleAudioRecoveryRetryIfNeeded(reason: "\(reason)-player-retry")
    }
    onAudioFlowChanged?(machine.state.isAudioPlaying)
  }

  /// Explicit teardown path (disconnect, window unmount): drop audio and freeze video.
  func teardown() {
    handle(.sessionTeardown)
    stop()
  }

  func handle(_ event: SessionLifecycleEvent) {
    let effects = machine.handle(event)
    if !effects.isEmpty {
      lifecycleLog.notice(
        "[video-lifecycle] event=\(String(describing: event), privacy: .public) -> effects=\(effects.map { String(describing: $0) }.joined(separator: ","), privacy: .public) scene=\(self.machine.state.scene.rawValue, privacy: .public) pipActive=\(self.machine.state.isPiPActive, privacy: .public) pipStopping=\(self.machine.state.isPiPStopping, privacy: .public) pipRestoring=\(self.machine.state.isPiPRestoring, privacy: .public)"
      )
      apply(effects)
    } else {
      lifecycleLog.debug(
        "[video-lifecycle] event=\(String(describing: event), privacy: .public) -> no-op scene=\(self.machine.state.scene.rawValue, privacy: .public) pipActive=\(self.machine.state.isPiPActive, privacy: .public)"
      )
    }
    // Picture in Picture can change without any side effect to apply (for example when the system
    // starts the floating window while the inline pipeline never stopped), so publish every time.
    publishPictureInPictureState()
    switch event {
    case .pictureInPictureEnded(let restored) where restored:
      reconcileAudioPlaybackIfNeeded(reason: "pip-ended-restored", forceSessionReassertion: true)
    case .pictureInPictureDidFinishStopping where machine.state.scene != .background:
      reconcileAudioPlaybackIfNeeded(reason: "pip-did-stop", forceSessionReassertion: true)
    case .pictureInPictureControllerReplaced where machine.state.scene == .active:
      reconcileAudioPlaybackIfNeeded(reason: "pip-controller-replaced", forceSessionReassertion: true)
    default:
      break
    }
  }

  private func publishPictureInPictureState() {
    onPictureInPictureStateChanged?(machine.state.isPiPActive)
    onPictureInPicturePossibilityChanged?(machine.state.isPiPPossible)
  }

  private func apply(_ effects: [SessionLifecycleEffect]) {
    for effect in effects {
      switch effect {
      case .activateAudioSession:
        let activated = audioSession.activateIfNeeded()
        if activated {
          player.updateHardwareAudioInfo(
            sampleRateHz: audioSession.actualSampleRate,
            outputLatencyMs: audioSession.outputLatencySeconds * 1000.0
          )
        } else {
          machine.sync {
            $0.isAudioSessionActive = false
            $0.isAudioPlaying = false
          }
        }
      case .deactivateAudioSession:
        audioRecoveryRetryTask?.cancel()
        audioRecoveryRetryTask = nil
        audioSession.deactivateIfNeeded()
      case .startAudioPlayback:
        guard audioSession.isActive else {
          machine.sync {
            $0.isAudioSessionActive = false
            $0.isAudioPlaying = false
          }
          continue
        }
        if let activeConfig = session?.activeAudioConfig {
          player.applyAudioConfig(activeConfig)
        }
        player.isMuted = machine.state.isMuted
        if !player.start() {
          machine.sync { $0.isAudioPlaying = false }
        }
        pictureInPicture?.invalidatePlaybackState()
      case .stopAudioPlayback:
        audioRecoveryRetryTask?.cancel()
        audioRecoveryRetryTask = nil
        player.stop()
      case .suspendVideoPipeline:
        videoView?.setPlaybackSuspended(true)
      case .resumeVideoPipeline(let requestKeyframe):
        videoView?.resumeAfterBackground(forceKeyframe: requestKeyframe)
        pictureInPicture?.invalidatePlaybackState()
      case .recoverVideoPipelineAfterPictureInPicture:
        videoView?.recoverAfterPictureInPictureStop(forceSwapchainRebuild: false)
        pictureInPicture?.invalidatePlaybackState()
      case .suppressViewportReconfigurationMask:
        onSuppressViewportReconfigurationMask?()
      case .refreshLauncherAfterForeground:
        onRefreshLauncher?()
      case .requestReconnect(let reason):
        lifecycleLog.notice("Requesting reconnect after foreground: \(reason, privacy: .public)")
        onRequestReconnect?(reason)
      case .startPictureInPicture:
        guard let pictureInPicture else {
          handle(.pictureInPictureFailedToStart)
          continue
        }
        if pictureInPicture.isActive {
          // The system already started it automatically; adopt that instead of starting twice.
          handle(.pictureInPictureBegan)
        } else if !pictureInPicture.start() {
          handle(.pictureInPictureFailedToStart)
        }
      case .stopPictureInPicture:
        pictureInPicture?.stop()
        if machine.state.scene == .active, machine.state.transport.isStreaming {
          videoView?.prepareForForegroundFromPictureInPicture(requestKeyframe: true)
        }
      }
    }
    let actualSessionActive = audioSession.isActive
    let actualPlayerHealthy = player.isPlaybackHealthy
    if machine.state.isAudioSessionActive != actualSessionActive || machine.state.isAudioPlaying != (actualSessionActive && actualPlayerHealthy) {
      // Keep the machine honest when activation or engine start failed (e.g. interruption lock or route change).
      lifecycleLog.debug("Audio state sync: machinePlaying=\(self.machine.state.isAudioPlaying, privacy: .public) session=\(actualSessionActive, privacy: .public) player=\(String(describing: self.player.state), privacy: .public) healthy=\(actualPlayerHealthy, privacy: .public)")
      machine.sync {
        $0.isAudioSessionActive = actualSessionActive
        $0.isAudioPlaying = actualSessionActive && actualPlayerHealthy
      }
    }
    if machine.wantsAudio && !machine.state.isAudioPlaying {
      scheduleAudioRecoveryRetryIfNeeded(reason: "apply-effect-retry")
    } else if machine.state.isAudioPlaying {
      audioRecoveryRetryTask?.cancel()
      audioRecoveryRetryTask = nil
    }
    onAudioFlowChanged?(machine.state.isAudioPlaying)
  }
}
