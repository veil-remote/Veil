import AVFoundation
import os

private let audioSessionLog = Logger(subsystem: "com.veil.client", category: "AudioSession")

public enum AudioSessionInterruptionEvent: Equatable, Sendable {
  case began
  case ended(shouldResume: Bool)
}

/// The slice of `AVAudioSession` the lifecycle needs, behind a protocol so tests never touch the real session.
protocol AudioSessionManaging: AnyObject {
  var isActive: Bool { get }
  var allowMixWithOthers: Bool { get set }
  var actualSampleRate: Double { get }
  var outputLatencySeconds: TimeInterval { get }
  func activateForPlayback() throws
  func deactivate() throws
  var onInterruption: ((AudioSessionInterruptionEvent) -> Void)? { get set }
  var onRouteChange: (() -> Void)? { get set }
  var onMediaServicesWereReset: (() -> Void)? { get set }
}

extension AudioSessionManaging {
  var allowMixWithOthers: Bool {
    get { false }
    set {}
  }

  var actualSampleRate: Double { 48_000 }
  var outputLatencySeconds: TimeInterval { 0.005 }

  var onMediaServicesWereReset: (() -> Void)? {
    get { nil }
    set {}
  }
}

/// Real `AVAudioSession`: `.playback` + `.default` locked to 48 kHz / 5 ms IO buffer so the Mac's sound plays
/// bit-accurately in foreground or background without implicit 44.1 kHz SRC or speech-mode EQ/AGC.
final class SystemAudioSession: AudioSessionManaging, @unchecked Sendable {
  static let preferredSampleRateHz: Double = 48_000
  static let preferredIOBufferDurationSec: TimeInterval = 0.005

  private let session: AVAudioSession
  private let center: NotificationCenter
  private var interruptionToken: NSObjectProtocol?
  private var routeToken: NSObjectProtocol?
  private var mediaResetToken: NSObjectProtocol?

  var allowMixWithOthers: Bool = false
  var onInterruption: ((AudioSessionInterruptionEvent) -> Void)?
  var onRouteChange: (() -> Void)?
  var onMediaServicesWereReset: (() -> Void)?

  init(
    session: AVAudioSession = .sharedInstance(),
    center: NotificationCenter = .default,
    allowMixWithOthers: Bool = false
  ) {
    self.session = session
    self.center = center
    self.allowMixWithOthers = allowMixWithOthers
    observe()
  }

  deinit {
    if let interruptionToken {
      center.removeObserver(interruptionToken)
    }
    if let routeToken {
      center.removeObserver(routeToken)
    }
    if let mediaResetToken {
      center.removeObserver(mediaResetToken)
    }
  }

  var isActive: Bool { activated }

  var actualSampleRate: Double {
    session.sampleRate > 0 ? session.sampleRate : Self.preferredSampleRateHz
  }

  var outputLatencySeconds: TimeInterval {
    max(0, session.outputLatency)
  }

  /// `AVAudioSession` has no public "is active" flag, so the controller tracks what it asked for.
  private var activated = false

  func activateForPlayback() throws {
    let options: AVAudioSession.CategoryOptions = allowMixWithOthers ? [.mixWithOthers] : []
    let needsConfigure = !activated
      || session.category != .playback
      || session.mode != .default
      || session.categoryOptions != options
      || abs(session.preferredSampleRate - Self.preferredSampleRateHz) > 1.0
    if needsConfigure {
      try session.setCategory(.playback, mode: .default, options: options)
      try? session.setPreferredSampleRate(Self.preferredSampleRateHz)
      try? session.setPreferredIOBufferDuration(Self.preferredIOBufferDurationSec)
    }
    try session.setActive(true, options: [])
    activated = true
    audioSessionLog.notice(
      "Audio session active (playback/default, mixWithOthers=\(self.allowMixWithOthers), hwRate=\(Int(self.session.sampleRate.rounded()))Hz, outLatency=\(String(format: "%.1f", self.session.outputLatency * 1000.0), privacy: .public)ms)"
    )
  }

  func deactivate() throws {
    guard activated else { return }
    activated = false
    try session.setActive(false, options: [.notifyOthersOnDeactivation])
    audioSessionLog.notice("Audio session deactivated (notifyOthersOnDeactivation)")
  }

  private func observe() {
    interruptionToken = center.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: session,
      queue: .main
    ) { [weak self] note in
      guard let self else { return }
      guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: raw)
      else { return }
      switch type {
      case .began:
        self.activated = false
        audioSessionLog.notice("Audio interruption began")
        self.onInterruption?(.began)
      case .ended:
        let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
        audioSessionLog.notice("Audio interruption ended shouldResume=\(shouldResume, privacy: .public)")
        self.onInterruption?(.ended(shouldResume: shouldResume))
      @unknown default:
        break
      }
    }

    routeToken = center.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: session,
      queue: .main
    ) { [weak self] note in
      guard let self else { return }
      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
      let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
      audioSessionLog.notice("Audio route changed reason=\(reason.map(String.init(describing:)) ?? "unknown", privacy: .public)")
      self.onRouteChange?()
    }

    mediaResetToken = center.addObserver(
      forName: AVAudioSession.mediaServicesWereResetNotification,
      object: session,
      queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      self.activated = false
      audioSessionLog.error("Audio media services were reset")
      self.onMediaServicesWereReset?()
    }
  }
}

/// Keeps the audio session in the state the lifecycle machine asked for, idempotently and without spamming failures.
final class AudioSessionController {
  private let session: any AudioSessionManaging
  private(set) var isActive = false
  private(set) var activationFailures = 0

  init(session: any AudioSessionManaging = SystemAudioSession()) {
    self.session = session
  }

  /// The system callback, mirrored to `isActive` first: an interruption that begins while we were active means the
  /// system already deactivated us, so `deactivateIfNeeded` must not send a redundant call.
  var onInterruption: ((AudioSessionInterruptionEvent) -> Void)? {
    didSet {
      guard onInterruption != nil else {
        session.onInterruption = nil
        return
      }
      session.onInterruption = { [weak self] event in
        guard let self else { return }
        if case .began = event {
          self.isActive = false
        }
        self.onInterruption?(event)
      }
    }
  }

  var onRouteChange: (() -> Void)? {
    get { session.onRouteChange }
    set { session.onRouteChange = newValue }
  }

  var onMediaServicesWereReset: (() -> Void)? {
    didSet {
      guard onMediaServicesWereReset != nil else {
        session.onMediaServicesWereReset = nil
        return
      }
      session.onMediaServicesWereReset = { [weak self] in
        guard let self else { return }
        self.isActive = false
        self.onMediaServicesWereReset?()
      }
    }
  }

  var allowMixWithOthers: Bool {
    session.allowMixWithOthers
  }

  var actualSampleRate: Double {
    session.actualSampleRate
  }

  var outputLatencySeconds: TimeInterval {
    session.outputLatencySeconds
  }

  func setAllowMixWithOthers(_ allow: Bool) {
    guard session.allowMixWithOthers != allow else { return }
    session.allowMixWithOthers = allow
    if isActive {
      do {
        try session.activateForPlayback()
      } catch {
        audioSessionLog.error("Audio session mix-option update failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  @discardableResult
  func activateIfNeeded(force: Bool = false) -> Bool {
    guard force || !isActive else { return true }
    do {
      try session.activateForPlayback()
      isActive = true
      return true
    } catch {
      isActive = false
      activationFailures += 1
      audioSessionLog.error("Audio session activation failed: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  func deactivateIfNeeded() {
    guard isActive else { return }
    isActive = false
    do {
      try session.deactivate()
    } catch {
      audioSessionLog.error("Audio session deactivation failed: \(error.localizedDescription, privacy: .public)")
    }
  }

}
