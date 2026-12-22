import Foundation

/// Coarse mirror of the `UIScene` activation phase (the three phases iOS actually reports).
public enum SessionScenePhase: String, Sendable, Equatable, CaseIterable {
  case active
  case inactive
  case background
}

/// Coarse classification of `PinnaceSessionClient.State` — only the distinctions the lifecycle machine needs.
public enum SessionTransportPhase: String, Sendable, Equatable, CaseIterable {
  case idle
  case connecting
  case streaming
  case reconnecting
  case failed

  public init(state: PinnaceSessionClient.State) {
    switch state {
    case .idle: self = .idle
    case .connecting, .awaitingCodeEntry, .verifyingCode, .awaitingPassword, .verifyingPassword,
         .startingSession: self = .connecting
    case .streaming, .reconfiguring: self = .streaming
    case .reconnecting: self = .reconnecting
    case .failed: self = .failed
    }
  }

  /// Whether the host is actively sending a Mac screen (and therefore may legitimately send sound).
  public var isStreaming: Bool { self == .streaming }
}

/// Side effects the coordinator performs for a lifecycle transition. Pure values, so every transition is testable
/// without a scene, an audio session or a decoder.
public enum SessionLifecycleEffect: Sendable, Equatable {
  /// Configure + activate the `AVAudioSession` for background `.playback`.
  case activateAudioSession
  /// Deactivate the audio session with `.notifyOthersOnDeactivation` so other apps get their audio back.
  case deactivateAudioSession
  case startAudioPlayback
  case stopAudioPlayback
  /// Stop submitting frames to the hardware decoder while iOS cannot present them (background).
  case suspendVideoPipeline
  /// Resume submissions; a keyframe is required because the parser was rewound.
  case resumeVideoPipeline(requestKeyframe: Bool)
  /// Rebuild/flush the inline display swapchain once AVKit finishes handing back the PiP layer.
  case recoverVideoPipelineAfterPictureInPicture
  /// Guarantee a foreground transition never flashes the "正在调整画面…" mask.
  case suppressViewportReconfigurationMask
  /// Re-poll the window list: it may have changed while the app was suspended.
  case refreshLauncherAfterForeground
  case requestReconnect(reason: String)
  /// Show (or keep showing) the session in a Picture in Picture floating window.
  case startPictureInPicture
  /// Dismiss the floating window: the session view is back, or the session is over.
  case stopPictureInPicture
}

public enum SessionLifecycleEvent: Sendable, Equatable {
  case scenePhaseChanged(SessionScenePhase)
  case transportChanged(SessionTransportPhase)
  case audioPreferenceChanged(enabled: Bool)
  case muteChanged(Bool)
  case audioInterruptionBegan
  case audioInterruptionEnded(shouldResume: Bool)
  case audioRouteChanged
  case audioMediaServicesWereReset
  /// The receive loop died while the app was in the background; recovery is deferred until the next activation.
  case connectionLostInBackground
  case sessionTeardown
  /// AVKit began transitioning into PiP (e.g. automatic inline-to-PiP before `didEnterBackground`).
  case pictureInPictureWillStart
  /// The floating window appeared/disappeared. `restored` is true when the user asked for the full-screen session.
  case pictureInPictureBegan
  /// AVKit began dismissing the floating window (either via restore button, app activation, or close button).
  case pictureInPictureWillStop
  case pictureInPictureEnded(restored: Bool)
  /// AVKit finished stopping PiP and returned the display layer to inline presentation.
  case pictureInPictureDidFinishStopping
  /// `AVPictureInPictureController.isPictureInPicturePossible` flipped.
  case pictureInPicturePossibleChanged(Bool)
  /// The user's "automatic Picture in Picture" preference changed.
  case autoPictureInPictureChanged(enabled: Bool)
  /// The controller refused to start (simulator, no layer frame, entitlement): fall back to a plain background.
  case pictureInPictureFailedToStart
  /// The canvas rebuilt its PiP controller after swapping the display layer; adopt live flags and resync video/audio.
  case pictureInPictureControllerReplaced(isActive: Bool, isStopping: Bool, isPossible: Bool)
}

/// Pure Active ↔ Inactive ↔ Background state machine for a streaming session.
///
/// Invariants it encodes:
/// * Backgrounding never tears the connection down; it only pauses the video pipeline and, when Mac audio is wanted,
///   keeps the `.playback` audio session alive so sound keeps flowing.
/// * The audio session is only active while a session is streaming, audio is enabled and not muted, and no
///   interruption is in progress — no silent background-audio entitlement hogging.
/// * Coming back to the foreground always resumes the video pipeline with a keyframe request, always suppresses the
///   reconfiguration mask, and re-polls the window list.
/// * A connection lost while backgrounded is remembered and repaired on the next activation.
public struct SessionLifecycleMachine: Sendable, Equatable {
  public struct State: Sendable, Equatable {
    public var scene: SessionScenePhase = .active
    public var transport: SessionTransportPhase = .idle
    public var isAudioEnabled: Bool = true
    public var isMuted: Bool = false
    public var isAudioInterrupted: Bool = false
    /// Audio playback stays off after an interruption another app caused, until something re-arms it.
    public var suppressAutoResume: Bool = false
    public var isVideoSuspended: Bool = false
    public var isAudioSessionActive: Bool = false
    public var isAudioPlaying: Bool = false
    public var lostConnectionInBackground: Bool = false
    /// The floating window is on screen.
    public var isPiPActive: Bool = false
    /// A start was requested and has not been answered yet.
    public var isPiPPendingStart: Bool = false
    /// A stop transition is already in flight inside AVKit.
    public var isPiPStopping: Bool = false
    /// User tapped PiP "restore UI" while AVKit is returning control to the app before scene becomes active.
    public var isPiPRestoring: Bool = false
    /// `AVPictureInPictureController.isPictureInPicturePossible`.
    public var isPiPPossible: Bool = false
    /// User preference: backgrounding shrinks the session into the floating window.
    public var isPiPAutoStartEnabled: Bool = true
    /// The live session is inside the floating window while the app itself is backgrounded.
    public var isPiPActiveInBackground: Bool { isPiPActive && scene != .active }

    public init() {}
  }

  public private(set) var state = State()

  public init(initial: State = State()) {
    self.state = initial
  }

  /// Seeds observed facts (transport, mute preference) without generating effects; used when a coordinator attaches
  /// mid-session or the user flips the settings toggle.
  public mutating func sync(_ mutate: (inout State) -> Void) {
    mutate(&state)
  }

  /// Whether the Mac's audio should be flowing right now.
  public var wantsAudio: Bool {
    state.isAudioEnabled
      && !state.isMuted
      && !state.isAudioInterrupted
      && !state.suppressAutoResume
      && state.transport.isStreaming
  }

  /// Whether the session transport must survive backgrounding (i.e. we have a reason to keep the app awake).
  public var keepsSessionInBackground: Bool {
    state.scene == .background && (wantsAudio || state.isPiPActive || state.isPiPPendingStart || state.isPiPRestoring)
  }

  /// Whether decoded frames must keep flowing into the display layer right now.
  ///
  /// Backgrounded PiP (and in-flight restore UI) must NOT stop the pipeline: the floating window is fed by the very
  /// same layer, and `.inactive` (App Switcher / Control Center / transition phase) must also keep frames alive.
  public var wantsVideoPipeline: Bool {
    state.transport.isStreaming
      && (state.scene != .background || state.isPiPActive || state.isPiPPendingStart || state.isPiPRestoring)
  }

  public mutating func handle(_ event: SessionLifecycleEvent) -> [SessionLifecycleEffect] {
    var effects: [SessionLifecycleEffect] = []

    switch event {
    case .scenePhaseChanged(let phase):
      handleScenePhase(phase, effects: &effects)

    case .transportChanged(let phase):
      state.transport = phase
      if phase.isStreaming || phase == .idle || phase == .failed {
        state.lostConnectionInBackground = false
      }
      if !phase.isStreaming {
        state.isPiPPendingStart = false
        state.isPiPRestoring = false
        if state.isPiPActive {
          state.isPiPActive = false
          state.isPiPStopping = true
          effects.append(.stopPictureInPicture)
        }
      }
      syncVideo(effects: &effects)
      syncAudio(effects: &effects)

    case .pictureInPictureWillStart:
      state.isPiPPendingStart = true
      state.isPiPStopping = false
      state.isPiPRestoring = false
      syncVideo(effects: &effects)

    case .pictureInPictureBegan:
      state.isPiPActive = true
      state.isPiPPendingStart = false
      state.isPiPStopping = false
      state.isPiPRestoring = false
      syncVideo(effects: &effects)

    case .pictureInPictureWillStop:
      state.isPiPStopping = true

    case .pictureInPictureEnded(let restored):
      state.isPiPActive = false
      state.isPiPPendingStart = false
      if restored {
        state.isPiPRestoring = true
        state.isAudioInterrupted = false
        state.suppressAutoResume = false
        // Snapping back to the inline view must not look like a display reconfiguration.
        effects.append(.suppressViewportReconfigurationMask)
      }
      syncVideo(effects: &effects)
      syncAudio(effects: &effects)

    case .pictureInPictureDidFinishStopping:
      state.isPiPActive = false
      state.isPiPPendingStart = false
      state.isPiPStopping = false
      state.isPiPRestoring = false
      syncVideo(effects: &effects)
      syncAudio(effects: &effects)
      if state.scene != .background, state.transport.isStreaming {
        effects.append(.suppressViewportReconfigurationMask)
        effects.append(.recoverVideoPipelineAfterPictureInPicture)
      }

    case .pictureInPicturePossibleChanged(let possible):
      state.isPiPPossible = possible
      if possible {
        requestAutoPictureInPictureIfNeeded(effects: &effects)
        // Before the floating window is up, the inline pipeline may already be suspended; the frames have to
        // start flowing again the moment it becomes possible, otherwise the window opens on a frozen picture.
        syncVideo(effects: &effects)
      }

    case .autoPictureInPictureChanged(let enabled):
      state.isPiPAutoStartEnabled = enabled
      if enabled {
        requestAutoPictureInPictureIfNeeded(effects: &effects)
      }

    case .pictureInPictureFailedToStart:
      state.isPiPPendingStart = false
      state.isPiPActive = false
      state.isPiPStopping = false
      state.isPiPRestoring = false
      syncVideo(effects: &effects)

    case .pictureInPictureControllerReplaced(let isActive, let isStopping, let isPossible):
      state.isPiPActive = isActive
      state.isPiPPendingStart = false
      state.isPiPStopping = isStopping
      state.isPiPRestoring = false
      state.isPiPPossible = isPossible
      syncVideo(effects: &effects)
      syncAudio(effects: &effects)

    case .audioPreferenceChanged(let enabled):
      state.isAudioEnabled = enabled
      state.suppressAutoResume = false
      syncAudio(effects: &effects)

    case .muteChanged(let muted):
      state.isMuted = muted
      state.suppressAutoResume = false
      syncAudio(effects: &effects)

    case .audioInterruptionBegan:
      state.isAudioInterrupted = true
      syncAudio(effects: &effects)

    case .audioInterruptionEnded(let shouldResume):
      state.isAudioInterrupted = false
      // The system says another app owns the audio session now: stay silent until the user acts.
      state.suppressAutoResume = !shouldResume
      syncAudio(effects: &effects)

    case .audioRouteChanged:
      // A new output route dropped the engine; restart it when audio should be playing.
      if state.isAudioPlaying {
        state.isAudioPlaying = false
        effects.append(.stopAudioPlayback)
      }
      syncAudio(effects: &effects)

    case .audioMediaServicesWereReset:
      state.isAudioSessionActive = false
      state.isAudioPlaying = false
      state.isAudioInterrupted = false
      state.suppressAutoResume = false
      effects.append(.stopAudioPlayback)
      syncAudio(effects: &effects)

    case .connectionLostInBackground:
      state.transport = .reconnecting
      if state.scene == .active {
        effects.append(.requestReconnect(reason: "connection-lost"))
      } else {
        state.lostConnectionInBackground = true
      }
      syncAudio(effects: &effects)

    case .sessionTeardown:
      state.transport = .idle
      state.lostConnectionInBackground = false
      state.isPiPPendingStart = false
      state.isPiPRestoring = false
      if state.isPiPActive {
        state.isPiPActive = false
        state.isPiPStopping = true
        effects.append(.stopPictureInPicture)
      }
      syncVideo(effects: &effects)
      syncAudio(effects: &effects)
    }

    return effects
  }

  private mutating func handleScenePhase(_ phase: SessionScenePhase, effects: inout [SessionLifecycleEffect]) {
    let previous = state.scene
    guard phase != previous else { return }
    state.scene = phase

    switch phase {
    case .background:
      // Ask for the floating window first: if it starts, the pipeline keeps running behind it.
      requestAutoPictureInPictureIfNeeded(effects: &effects)
      syncVideo(effects: &effects)
      syncAudio(effects: &effects)

    case .inactive:
      // App switcher, Control Center, an incoming call banner: nothing about the session changes.
      syncAudio(effects: &effects)

    case .active:
      state.isAudioInterrupted = false
      state.suppressAutoResume = false
      state.isPiPRestoring = false
      if state.isPiPActive || state.isPiPPendingStart {
        // The inline session is on screen again: drop the floating window instead of showing the stream twice.
        state.isPiPActive = false
        state.isPiPPendingStart = false
        if !state.isPiPStopping {
          state.isPiPStopping = true
          effects.append(.stopPictureInPicture)
        }
      }
      syncVideo(effects: &effects)
      effects.append(.suppressViewportReconfigurationMask)
      syncAudio(effects: &effects)
      if state.transport.isStreaming {
        effects.append(.refreshLauncherAfterForeground)
      }
      if state.lostConnectionInBackground {
        state.lostConnectionInBackground = false
        effects.append(.requestReconnect(reason: "connection-lost-in-background"))
      } else if state.transport == .reconnecting, previous == .background {
        effects.append(.requestReconnect(reason: "reconnect-interrupted"))
      }
    }
  }

  /// Asks for the floating window when the app is backgrounded, the session is streaming and the user allows it.
  private mutating func requestAutoPictureInPictureIfNeeded(effects: inout [SessionLifecycleEffect]) {
    guard state.scene == .background,
          state.transport.isStreaming,
          state.isPiPAutoStartEnabled,
          state.isPiPPossible,
          !state.isPiPActive,
          !state.isPiPPendingStart
    else { return }
    state.isPiPPendingStart = true
    effects.append(.startPictureInPicture)
  }

  /// Drives the video pipeline towards `wantsVideoPipeline`, emitting only the transitions to apply.
  private mutating func syncVideo(effects: inout [SessionLifecycleEffect]) {
    let wanted = wantsVideoPipeline
    guard (!wanted) != state.isVideoSuspended else { return }
    state.isVideoSuspended = !wanted
    effects.append(wanted ? .resumeVideoPipeline(requestKeyframe: true) : .suspendVideoPipeline)
  }

  /// Drives audio session + playback towards `wantsAudio`, emitting only the transitions the coordinator must apply.
  private mutating func syncAudio(effects: inout [SessionLifecycleEffect]) {
    let wanted = wantsAudio
    if wanted != state.isAudioSessionActive {
      state.isAudioSessionActive = wanted
      effects.append(wanted ? .activateAudioSession : .deactivateAudioSession)
    }
    if wanted != state.isAudioPlaying {
      state.isAudioPlaying = wanted
      effects.append(wanted ? .startAudioPlayback : .stopAudioPlayback)
    }
  }
}
