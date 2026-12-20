import AVKit
import Observation

/// Observable mirror of the session's Picture in Picture state, plus the user's "automatic Picture in Picture"
/// preference.
///
/// The Control Center popover reads this instead of reaching into the UIKit canvas: the canvas owns exactly one display
/// layer, so there is exactly one PiP controller, and `SessionLifecycleCoordinator` is the only writer of the state
/// pushed in here. Requests travel back out through the closures, which keeps this object trivially testable.
@MainActor
@Observable
public final class PictureInPicturePresenter {
  public static let shared = PictureInPicturePresenter()

  static let autoStartDefaultsKey = "veil.session.autoPictureInPicture"

  /// Whether this device/OS supports sample-buffer Picture in Picture at all.
  public private(set) var isSupported: Bool
  /// Whether a PiP window could start right now (a frame has been enqueued, the session is streaming).
  public private(set) var isPossible = false
  /// Whether the floating window is on screen.
  public private(set) var isActive = false
  /// Whether PiP 1fps power-saving throttle is currently active.
  public private(set) var isPowerSavingActive = false
  /// Last failure reported by AVKit, for a toast.
  public private(set) var lastFailureMessage: String?

  /// Whether backgrounding the app shrinks the session into the floating window on its own.
  public var isAutoStartEnabled: Bool {
    didSet {
      guard isAutoStartEnabled != oldValue else { return }
      defaults.set(isAutoStartEnabled, forKey: Self.autoStartDefaultsKey)
      onAutoStartPreferenceChanged?(isAutoStartEnabled)
    }
  }

  /// The user flipped the switch; the coordinator pushes it into the controller and the machine.
  @ObservationIgnored public var onAutoStartPreferenceChanged: ((Bool) -> Void)?
  /// The user tapped "画中画"; the coordinator presents the floating window.
  @ObservationIgnored public var onStartRequested: (() -> Bool)?
  /// The user asked to leave Picture in Picture.
  @ObservationIgnored public var onStopRequested: (() -> Void)?

  @ObservationIgnored private let defaults: UserDefaults

  public init(
    defaults: UserDefaults = .standard,
    isSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
  ) {
    self.defaults = defaults
    self.isSupported = isSupported
    if defaults.object(forKey: Self.autoStartDefaultsKey) == nil {
      self.isAutoStartEnabled = true
    } else {
      self.isAutoStartEnabled = defaults.bool(forKey: Self.autoStartDefaultsKey)
    }
  }

  /// `true` when the Control Center button should be tappable.
  public var canStart: Bool { isSupported && isPossible && !isActive }

  /// Human-readable state for the Control Center row.
  public var statusText: String {
    guard isSupported else { return "此设备不支持画中画" }
    if isActive { return "画中画播放中" }
    return isPossible ? "可进入画中画" : "连接并出帧后可用"
  }

  /// The compact detail the Control Center action row shows next to the title.
  public var popoverDetailText: String {
    if isActive { return "播放中" }
    guard isSupported else { return "此设备不支持" }
    return isPossible ? "进入" : "出帧后可用"
  }

  // MARK: - State pushed in by the coordinator

  func apply(supported: Bool) {
    isSupported = supported
  }

  func apply(possible: Bool) {
    isPossible = possible
  }

  func apply(active: Bool) {
    isActive = active
    if !active {
      isPowerSavingActive = false
      lastFailureMessage = nil
    }
  }

  func apply(powerSaving: Bool) {
    isPowerSavingActive = powerSaving
  }

  func apply(failure message: String) {
    isActive = false
    isPowerSavingActive = false
    lastFailureMessage = message
  }

  // MARK: - Requests out to the coordinator

  @discardableResult
  public func start() -> Bool {
    guard canStart else { return false }
    return onStartRequested?() ?? false
  }

  public func stop() {
    guard isActive else { return }
    onStopRequested?()
  }
}
