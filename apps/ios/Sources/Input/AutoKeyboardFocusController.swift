import CoreGraphics
import Foundation
import GameController
import Observation
import PinnaceProtocol
import UIKit

/// Pure state machine governing automatic soft-keyboard presentation and dismissal
/// in response to macOS `TextInputState` focus changes, blur debounce, manual-dismiss
/// cooldowns, overlay/lock gating, and external hardware keyboard presence.
public struct AutoKeyboardFocusStateMachine: Equatable, Sendable {
  public enum ActivationSource: Equatable, Sendable {
    case none
    case automatic
    case manualWhileFocused
    case manualWhileUnfocused
  }

  public enum AutoKeyboardAction: Equatable, Sendable {
    case none
    case show
    case scheduleHide(delayMs: Int)
    case cancelScheduledHide
    case hideNow
  }

  public enum AutoKeyboardSkipReason: String, Equatable, Sendable {
    case disabledBySetting
    case alreadyHandled
    case notForeground
    case sessionInactive
    case screenLocked
    case overlayPresented
    case hardwareKeyboardConnected
    case manualDismissSuppressed
    case notFocusEvent
    case alreadyVisible
    case alreadyHidden
    case manualKeyboardProtected
  }

  public struct AutoKeyboardFocusContext: Equatable, Sendable {
    public var isEnabled: Bool
    public var isAppForegroundActive: Bool
    public var isSessionStreaming: Bool
    public var isScreenLocked: Bool
    public var isOverlayPresented: Bool
    public var isHardwareKeyboardConnected: Bool
    public var isKeyboardVisible: Bool
    public var textInputState: TextInputState?
    public var eventKind: TextInputEventKind
    public var sequence: UInt64

    public init(
      isEnabled: Bool,
      isAppForegroundActive: Bool,
      isSessionStreaming: Bool,
      isScreenLocked: Bool,
      isOverlayPresented: Bool,
      isHardwareKeyboardConnected: Bool,
      isKeyboardVisible: Bool,
      textInputState: TextInputState?,
      eventKind: TextInputEventKind,
      sequence: UInt64
    ) {
      self.isEnabled = isEnabled
      self.isAppForegroundActive = isAppForegroundActive
      self.isSessionStreaming = isSessionStreaming
      self.isScreenLocked = isScreenLocked
      self.isOverlayPresented = isOverlayPresented
      self.isHardwareKeyboardConnected = isHardwareKeyboardConnected
      self.isKeyboardVisible = isKeyboardVisible
      self.textInputState = textInputState
      self.eventKind = eventKind
      self.sequence = sequence
    }
  }

  public static let defaultBlurDebounceMs: Int = 300
  public static let defaultManualDismissCooldown: TimeInterval = 2.5
  public static let sameFrameTolerance: CGFloat = 0.02

  public let blurDebounceMs: Int
  public let manualDismissCooldown: TimeInterval

  public private(set) var lastHandledSequence: UInt64?
  public private(set) var hasActiveTextFocus: Bool = false
  public private(set) var currentFocusFrame: CGRect?
  public private(set) var suppressedFocusFrame: CGRect?
  public private(set) var manualDismissCooldownUntil: TimeInterval?
  public private(set) var activationSource: ActivationSource = .none
  public private(set) var isBlurHidePending: Bool = false
  public private(set) var lastSkipReason: AutoKeyboardSkipReason?

  public init(
    blurDebounceMs: Int = defaultBlurDebounceMs,
    manualDismissCooldown: TimeInterval = defaultManualDismissCooldown
  ) {
    self.blurDebounceMs = max(0, blurDebounceMs)
    self.manualDismissCooldown = max(0, manualDismissCooldown)
  }

  public mutating func evaluateTextInputEvent(
    _ context: AutoKeyboardFocusContext,
    now: TimeInterval
  ) -> AutoKeyboardAction {
    if let lastHandledSequence, lastHandledSequence == context.sequence {
      lastSkipReason = .alreadyHandled
      return .none
    }
    lastHandledSequence = context.sequence

    switch context.eventKind {
    case .none:
      lastSkipReason = .notFocusEvent
      return .none

    case .moved:
      let hadPendingHide = isBlurHidePending
      isBlurHidePending = false
      if let state = context.textInputState {
        hasActiveTextFocus = true
        currentFocusFrame = state.frame
      }
      lastSkipReason = .notFocusEvent
      return hadPendingHide ? .cancelScheduledHide : .none

    case .focus:
      if let state = context.textInputState {
        return handleFocusEntered(state: state, context: context, now: now)
      } else {
        return handleFocusLeft(context: context)
      }
    }
  }

  public mutating func commitScheduledBlurHide(
    isEnabled: Bool,
    isKeyboardVisible: Bool,
    now: TimeInterval
  ) -> AutoKeyboardAction {
    guard isBlurHidePending else { return .none }
    isBlurHidePending = false

    if !hasActiveTextFocus,
       let cooldownUntil = manualDismissCooldownUntil,
       now >= cooldownUntil
    {
      suppressedFocusFrame = nil
      manualDismissCooldownUntil = nil
    }

    guard isEnabled else {
      lastSkipReason = .disabledBySetting
      return .none
    }
    guard isKeyboardVisible else {
      activationSource = .none
      lastSkipReason = .alreadyHidden
      return .none
    }
    guard !hasActiveTextFocus else {
      return .none
    }
    guard activationSource != .manualWhileUnfocused else {
      lastSkipReason = .manualKeyboardProtected
      return .none
    }

    activationSource = .none
    lastSkipReason = nil
    return .hideNow
  }

  public mutating func noteManualKeyboardShow(hasFocusedTextInput: Bool) {
    isBlurHidePending = false
    suppressedFocusFrame = nil
    manualDismissCooldownUntil = nil
    lastSkipReason = nil
    activationSource = hasFocusedTextInput ? .manualWhileFocused : .manualWhileUnfocused
  }

  public mutating func noteManualKeyboardDismiss(
    currentFocusState: TextInputState?,
    now: TimeInterval
  ) {
    isBlurHidePending = false
    activationSource = .none
    suppressedFocusFrame = currentFocusState?.frame ?? currentFocusFrame
    manualDismissCooldownUntil = now + manualDismissCooldown
  }

  public mutating func noteUserCanvasTap() {
    suppressedFocusFrame = nil
    manualDismissCooldownUntil = nil
  }

  public mutating func noteHardwareKeyboardConnectionChanged(
    connected: Bool,
    isKeyboardVisible: Bool
  ) -> AutoKeyboardAction {
    guard connected, isKeyboardVisible, activationSource == .automatic else {
      return .none
    }
    isBlurHidePending = false
    activationSource = .none
    lastSkipReason = .hardwareKeyboardConnected
    return .hideNow
  }

  public mutating func noteOverlayOrLockBlocked() -> AutoKeyboardAction {
    guard isBlurHidePending else { return .none }
    isBlurHidePending = false
    return .cancelScheduledHide
  }

  public mutating func reset() {
    lastHandledSequence = nil
    hasActiveTextFocus = false
    currentFocusFrame = nil
    suppressedFocusFrame = nil
    manualDismissCooldownUntil = nil
    activationSource = .none
    isBlurHidePending = false
    lastSkipReason = nil
  }

  private mutating func handleFocusEntered(
    state: TextInputState,
    context: AutoKeyboardFocusContext,
    now: TimeInterval
  ) -> AutoKeyboardAction {
    let hadPendingHide = isBlurHidePending
    isBlurHidePending = false

    let wasAlreadyFocused = hasActiveTextFocus
    let isSuppressed = evaluateManualDismissSuppression(
      for: state.frame,
      wasAlreadyFocused: wasAlreadyFocused,
      now: now
    )

    hasActiveTextFocus = true
    currentFocusFrame = state.frame

    guard context.isEnabled else {
      lastSkipReason = .disabledBySetting
      return hadPendingHide ? .cancelScheduledHide : .none
    }
    guard context.isAppForegroundActive else {
      lastSkipReason = .notForeground
      return hadPendingHide ? .cancelScheduledHide : .none
    }
    guard context.isSessionStreaming else {
      lastSkipReason = .sessionInactive
      return hadPendingHide ? .cancelScheduledHide : .none
    }
    guard !context.isScreenLocked else {
      lastSkipReason = .screenLocked
      return hadPendingHide ? .cancelScheduledHide : .none
    }
    guard !context.isOverlayPresented else {
      lastSkipReason = .overlayPresented
      return hadPendingHide ? .cancelScheduledHide : .none
    }
    guard !context.isHardwareKeyboardConnected else {
      lastSkipReason = .hardwareKeyboardConnected
      return hadPendingHide ? .cancelScheduledHide : .none
    }
    guard !isSuppressed else {
      lastSkipReason = .manualDismissSuppressed
      return hadPendingHide ? .cancelScheduledHide : .none
    }
    guard !context.isKeyboardVisible else {
      lastSkipReason = .alreadyVisible
      return hadPendingHide ? .cancelScheduledHide : .none
    }

    activationSource = .automatic
    lastSkipReason = nil
    return .show
  }

  private mutating func handleFocusLeft(context: AutoKeyboardFocusContext) -> AutoKeyboardAction {
    hasActiveTextFocus = false
    currentFocusFrame = nil

    guard context.isEnabled else {
      isBlurHidePending = false
      lastSkipReason = .disabledBySetting
      return .none
    }
    guard context.isKeyboardVisible else {
      isBlurHidePending = false
      activationSource = .none
      lastSkipReason = .alreadyHidden
      return .none
    }
    guard activationSource != .manualWhileUnfocused else {
      isBlurHidePending = false
      lastSkipReason = .manualKeyboardProtected
      return .none
    }

    isBlurHidePending = true
    lastSkipReason = nil
    return .scheduleHide(delayMs: blurDebounceMs)
  }

  private mutating func evaluateManualDismissSuppression(
    for nextFrame: CGRect,
    wasAlreadyFocused: Bool,
    now: TimeInterval
  ) -> Bool {
    guard let suppressedFocusFrame else { return false }

    // Switching to a genuinely different input field lifts suppression immediately.
    guard Self.framesApproximatelyEqual(suppressedFocusFrame, nextFrame, tolerance: Self.sameFrameTolerance) else {
      self.suppressedFocusFrame = nil
      self.manualDismissCooldownUntil = nil
      return false
    }

    let inCooldown = manualDismissCooldownUntil.map { now < $0 } ?? false
    if wasAlreadyFocused || inCooldown {
      return true
    }

    // Focus previously left and cooldown has elapsed; allow auto-show again.
    self.suppressedFocusFrame = nil
    self.manualDismissCooldownUntil = nil
    return false
  }

  public static func framesApproximatelyEqual(
    _ lhs: CGRect,
    _ rhs: CGRect,
    tolerance: CGFloat = sameFrameTolerance
  ) -> Bool {
    abs(lhs.minX - rhs.minX) <= tolerance
      && abs(lhs.minY - rhs.minY) <= tolerance
      && abs(lhs.width - rhs.width) <= tolerance
      && abs(lhs.height - rhs.height) <= tolerance
  }
}

/// Thread-safe `NotificationCenter` observer token holder compatible with Swift 6 nonisolated `deinit`.
private final class KeyboardObserverTokenBag: @unchecked Sendable {
  private let lock = NSLock()
  private var tokens: [NSObjectProtocol] = []

  func replace(_ newTokens: [NSObjectProtocol]) {
    let oldTokens = lock.withLock { () -> [NSObjectProtocol] in
      let old = tokens
      tokens = newTokens
      return old
    }
    for token in oldTokens {
      NotificationCenter.default.removeObserver(token)
    }
  }

  func removeAll() {
    replace([])
  }

  deinit {
    let existing = lock.withLock { () -> [NSObjectProtocol] in
      let old = tokens
      tokens = []
      return old
    }
    for token in existing {
      NotificationCenter.default.removeObserver(token)
    }
  }
}

/// Coordinates A3 automatic soft-keyboard raising/dismissing, blur debouncing,
/// manual-dismiss cooldown, and external hardware keyboard detection.
@MainActor
@Observable
public final class AutoKeyboardFocusController {
  public private(set) var isHardwareKeyboardConnected: Bool

  @ObservationIgnored
  private var stateMachine = AutoKeyboardFocusStateMachine()
  @ObservationIgnored
  private var blurDebounceTask: Task<Void, Never>?
  @ObservationIgnored
  private var latestKeyboardVisible: Bool = false
  @ObservationIgnored
  private var latestEnabled: Bool = true
  @ObservationIgnored
  private var expectedProgrammaticVisibility: Bool?
  @ObservationIgnored
  private var programmaticVisibilityExpiryTask: Task<Void, Never>?
  @ObservationIgnored
  private var isProgrammaticAutoDismissPending: Bool = false
  @ObservationIgnored
  private nonisolated let observerBag = KeyboardObserverTokenBag()

  @ObservationIgnored
  public private(set) var isProgrammaticKeyboardChangeInFlight: Bool = false

  @ObservationIgnored
  public var onRequestSetKeyboardVisible: ((Bool) -> Void)?
  @ObservationIgnored
  public var onRequestHardwareFocusResponder: (() -> Void)?

  public init() {
    self.isHardwareKeyboardConnected = (GCKeyboard.coalesced != nil)
    observeHardwareKeyboardNotifications()
  }

  deinit {
    observerBag.removeAll()
  }

  public func handleTextInputEvent(
    isEnabled: Bool,
    isAppForegroundActive: Bool,
    isSessionStreaming: Bool,
    isScreenLocked: Bool,
    isOverlayPresented: Bool,
    isKeyboardVisible: Bool,
    textInputState: TextInputState?,
    eventKind: TextInputEventKind,
    sequence: UInt64
  ) {
    latestEnabled = isEnabled
    latestKeyboardVisible = isKeyboardVisible

    let context = AutoKeyboardFocusStateMachine.AutoKeyboardFocusContext(
      isEnabled: isEnabled,
      isAppForegroundActive: isAppForegroundActive,
      isSessionStreaming: isSessionStreaming,
      isScreenLocked: isScreenLocked,
      isOverlayPresented: isOverlayPresented,
      isHardwareKeyboardConnected: isHardwareKeyboardConnected,
      isKeyboardVisible: isKeyboardVisible,
      textInputState: textInputState,
      eventKind: eventKind,
      sequence: sequence
    )

    let action = stateMachine.evaluateTextInputEvent(context, now: CACurrentMediaTime())
    apply(action: action, currentlyVisible: isKeyboardVisible)

    // Keep first-responder focus ready for hardware keyboard typing without popping soft keyboard.
    if isHardwareKeyboardConnected,
       eventKind == .focus,
       textInputState != nil,
       isAppForegroundActive,
       isSessionStreaming,
       !isScreenLocked,
       !isOverlayPresented
    {
      onRequestHardwareFocusResponder?()
    }
  }

  public func noteManualKeyboardShow(hasFocusedTextInput: Bool) {
    cancelBlurDebounce()
    expectedProgrammaticVisibility = nil
    programmaticVisibilityExpiryTask?.cancel()
    programmaticVisibilityExpiryTask = nil
    isProgrammaticAutoDismissPending = false
    latestKeyboardVisible = true
    stateMachine.noteManualKeyboardShow(hasFocusedTextInput: hasFocusedTextInput)
  }

  public func noteManualKeyboardDismiss(currentFocusState: TextInputState?) {
    cancelBlurDebounce()
    expectedProgrammaticVisibility = nil
    programmaticVisibilityExpiryTask?.cancel()
    programmaticVisibilityExpiryTask = nil
    isProgrammaticAutoDismissPending = false
    latestKeyboardVisible = false
    stateMachine.noteManualKeyboardDismiss(currentFocusState: currentFocusState, now: CACurrentMediaTime())
  }

  public func noteUserCanvasTap() {
    stateMachine.noteUserCanvasTap()
  }

  public func noteOverlayOrLockChanged(isBlocked: Bool, isKeyboardVisible: Bool) {
    latestKeyboardVisible = isKeyboardVisible
    guard isBlocked else { return }
    let action = stateMachine.noteOverlayOrLockBlocked()
    if action == .cancelScheduledHide {
      cancelBlurDebounce()
    }
  }

  /// Consumes a matching programmatic SwiftUI `.onChange(of: isKeyboardVisible)` transition so it is not misread as manual.
  public func consumeExpectedProgrammaticVisibility(_ newValue: Bool) -> Bool {
    if isProgrammaticKeyboardChangeInFlight {
      expectedProgrammaticVisibility = nil
      programmaticVisibilityExpiryTask?.cancel()
      programmaticVisibilityExpiryTask = nil
      return true
    }
    guard let expected = expectedProgrammaticVisibility, expected == newValue else {
      return false
    }
    expectedProgrammaticVisibility = nil
    programmaticVisibilityExpiryTask?.cancel()
    programmaticVisibilityExpiryTask = nil
    return true
  }

  /// Returns `true` when the latest keyboard dismissal was triggered automatically by Mac focus blur.
  public func consumeProgrammaticAutoDismissFlag() -> Bool {
    let pending = isProgrammaticAutoDismissPending
    isProgrammaticAutoDismissPending = false
    return pending
  }

  public func reset() {
    cancelBlurDebounce()
    programmaticVisibilityExpiryTask?.cancel()
    programmaticVisibilityExpiryTask = nil
    expectedProgrammaticVisibility = nil
    isProgrammaticAutoDismissPending = false
    isProgrammaticKeyboardChangeInFlight = false
    latestKeyboardVisible = false
    stateMachine.reset()
  }

  private func observeHardwareKeyboardNotifications() {
    let center = NotificationCenter.default
    let connectToken = center.addObserver(
      forName: .GCKeyboardDidConnect,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.refreshHardwareKeyboardPresence()
      }
    }
    let disconnectToken = center.addObserver(
      forName: .GCKeyboardDidDisconnect,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.refreshHardwareKeyboardPresence()
      }
    }
    observerBag.replace([connectToken, disconnectToken])
  }

  private func refreshHardwareKeyboardPresence() {
    let connected = (GCKeyboard.coalesced != nil)
    guard connected != isHardwareKeyboardConnected else { return }
    isHardwareKeyboardConnected = connected
    let action = stateMachine.noteHardwareKeyboardConnectionChanged(
      connected: connected,
      isKeyboardVisible: latestKeyboardVisible
    )
    apply(action: action, currentlyVisible: latestKeyboardVisible)
  }

  private func apply(action: AutoKeyboardFocusStateMachine.AutoKeyboardAction, currentlyVisible: Bool) {
    switch action {
    case .none:
      break
    case .cancelScheduledHide:
      cancelBlurDebounce()
    case .show:
      cancelBlurDebounce()
      triggerProgrammaticVisibility(true, currentlyVisible: currentlyVisible, isBlurAutoDismiss: false)
    case .scheduleHide(let delayMs):
      scheduleBlurHide(delayMs: delayMs)
    case .hideNow:
      cancelBlurDebounce()
      triggerProgrammaticVisibility(false, currentlyVisible: currentlyVisible, isBlurAutoDismiss: true)
    }
  }

  private func scheduleBlurHide(delayMs: Int) {
    cancelBlurDebounce()
    blurDebounceTask = Task { @MainActor [weak self] in
      if delayMs > 0 {
        try? await Task.sleep(for: .milliseconds(delayMs))
      }
      guard !Task.isCancelled, let self else { return }
      self.blurDebounceTask = nil
      let action = self.stateMachine.commitScheduledBlurHide(
        isEnabled: self.latestEnabled,
        isKeyboardVisible: self.latestKeyboardVisible,
        now: CACurrentMediaTime()
      )
      if action == .hideNow {
        self.triggerProgrammaticVisibility(
          false,
          currentlyVisible: self.latestKeyboardVisible,
          isBlurAutoDismiss: true
        )
      }
    }
  }

  private func cancelBlurDebounce() {
    blurDebounceTask?.cancel()
    blurDebounceTask = nil
  }

  private func triggerProgrammaticVisibility(
    _ visible: Bool,
    currentlyVisible: Bool,
    isBlurAutoDismiss: Bool
  ) {
    guard currentlyVisible != visible else { return }
    latestKeyboardVisible = visible
    isProgrammaticAutoDismissPending = isBlurAutoDismiss && !visible
    expectedProgrammaticVisibility = visible
    programmaticVisibilityExpiryTask?.cancel()
    programmaticVisibilityExpiryTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(450))
      guard !Task.isCancelled, let self else { return }
      if self.expectedProgrammaticVisibility == visible {
        self.expectedProgrammaticVisibility = nil
      }
      if isBlurAutoDismiss && !visible {
        self.isProgrammaticAutoDismissPending = false
      }
    }
    isProgrammaticKeyboardChangeInFlight = true
    onRequestSetKeyboardVisible?(visible)
    isProgrammaticKeyboardChangeInFlight = false
  }
}
