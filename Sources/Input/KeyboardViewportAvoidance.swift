import CoreGraphics
import Foundation
import PinnaceProtocol

/// Classifies the host protocol event that produced a `TextInputState` update.
public enum TextInputEventKind: Equatable, Sendable {
  case none
  case focus
  case moved
}

/// Recent direct touch/pointer tap on the video canvas used as Tier-3 keyboard avoidance fallback
/// when an app (e.g. Electron / QQ) does not expose valid Accessibility caret or frame rects.
public struct RecentCanvasTap: Equatable, Sendable {
  public let normalizedPoint: CGPoint
  public let timestamp: TimeInterval

  public init(normalizedPoint: CGPoint, timestamp: TimeInterval) {
    self.normalizedPoint = CGPoint(
      x: min(max(normalizedPoint.x, 0), 1),
      y: min(max(normalizedPoint.y, 0), 1)
    )
    self.timestamp = timestamp
  }
}

/// Identifies which of the three priority layers supplied the focus anchor for keyboard avoidance.
public enum KeyboardAvoidanceFocusSource: Equatable, Sendable {
  case caret(normalizedRect: CGRect)
  case frame(normalizedRect: CGRect)
  case recentTap(normalizedPoint: CGPoint)
  case none
}

/// Pure geometric output of a keyboard avoidance calculation in root view coordinates.
public struct KeyboardAvoidanceResult: Equatable, Sendable {
  /// Vertical translation (`<= 0`) applied to the local video surface so focus sits clear above the keyboard.
  public let offsetY: CGFloat
  /// Maximum upward lift (`>= 0`) allowed for the current viewport and keyboard overlap.
  public let maxAllowedLift: CGFloat
  /// Unshifted bottom Y of the focused caret/frame/tap in root view coordinates, if known.
  public let focusBottomY: CGFloat?
  /// Safe bottom Y line above the keyboard + accessory bar (`keyboardTopY - breathingMargin`).
  public let visibleBottomY: CGFloat
  /// Priority layer that resolved the focus anchor.
  public let focusSource: KeyboardAvoidanceFocusSource

  public init(
    offsetY: CGFloat,
    maxAllowedLift: CGFloat,
    focusBottomY: CGFloat?,
    visibleBottomY: CGFloat,
    focusSource: KeyboardAvoidanceFocusSource
  ) {
    self.offsetY = offsetY
    self.maxAllowedLift = maxAllowedLift
    self.focusBottomY = focusBottomY
    self.visibleBottomY = visibleBottomY
    self.focusSource = focusSource
  }
}

/// Pure, deterministic calculator for Veil's keyboard avoidance & caret-following vertical lift.
///
/// Protocol coordinate system (verified from `PinnaceHost/Session/FrontAppFeed.swift` & `PinnaceProtocol/Models/TextInput.swift`):
/// - `TextInputState.frame` and `TextInputState.caret` are normalized `[0, 1] × [0, 1]` fractions of the
///   streamed display width and height with top-left origin (`y = 0` top, `y = 1` bottom).
/// - `caret.width` may legitimately be `0` (vertical insertion beam) as long as `caret.height > 0`.
public enum KeyboardViewportAvoidanceCalculator {
  /// Breathing room kept between the bottom of the focused caret/input and the top edge of `InputAccessoryBar`.
  public static let defaultBreathingMargin: CGFloat = 18
  /// Freshness window for Tier-3 recent canvas tap fallback when opening the keyboard without Accessibility rects.
  public static let defaultRecentTapMaxAge: TimeInterval = 5.0
  /// Extra vertical padding below a Tier-3 tap point so the full bottom half of the tapped input line stays visible.
  public static let defaultFallbackTapBottomPadding: CGFloat = 16
  /// Normalized height threshold above which a `frame`-only text input (no `caret`) is treated as a tall multiline editor.
  public static let defaultLargeFrameHeightThreshold: CGFloat = 0.35
  /// Normalized vertical line padding below a recent tap inside a tall multiline `frame`.
  public static let defaultLargeFrameLinePaddingFraction: CGFloat = 0.04
  /// Minimum vertical height of rendered video kept visible below `videoContainerFrame.minY`.
  public static let minVisibleVideoHeight: CGFloat = 44

  public static func isValidCaret(_ rect: CGRect?) -> Bool {
    guard let rect else { return false }
    guard rect.origin.x.isFinite, rect.origin.y.isFinite,
          rect.size.width.isFinite, rect.size.height.isFinite
    else { return false }
    // A caret is a vertical insertion beam; width may be 0, while height must be strictly positive.
    guard rect.size.width >= 0, rect.size.height > 0.0001 else { return false }
    guard rect.maxY > 0.0001, rect.minY < 1.05 else { return false }
    return true
  }

  public static func isValidFrame(_ rect: CGRect?) -> Bool {
    guard let rect else { return false }
    guard rect.origin.x.isFinite, rect.origin.y.isFinite,
          rect.size.width.isFinite, rect.size.height.isFinite
    else { return false }
    guard rect.size.width > 0.0001, rect.size.height > 0.0001 else { return false }
    guard rect.maxY > 0.0001, rect.minY < 1.05 else { return false }
    return true
  }

  public static func compute(
    isKeyboardVisible: Bool,
    keyboardTopY: CGFloat,
    keyboardOverlapHeight: CGFloat,
    textInputState: TextInputState?,
    recentTap: RecentCanvasTap?,
    latchedTapPoint: CGPoint? = nil,
    now: TimeInterval = 0,
    videoContainerFrame: CGRect,
    hostDisplaySize: DisplaySize,
    videoDimensions: CGSize,
    scaleMode: VideoScaleMode,
    /// 已无手势驱动（本地画面缩放已移除，保留兼容默认值 `1.0` / `.zero`）。
    zoomScale: CGFloat = 1.0,
    zoomTranslation: CGPoint = .zero,
    breathingMargin: CGFloat = defaultBreathingMargin,
    recentTapMaxAge: TimeInterval = defaultRecentTapMaxAge,
    fallbackTapBottomPadding: CGFloat = defaultFallbackTapBottomPadding
  ) -> KeyboardAvoidanceResult {
    let isCompactLandscape = videoContainerFrame.width > videoContainerFrame.height
      && videoContainerFrame.height <= 520
    let effectiveBreathingMargin = (isCompactLandscape && videoContainerFrame.height <= 450)
      ? min(breathingMargin, 10)
      : breathingMargin
    let visibleBottomY = keyboardTopY - effectiveBreathingMargin
    guard isKeyboardVisible,
          keyboardOverlapHeight > 0.5,
          videoContainerFrame.width > 1,
          videoContainerFrame.height > 1
    else {
      return KeyboardAvoidanceResult(
        offsetY: 0,
        maxAllowedLift: 0,
        focusBottomY: nil,
        visibleBottomY: visibleBottomY,
        focusSource: .none
      )
    }

    // Map normalized display coordinates into root view space WITHOUT keyboard lift (accounting for zoom).
    let unliftedMapper = ViewportInputCoordinateMapper(
      viewportBounds: videoContainerFrame,
      hostDisplaySize: hostDisplaySize,
      videoDimensions: videoDimensions,
      scaleMode: scaleMode,
      contentOffsetY: 0,
      contentZoomScale: zoomScale,
      contentZoomTranslation: zoomTranslation
    )
    let renderedBottomY = unliftedMapper.viewPoint(fromNormalized: CGPoint(x: 0.5, y: 1.0)).y

    let liftToRevealVideoBottom = max(0, renderedBottomY - visibleBottomY)
    let availableAboveKeyboard = max(0, keyboardTopY - videoContainerFrame.minY)
    let minRemaining = min(minVisibleVideoHeight, availableAboveKeyboard)
    let maxLiftKeepingTopVisible = max(0, renderedBottomY - (videoContainerFrame.minY + minRemaining))
    let maxAllowedLift = min(max(0, keyboardOverlapHeight), min(liftToRevealVideoBottom, maxLiftKeepingTopVisible))

    let resolved = resolveFocusAnchor(
      textInputState: textInputState,
      recentTap: recentTap,
      latchedTapPoint: latchedTapPoint,
      now: now,
      recentTapMaxAge: recentTapMaxAge,
      fallbackTapBottomPadding: fallbackTapBottomPadding
    )

    let resolvedNormalizedBottomY: CGFloat
    let resolvedExtraPadding: CGFloat
    if let explicitY = resolved.normalizedBottomY {
      resolvedNormalizedBottomY = explicitY
      resolvedExtraPadding = resolved.extraBottomPadding
    } else if isCompactLandscape && keyboardOverlapHeight >= videoContainerFrame.height * 0.35 {
      // Compact landscape keyboards occupy most of the viewport height; lift conservatively
      // to keep the active lower-middle area clear even before AX focus bounds arrive.
      resolvedNormalizedBottomY = 0.72
      resolvedExtraPadding = 0
    } else {
      return KeyboardAvoidanceResult(
        offsetY: 0,
        maxAllowedLift: maxAllowedLift,
        focusBottomY: nil,
        visibleBottomY: visibleBottomY,
        focusSource: .none
      )
    }

    let rawFocusY = unliftedMapper.viewPoint(fromNormalized: CGPoint(x: 0.5, y: resolvedNormalizedBottomY)).y
    let focusBottomY = min(renderedBottomY, rawFocusY + resolvedExtraPadding)

    guard focusBottomY > visibleBottomY else {
      return KeyboardAvoidanceResult(
        offsetY: 0,
        maxAllowedLift: maxAllowedLift,
        focusBottomY: focusBottomY,
        visibleBottomY: visibleBottomY,
        focusSource: resolved.source
      )
    }

    let requiredLift = focusBottomY - visibleBottomY
    let clampedLift = min(maxAllowedLift, max(0, requiredLift))
    return KeyboardAvoidanceResult(
      offsetY: clampedLift > 0.01 ? -clampedLift : 0,
      maxAllowedLift: maxAllowedLift,
      focusBottomY: focusBottomY,
      visibleBottomY: visibleBottomY,
      focusSource: resolved.source
    )
  }

  private struct ResolvedAnchor {
    let normalizedBottomY: CGFloat?
    let source: KeyboardAvoidanceFocusSource
    let extraBottomPadding: CGFloat
  }

  private static func resolveFocusAnchor(
    textInputState: TextInputState?,
    recentTap: RecentCanvasTap?,
    latchedTapPoint: CGPoint?,
    now: TimeInterval,
    recentTapMaxAge: TimeInterval,
    fallbackTapBottomPadding: CGFloat
  ) -> ResolvedAnchor {
    // Tier 1: Valid caret rect (preferred for single-line & multi-line caret following)
    if let caret = textInputState?.caret, isValidCaret(caret) {
      let clampedBottom = min(max(caret.maxY, 0), 1)
      return ResolvedAnchor(
        normalizedBottomY: clampedBottom,
        source: .caret(normalizedRect: caret),
        extraBottomPadding: 0
      )
    }

    // Tier 2: Valid input frame rect
    if let frame = textInputState?.frame, isValidFrame(frame) {
      let clampedMinY = min(max(frame.minY, 0), 1)
      let clampedMaxY = min(max(frame.maxY, 0), 1)
      // For very tall multiline editors without caret info, honor a fresh tap inside the frame
      // so tapping near the top of a full-screen note doesn't jump to the bottom of the document.
      if frame.height > defaultLargeFrameHeightThreshold,
         let activeTap = activeTapPoint(recentTap: recentTap, latchedTapPoint: latchedTapPoint, now: now, maxAge: recentTapMaxAge),
         activeTap.y >= clampedMinY - 0.02,
         activeTap.y <= clampedMaxY + 0.02
      {
        let targetY = min(clampedMaxY, max(clampedMinY, activeTap.y + defaultLargeFrameLinePaddingFraction))
        return ResolvedAnchor(
          normalizedBottomY: targetY,
          source: .frame(normalizedRect: frame),
          extraBottomPadding: 0
        )
      }
      return ResolvedAnchor(
        normalizedBottomY: clampedMaxY,
        source: .frame(normalizedRect: frame),
        extraBottomPadding: 0
      )
    }

    // Tier 3: Recent canvas tap fallback (e.g. Electron / QQ without Accessibility text bounds)
    if let tapPoint = activeTapPoint(recentTap: recentTap, latchedTapPoint: latchedTapPoint, now: now, maxAge: recentTapMaxAge) {
      return ResolvedAnchor(
        normalizedBottomY: min(max(tapPoint.y, 0), 1),
        source: .recentTap(normalizedPoint: tapPoint),
        extraBottomPadding: fallbackTapBottomPadding
      )
    }

    return ResolvedAnchor(normalizedBottomY: nil, source: .none, extraBottomPadding: 0)
  }

  static func activeTapPoint(
    recentTap: RecentCanvasTap?,
    latchedTapPoint: CGPoint?,
    now: TimeInterval,
    maxAge: TimeInterval
  ) -> CGPoint? {
    if let recentTap {
      let age = now - recentTap.timestamp
      if age >= -0.001, age <= maxAge {
        return recentTap.normalizedPoint
      }
    }
    return latchedTapPoint
  }
}

/// Stateful coordinator managing keyboard frame state, Tier-3 tap latching, caret following,
/// and user manual vertical canvas pan override while the keyboard is visible.
public struct KeyboardAvoidanceCoordinator: Equatable, Sendable {
  public private(set) var isKeyboardVisible: Bool = false
  public private(set) var keyboardTopY: CGFloat = 0
  public private(set) var keyboardOverlapHeight: CGFloat = 0
  public private(set) var currentOffsetY: CGFloat = 0
  public private(set) var maxAllowedLift: CGFloat = 0
  public private(set) var isUserManuallyPanned: Bool = false
  public private(set) var recentTap: RecentCanvasTap?
  public private(set) var latchedTapPoint: CGPoint?
  public private(set) var lastFocusSource: KeyboardAvoidanceFocusSource = .none
  public private(set) var lastFocusBottomY: CGFloat?
  public private(set) var lastVisibleBottomY: CGFloat = 0
  private var lastTrackedInputFrame: CGRect?

  public var breathingMargin: CGFloat = KeyboardViewportAvoidanceCalculator.defaultBreathingMargin
  public var recentTapMaxAge: TimeInterval = KeyboardViewportAvoidanceCalculator.defaultRecentTapMaxAge
  public var fallbackTapBottomPadding: CGFloat = KeyboardViewportAvoidanceCalculator.defaultFallbackTapBottomPadding

  public init() {}

  public mutating func recordCanvasTap(normalizedPoint: CGPoint, timestamp: TimeInterval) {
    let tap = RecentCanvasTap(normalizedPoint: normalizedPoint, timestamp: timestamp)
    recentTap = tap
    if isKeyboardVisible {
      latchedTapPoint = tap.normalizedPoint
    }
    // Re-tapping an input resumes automatic caret/tap avoidance.
    isUserManuallyPanned = false
  }

  /// Called when the user types or presses a key on the keyboard, resuming caret following if they had browsed history.
  public mutating func noteLocalTypingOrKeyInput() {
    isUserManuallyPanned = false
  }

  /// Applies a direct user vertical finger drag (`deltaY` in root view points) while the keyboard is open.
  /// Consumes delta within `[-maxAllowedLift, 0]` and returns any unconsumed remainder for remote scrolling.
  public mutating func applyManualPanDelta(_ deltaY: CGFloat) -> (consumedY: CGFloat, remainingY: CGFloat) {
    guard isKeyboardVisible, maxAllowedLift > 0.5 else {
      return (0, deltaY)
    }
    let proposed = currentOffsetY + deltaY
    let clamped = min(0, max(-maxAllowedLift, proposed))
    let consumed = clamped - currentOffsetY
    if abs(consumed) > 0.01 {
      currentOffsetY = clamped
      isUserManuallyPanned = true
    } else if currentOffsetY < -0.5, abs(deltaY) > 0.5 {
      isUserManuallyPanned = true
    }
    return (consumed, deltaY - consumed)
  }

  /// Updates keyboard visibility/frame and recomputes local avoidance offset.
  @discardableResult
  public mutating func updateKeyboardFrame(
    isVisible: Bool,
    keyboardTopY: CGFloat,
    keyboardOverlapHeight: CGFloat,
    textInputState: TextInputState?,
    videoContainerFrame: CGRect,
    hostDisplaySize: DisplaySize,
    videoDimensions: CGSize,
    scaleMode: VideoScaleMode,
    zoomScale: CGFloat = 1.0,
    zoomTranslation: CGPoint = .zero,
    now: TimeInterval
  ) -> KeyboardAvoidanceResult {
    let wasVisible = isKeyboardVisible
    let effectiveVisible = isVisible && keyboardOverlapHeight > 0.5
    self.isKeyboardVisible = effectiveVisible
    self.keyboardTopY = keyboardTopY
    self.keyboardOverlapHeight = effectiveVisible ? keyboardOverlapHeight : 0

    guard effectiveVisible else {
      currentOffsetY = 0
      maxAllowedLift = 0
      isUserManuallyPanned = false
      latchedTapPoint = nil
      lastFocusSource = .none
      lastFocusBottomY = nil
      lastVisibleBottomY = keyboardTopY - breathingMargin
      return KeyboardAvoidanceResult(
        offsetY: 0,
        maxAllowedLift: 0,
        focusBottomY: nil,
        visibleBottomY: lastVisibleBottomY,
        focusSource: .none
      )
    }

    if !wasVisible {
      // Fresh keyboard presentation starts in auto-follow mode and latches any fresh Tier-3 tap.
      isUserManuallyPanned = false
      if let recentTap, (now - recentTap.timestamp) >= -0.001, (now - recentTap.timestamp) <= recentTapMaxAge {
        latchedTapPoint = recentTap.normalizedPoint
      } else {
        latchedTapPoint = nil
      }
    }

    return recompute(
      textInputState: textInputState,
      videoContainerFrame: videoContainerFrame,
      hostDisplaySize: hostDisplaySize,
      videoDimensions: videoDimensions,
      scaleMode: scaleMode,
      zoomScale: zoomScale,
      zoomTranslation: zoomTranslation,
      now: now
    )
  }

  /// Updates avoidance in response to `textInputFocus` or `textInputMoved` while the keyboard is open.
  /// Returns `true` when `currentOffsetY` changed and the view should animate smoothly.
  @discardableResult
  public mutating func updateTextInputState(
    _ state: TextInputState?,
    eventKind: TextInputEventKind,
    videoContainerFrame: CGRect,
    hostDisplaySize: DisplaySize,
    videoDimensions: CGSize,
    scaleMode: VideoScaleMode,
    zoomScale: CGFloat = 1.0,
    zoomTranslation: CGPoint = .zero,
    now: TimeInterval
  ) -> Bool {
    let previousOffset = currentOffsetY
    if eventKind == .focus, let newFrame = state?.frame, KeyboardViewportAvoidanceCalculator.isValidFrame(newFrame) {
      if lastTrackedInputFrame != newFrame {
        isUserManuallyPanned = false
      }
      lastTrackedInputFrame = newFrame
    } else if state == nil {
      lastTrackedInputFrame = nil
    }

    guard isKeyboardVisible else {
      return false
    }

    _ = recompute(
      textInputState: state,
      videoContainerFrame: videoContainerFrame,
      hostDisplaySize: hostDisplaySize,
      videoDimensions: videoDimensions,
      scaleMode: scaleMode,
      zoomScale: zoomScale,
      zoomTranslation: zoomTranslation,
      now: now
    )
    return abs(currentOffsetY - previousOffset) > 0.5
  }

  /// Recomputes avoidance after viewport/zoom changes without altering keyboard visibility.
  @discardableResult
  public mutating func recompute(
    textInputState: TextInputState?,
    videoContainerFrame: CGRect,
    hostDisplaySize: DisplaySize,
    videoDimensions: CGSize,
    scaleMode: VideoScaleMode,
    zoomScale: CGFloat = 1.0,
    zoomTranslation: CGPoint = .zero,
    now: TimeInterval
  ) -> KeyboardAvoidanceResult {
    let result = KeyboardViewportAvoidanceCalculator.compute(
      isKeyboardVisible: isKeyboardVisible,
      keyboardTopY: keyboardTopY,
      keyboardOverlapHeight: keyboardOverlapHeight,
      textInputState: textInputState,
      recentTap: recentTap,
      latchedTapPoint: latchedTapPoint,
      now: now,
      videoContainerFrame: videoContainerFrame,
      hostDisplaySize: hostDisplaySize,
      videoDimensions: videoDimensions,
      scaleMode: scaleMode,
      zoomScale: zoomScale,
      zoomTranslation: zoomTranslation,
      breathingMargin: breathingMargin,
      recentTapMaxAge: recentTapMaxAge,
      fallbackTapBottomPadding: fallbackTapBottomPadding
    )

    maxAllowedLift = result.maxAllowedLift
    lastFocusSource = result.focusSource
    lastFocusBottomY = result.focusBottomY
    lastVisibleBottomY = result.visibleBottomY

    if case .recentTap(let point) = result.focusSource {
      latchedTapPoint = point
    }

    if isUserManuallyPanned {
      // Respect the user's manual browsing position without snapping back; only clamp to valid lift range.
      currentOffsetY = min(0, max(-maxAllowedLift, currentOffsetY))
    } else {
      currentOffsetY = result.offsetY
    }

    return KeyboardAvoidanceResult(
      offsetY: currentOffsetY,
      maxAllowedLift: maxAllowedLift,
      focusBottomY: result.focusBottomY,
      visibleBottomY: result.visibleBottomY,
      focusSource: result.focusSource
    )
  }

  public mutating func resetForNewViewport() {
    isUserManuallyPanned = false
    if !isKeyboardVisible {
      currentOffsetY = 0
      maxAllowedLift = 0
      latchedTapPoint = nil
    }
  }
}

// MARK: - Soft keyboard auto-show trigger

/// Why a host text-input event does not raise the client's soft keyboard.
public enum SessionKeyboardAutoShowIgnoreReason: String, Equatable, Sendable {
  /// The user turned "auto-show keyboard" off in settings.
  case disabledBySetting
  /// This exact host event was already evaluated (see `SessionKeyboardAutoShowTrigger`).
  case alreadyHandled
  /// Only `textInputFocus` raises the keyboard; caret moves (`textInputMoved`) and blurs do not, so a field that is
  /// still focused after the user put the keyboard away stays quiet until focus is taken again.
  case notFocusEvent
  /// `textInputFocus` without a text input is the host's blur signal.
  case noTextInput
  /// A popover or the app library drawer is on screen; raising the keyboard would fight it.
  case overlayPresented
  /// The keyboard is already up, so the new focus only moves the caret, which avoidance follows by itself.
  case alreadyVisible
}

/// One host `textInputFocus`/`textInputMoved`/`textInputBlur` event, together with the client state it is judged against.
public struct SessionKeyboardAutoShowRequest: Equatable, Sendable {
  /// The persisted `autoShowKeyboardOnTextInput` setting.
  public var isEnabled: Bool
  public var eventKind: TextInputEventKind
  /// Whether the event carries a text input (`session.textInputState != nil`).
  public var hasTextInput: Bool
  /// `session.textInputEventSequence` of the event.
  public var sequence: UInt64
  /// The sequence the trigger already evaluated, if any.
  public var lastHandledSequence: UInt64?
  /// Whether the client believes its soft keyboard is up.
  public var isKeyboardVisible: Bool
  /// A bottom-bar popover or the library drawer is presented.
  public var isOverlayPresented: Bool

  public init(
    isEnabled: Bool,
    eventKind: TextInputEventKind,
    hasTextInput: Bool,
    sequence: UInt64,
    lastHandledSequence: UInt64?,
    isKeyboardVisible: Bool,
    isOverlayPresented: Bool
  ) {
    self.isEnabled = isEnabled
    self.eventKind = eventKind
    self.hasTextInput = hasTextInput
    self.sequence = sequence
    self.lastHandledSequence = lastHandledSequence
    self.isKeyboardVisible = isKeyboardVisible
    self.isOverlayPresented = isOverlayPresented
  }
}

public enum SessionKeyboardAutoShowDecision: Equatable, Sendable {
  case show
  case ignore(SessionKeyboardAutoShowIgnoreReason)

  public var shouldShowKeyboard: Bool { self == .show }
}

/// Decides whether a host text-input event raises the client's soft keyboard.
///
/// The rule is deliberately "every focus event with a text input raises it", not "only the first one does". The host
/// only reports `textInputFocus` when the Mac's Accessibility focus lands somewhere new, so a second focus is a
/// genuine new focus (a different field, or the same field after `leaveTextInput` gave it up) and must raise the
/// keyboard again; anything narrower leaves the keyboard dead for the rest of the session.
public enum SessionKeyboardAutoShowPolicy {
  public static func decide(_ request: SessionKeyboardAutoShowRequest) -> SessionKeyboardAutoShowDecision {
    guard request.isEnabled else { return .ignore(.disabledBySetting) }
    if let lastHandled = request.lastHandledSequence, lastHandled == request.sequence {
      return .ignore(.alreadyHandled)
    }
    guard request.eventKind == .focus else { return .ignore(.notFocusEvent) }
    guard request.hasTextInput else { return .ignore(.noTextInput) }
    guard !request.isOverlayPresented else { return .ignore(.overlayPresented) }
    guard !request.isKeyboardVisible else { return .ignore(.alreadyVisible) }
    return .show
  }
}

/// Stateful wrapper around `SessionKeyboardAutoShowPolicy`: remembers the last host event it saw so a re-delivered
/// event (view rebuild, duplicated observation) is not acted on twice, and keeps the last decision for diagnostics.
public struct SessionKeyboardAutoShowTrigger: Equatable, Sendable {
  public private(set) var lastHandledSequence: UInt64?
  public private(set) var lastDecision: SessionKeyboardAutoShowDecision?

  public init(lastHandledSequence: UInt64? = nil, lastDecision: SessionKeyboardAutoShowDecision? = nil) {
    self.lastHandledSequence = lastHandledSequence
    self.lastDecision = lastDecision
  }

  @discardableResult
  public mutating func handle(_ request: SessionKeyboardAutoShowRequest) -> SessionKeyboardAutoShowDecision {
    var request = request
    request.lastHandledSequence = lastHandledSequence
    let decision = SessionKeyboardAutoShowPolicy.decide(request)
    lastHandledSequence = request.sequence
    lastDecision = decision
    return decision
  }

  /// Forgets the last event, as a new connection restarts the host's sequence.
  public mutating func reset() {
    lastHandledSequence = nil
    lastDecision = nil
  }
}
