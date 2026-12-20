import CoreGraphics
import Foundation
import PinnaceProtocol

/// Explicit state machine for desktop/trackpad interaction: macOS IOHID-aligned nonlinear pointer acceleration
/// with speed-only EMA filtering and zero-lag isotropic desktop mapping, tap-to-click at cursor,
/// two-finger right-click, two-finger double-tap Smart Zoom, three-finger drag, two-finger inertial scroll,
/// native pinch-to-magnify, two-finger rotation, four-finger system gestures, two-finger right-edge inward swipe,
/// and content-area hover tracking with HUD exclusion.
public struct TrackpadGestureStateMachine: Sendable {
  public enum State: Equatable, Sendable {
    case idle
    case movingPointer
    case longPressDragging
    case threeFingerDragging
    case scrolling(hasMoved: Bool)
    case scrollMomentum
    case magnifying
    case rotating
    case fourFingerGesture
    case rightEdgeSwipe
  }

  public enum FourFingerGestureKind: Equatable, Sendable {
    case missionControl
    case appExpose
    case spaceNext
    case spacePrevious
    case showDesktop
    case restoreDesktop
  }

  public enum RightEdgeSwipeResult: Equatable, Sendable {
    case notEdgeGesture
    case tracking
    case triggeredNotificationCenter
    case cancelled
  }

  public var isDragging: Bool {
    state == .longPressDragging || state == .threeFingerDragging
  }

  public enum RecognizedTapKind: Equatable, Sendable {
    case single
    case double
    case triple
  }

  public static let defaultSensitivity: Double = 1.0
  public static let minSensitivity: Double = 0.4
  public static let maxSensitivity: Double = 2.0
  /// Reference logical desktop diagonal (1600×900 pt at 16:9), ensuring 10 mm (~63 pt) slow
  /// finger motion yields ~72.5 logical pt (~4.53% of 16:9 width) with exact 1:1 circularity
  /// for every display aspect ratio (16:9, 16:10, 21:9, 4:3, portrait 9:16, etc.).
  public static let referenceDiagonalPt: Double = hypot(1600.0, 900.0)
  private static let maxTrackedSpeedPtPerSec: Double = 4000.0
  private static let speedFilterRisingAlpha: Double = 0.32
  private static let speedFilterFallingAlpha: Double = 0.45

  public private(set) var state: State = .idle
  public private(set) var targetCursor: CGPoint = CGPoint(x: 0.5, y: 0.5)
  public private(set) var smoothedCursor: CGPoint = CGPoint(x: 0.5, y: 0.5)
  public private(set) var currentFilteredSpeed: Double = 0
  public private(set) var isHoveringContent: Bool = true
  public private(set) var isHoverHighlighted: Bool = false
  public private(set) var isPointerHiddenByUser: Bool = false
  public private(set) var lastTapKind: RecognizedTapKind?
  public private(set) var isSmartZoomedIn: Bool = false
  public private(set) var lastFourFingerGestureKind: FourFingerGestureKind?

  public var pointerSensitivity: Double = defaultSensitivity
  public var displayAspectRatio: Double? = nil
  public var accelerationGain: Double = 1.0
  public var smoothingAlpha: Double = 1.0
  public var isNaturalScrolling: Bool = true
  public let doubleTapWindow: TimeInterval = 0.35
  public let momentumVelocityThreshold: CGFloat = 80.0
  public let maxMagnifyDelta: Double = 0.5
  public var rotationActivationRadians: CGFloat = 0.28
  public var rotationStepRadians: CGFloat = .pi / 4
  public var fourFingerSwipeThreshold: CGFloat = 48.0
  public var fourFingerSpreadDeltaThreshold: CGFloat = 34.0
  public var fourFingerCooldownSeconds: TimeInterval = 0.38

  private var lastTapTime: TimeInterval?
  private var consecutiveTapCount: Int = 0
  private var lastScrollTranslation: CGPoint = .zero
  private var lastPinchScale: CGFloat = 1.0
  private var pinchHasMoved: Bool = false
  private var lastRotationRadians: CGFloat = 0
  private var rotationAccumulatedRadians: CGFloat = 0
  private var rotationHasEntered: Bool = false
  private var fourFingerBaselineCentroid: CGPoint?
  private var fourFingerBaselineRadius: CGFloat = 0
  private var fourFingerHasTriggered: Bool = false
  private var lastFourFingerTriggerTime: TimeInterval = -10
  private var rightEdgeSwipeTracking: Bool = false
  private var hasSpeedSampleInGesture: Bool = false

  public init() {}

  public var isPointerVisible: Bool {
    isHoveringContent && !isPointerHiddenByUser
  }

  public var needsSmoothingUpdate: Bool {
    hypot(targetCursor.x - smoothedCursor.x, targetCursor.y - smoothedCursor.y) >= 0.0005
  }

  public static func clampedSensitivity(_ value: Double) -> Double {
    guard value.isFinite else { return defaultSensitivity }
    return min(max(value, minSensitivity), maxSensitivity)
  }

  /// Resolves an isotropic reference logical desktop plane (`width / height == aspectRatio`)
  /// anchored to `referenceDiagonalPt`, keeping finger travel calibrated identically across all
  /// iPhone/iPad orientations and target monitor resolutions.
  public static func referenceDesktopSize(forAspectRatio aspectRatio: Double) -> CGSize {
    let aspect = (aspectRatio.isFinite && aspectRatio > 0.1)
      ? min(max(aspectRatio, 0.25), 4.0)
      : (16.0 / 9.0)
    let refHeight = referenceDiagonalPt / hypot(aspect, 1.0)
    let refWidth = refHeight * aspect
    return CGSize(width: refWidth, height: refHeight)
  }

  /// C1-continuous monotone cubic Hermite acceleration curve modeled after macOS IOHID trackpad response:
  /// - <= 80 pt/s: 1.15x precision plateau (small circles, window close buttons, text selection)
  /// - 120..550 pt/s: smooth ramp from 1.22x to 2.55x
  /// - 550..1600+ pt/s: cross-screen flick acceleration smoothly capped at 4.75x
  public static func macOSCurveGain(forSpeed speedPointsPerSecond: Double) -> Double {
    let v = (speedPointsPerSecond.isFinite && speedPointsPerSecond > 0) ? speedPointsPerSecond : 0
    if v <= 80.0 {
      return 1.15
    } else if v <= 120.0 {
      return cubicHermite(x: v, x0: 80.0, y0: 1.15, m0: 0.0, x1: 120.0, y1: 1.22, m1: 0.0028)
    } else if v <= 550.0 {
      return cubicHermite(x: v, x0: 120.0, y0: 1.22, m0: 0.0028, x1: 550.0, y1: 2.55, m1: 0.0033)
    } else if v < 1600.0 {
      return cubicHermite(x: v, x0: 550.0, y0: 2.55, m0: 0.0033, x1: 1600.0, y1: 4.75, m1: 0.0)
    } else {
      return 4.75
    }
  }

  private static func cubicHermite(
    x: Double,
    x0: Double,
    y0: Double,
    m0: Double,
    x1: Double,
    y1: Double,
    m1: Double
  ) -> Double {
    let h = x1 - x0
    let t = (x - x0) / h
    let t2 = t * t
    let t3 = t2 * t
    let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
    let h10 = t3 - 2.0 * t2 + t
    let h01 = -2.0 * t3 + 3.0 * t2
    let h11 = t3 - t2
    return h00 * y0 + h10 * h * m0 + h01 * y1 + h11 * h * m1
  }

  public func effectiveMultiplier(forSpeed speedPointsPerSecond: CGFloat) -> Double {
    Self.macOSCurveGain(forSpeed: Double(speedPointsPerSecond)) * Self.clampedSensitivity(pointerSensitivity)
  }

  public mutating func setPointerHiddenByUser(_ hidden: Bool) -> [GestureAction] {
    isPointerHiddenByUser = hidden
    let style: CursorVisualStyle = if isDragging {
      .trackpadDrag
    } else if isHoveringContent {
      .trackpadHover
    } else {
      .hidden
    }
    return [.cursorVisual(normalized: smoothedCursor, style: style, visible: isPointerVisible)]
  }

  /// Synchronizes relative cursor coordinates silently (e.g. from hardware indirect pointer movement)
  /// without altering active gesture state or showing the virtual cursor overlay.
  public mutating func syncCursorPosition(_ normalizedPoint: CGPoint) {
    let clamped = Self.clamp(normalizedPoint)
    targetCursor = clamped
    smoothedCursor = clamped
  }

  /// Ensures hover state is active when routing output to an external display and returns
  /// the current normalized cursor coordinate.
  @discardableResult
  public mutating func ensureExternalCursorReady() -> CGPoint {
    isHoveringContent = true
    isHoverHighlighted = true
    return smoothedCursor
  }

  public mutating func catchMomentumIfNeeded() -> [GestureAction] {
    guard state == .scrollMomentum else { return [] }
    state = .idle
    return [.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .momentumEnded)]
  }

  /// Ends any active remote scroll or momentum when local viewport zoom takes over a two-finger pinch,
  /// without resetting cursor position or other gesture state.
  public mutating func cancelActiveScrollForLocalZoom() -> [GestureAction] {
    if case .scrolling = state {
      lastScrollTranslation = .zero
      state = .idle
      return [.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .ended)]
    }
    return catchMomentumIfNeeded()
  }

  /// Applies relative displacement from a single-finger trackpad slide, using the macOS IOHID
  /// acceleration curve on an isotropic reference desktop with zero-lag displacement.
  public mutating func handleRelativeMove(
    phase: GesturePhase,
    deltaView: CGPoint,
    velocityView: CGPoint,
    viewportSize: CGSize,
    displayAspectRatio: Double? = nil
  ) -> [GestureAction] {
    switch phase {
    case .began:
      var actions = catchMomentumIfNeeded()
      resetSpeedFilter()
      state = .movingPointer
      isHoveringContent = true
      isHoverHighlighted = true
      actions.append(.cursorVisual(normalized: smoothedCursor, style: .trackpadHover, visible: isPointerVisible))
      return actions

    case .changed:
      applyRelativePointerDelta(
        deltaView: deltaView,
        velocityView: velocityView,
        viewportSize: viewportSize,
        displayAspectRatio: displayAspectRatio
      )
      state = .movingPointer
      isHoveringContent = true
      isHoverHighlighted = true
      return [
        .pointer(x: smoothedCursor.x, y: smoothedCursor.y, buttons: []),
        .cursorVisual(normalized: smoothedCursor, style: .trackpadHover, visible: isPointerVisible),
      ]

    case .ended, .cancelled:
      resetSpeedFilter()
      state = .idle
      isHoverHighlighted = isHoveringContent
      return [.cursorVisual(normalized: smoothedCursor, style: .trackpadHover, visible: isPointerVisible)]
    }
  }

  /// Advances one smoothing tick toward `targetCursor`; stops automatically once converged.
  public mutating func advanceSmoothingStep() -> (actions: [GestureAction], needsMoreSteps: Bool) {
    let activeButtons: PointerButtons = isDragging ? .left : []
    let style: CursorVisualStyle = isDragging ? .trackpadDrag : .trackpadHover

    if !needsSmoothingUpdate {
      smoothedCursor = targetCursor
      return (
        [
          .pointer(x: smoothedCursor.x, y: smoothedCursor.y, buttons: activeButtons),
          .cursorVisual(normalized: smoothedCursor, style: style, visible: isPointerVisible),
        ],
        false
      )
    }

    stepSmoothing()
    let more = needsSmoothingUpdate
    if !more {
      smoothedCursor = targetCursor
    }
    return (
      [
        .pointer(x: smoothedCursor.x, y: smoothedCursor.y, buttons: activeButtons),
        .cursorVisual(normalized: smoothedCursor, style: style, visible: isPointerVisible),
      ],
      more
    )
  }

  /// Tracks hardware pointer hover inside `videoRect` while strictly rejecting `excludedViewRects` (HUD/Dock).
  public mutating func handleHover(
    phase: GesturePhase,
    viewPoint: CGPoint,
    inVideoRect videoRect: CGRect,
    excludedViewRects: [CGRect]
  ) -> [GestureAction] {
    let overHUD = excludedViewRects.contains { $0.contains(viewPoint) }
    let insideContent = videoRect.contains(viewPoint) && !overHUD

    if phase == .ended || phase == .cancelled || !insideContent {
      isHoveringContent = false
      isHoverHighlighted = false
      return [.cursorVisual(normalized: smoothedCursor, style: .hidden, visible: false)]
    }

    let width = max(1.0, videoRect.width)
    let height = max(1.0, videoRect.height)
    let mapped = Self.clamp(
      CGPoint(
        x: (viewPoint.x - videoRect.minX) / width,
        y: (viewPoint.y - videoRect.minY) / height
      )
    )
    targetCursor = mapped
    smoothedCursor = mapped
    isHoveringContent = true
    isHoverHighlighted = true
    return [
      .pointer(x: smoothedCursor.x, y: smoothedCursor.y, buttons: []),
      .cursorVisual(normalized: smoothedCursor, style: .trackpadHover, visible: isPointerVisible),
    ]
  }

  /// Updates hover visibility when the SwiftUI HUD reports pointer entry or exit.
  public mutating func setPointerOverHUD(_ overHUD: Bool) -> [GestureAction] {
    if overHUD {
      isHoveringContent = false
      isHoverHighlighted = false
      return [.cursorVisual(normalized: smoothedCursor, style: .hidden, visible: false)]
    }
    isHoveringContent = true
    isHoverHighlighted = true
    return [.cursorVisual(normalized: smoothedCursor, style: .trackpadHover, visible: isPointerVisible)]
  }

  /// Left-clicks at the current relative pointer position (regardless of where the finger tapped on screen).
  public mutating func handleTap(timestamp: TimeInterval) -> [GestureAction] {
    var actions = catchMomentumIfNeeded()
    smoothedCursor = targetCursor
    isHoveringContent = true
    isHoverHighlighted = true

    if let prev = lastTapTime, timestamp - prev <= doubleTapWindow {
      consecutiveTapCount = consecutiveTapCount >= 3 ? 1 : consecutiveTapCount + 1
    } else {
      consecutiveTapCount = 1
    }
    lastTapTime = timestamp
    lastTapKind = switch consecutiveTapCount {
    case 2: .double
    case 3: .triple
    default: .single
    }

    actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: []))
    actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: .left))
    actions.append(.delayedPointerRelease(x: targetCursor.x, y: targetCursor.y, delayMs: 25))
    actions.append(.cursorVisual(normalized: targetCursor, style: .trackpadClick, visible: isPointerVisible))
    return actions
  }

  /// Emits an explicit left double-click at the current relative pointer position.
  public mutating func handleDoubleClick() -> [GestureAction] {
    var actions = catchMomentumIfNeeded()
    smoothedCursor = targetCursor
    isHoveringContent = true
    isHoverHighlighted = true
    lastTapKind = .double
    actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: []))
    actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: .left))
    actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: []))
    actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: .left))
    actions.append(.delayedPointerRelease(x: targetCursor.x, y: targetCursor.y, delayMs: 25))
    actions.append(.cursorVisual(normalized: targetCursor, style: .trackpadClick, visible: isPointerVisible))
    return actions
  }

  /// Right-clicks at the current relative pointer position on two-finger tap or secondary mouse click.
  public mutating func handleTwoFingerTap() -> [GestureAction] {
    var actions = catchMomentumIfNeeded()
    smoothedCursor = targetCursor
    isHoveringContent = true
    isHoverHighlighted = true
    actions.append(.haptic(style: .light))
    actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: []))
    actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: .right))
    actions.append(.delayedPointerRelease(x: targetCursor.x, y: targetCursor.y, delayMs: 30))
    actions.append(.cursorVisual(normalized: targetCursor, style: .trackpadClick, visible: isPointerVisible))
    return actions
  }

  /// Performs a single-finger long-press drag (`拖拽`) anchored at the current relative pointer.
  public mutating func handleLongPressDrag(
    phase: GesturePhase,
    deltaView: CGPoint,
    velocityView: CGPoint,
    viewportSize: CGSize,
    displayAspectRatio: Double? = nil
  ) -> [GestureAction] {
    handlePointerDrag(
      targetState: .longPressDragging,
      emitStartHaptic: true,
      phase: phase,
      deltaView: deltaView,
      velocityView: velocityView,
      viewportSize: viewportSize,
      displayAspectRatio: displayAspectRatio
    )
  }

  /// Performs a three-finger window/selection drag anchored at the current relative pointer.
  public mutating func handleThreeFingerDrag(
    phase: GesturePhase,
    deltaView: CGPoint,
    velocityView: CGPoint,
    viewportSize: CGSize,
    releaseDelayMs: Int = 0,
    displayAspectRatio: Double? = nil
  ) -> [GestureAction] {
    handlePointerDrag(
      targetState: .threeFingerDragging,
      emitStartHaptic: false,
      releaseDelayMs: releaseDelayMs,
      phase: phase,
      deltaView: deltaView,
      velocityView: velocityView,
      viewportSize: viewportSize,
      displayAspectRatio: displayAspectRatio
    )
  }

  private mutating func handlePointerDrag(
    targetState: State,
    emitStartHaptic: Bool,
    releaseDelayMs: Int = 0,
    phase: GesturePhase,
    deltaView: CGPoint,
    velocityView: CGPoint,
    viewportSize: CGSize,
    displayAspectRatio: Double? = nil
  ) -> [GestureAction] {
    switch phase {
    case .began:
      var actions: [GestureAction] = []
      if case .scrolling = state {
        actions.append(.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .ended))
        lastScrollTranslation = .zero
      }
      actions.append(contentsOf: catchMomentumIfNeeded())
      resetSpeedFilter()
      smoothedCursor = targetCursor
      state = targetState
      isHoveringContent = true
      isHoverHighlighted = true
      if emitStartHaptic {
        actions.append(.haptic(style: .medium))
      }
      actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: []))
      actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: .left))
      actions.append(.cursorVisual(normalized: targetCursor, style: .trackpadDrag, visible: isPointerVisible))
      return actions

    case .changed:
      applyRelativePointerDelta(
        deltaView: deltaView,
        velocityView: velocityView,
        viewportSize: viewportSize,
        displayAspectRatio: displayAspectRatio
      )
      state = targetState
      isHoveringContent = true
      isHoverHighlighted = true
      return [
        .pointer(x: smoothedCursor.x, y: smoothedCursor.y, buttons: .left),
        .cursorVisual(normalized: smoothedCursor, style: .trackpadDrag, visible: isPointerVisible),
      ]

    case .ended:
      resetSpeedFilter()
      smoothedCursor = targetCursor
      state = .idle
      let releaseAction: GestureAction = releaseDelayMs > 0
        ? .delayedPointerRelease(x: targetCursor.x, y: targetCursor.y, delayMs: releaseDelayMs)
        : .pointer(x: targetCursor.x, y: targetCursor.y, buttons: [])
      return [
        releaseAction,
        .cursorVisual(normalized: targetCursor, style: .trackpadHover, visible: isPointerVisible),
      ]

    case .cancelled:
      resetSpeedFilter()
      smoothedCursor = targetCursor
      state = .idle
      return [
        .pointer(x: targetCursor.x, y: targetCursor.y, buttons: []),
        .cursorVisual(normalized: targetCursor, style: .trackpadHover, visible: isPointerVisible),
      ]
    }
  }

  /// Scrolls the Mac content under the current relative pointer with inertial momentum.
  public mutating func handleScroll(
    phase: GesturePhase,
    translation: CGPoint,
    velocity: CGPoint,
    viewportSize: CGSize
  ) -> [GestureAction] {
    if state == .magnifying || state == .rotating || state == .fourFingerGesture || state == .rightEdgeSwipe || isDragging {
      return []
    }
    let width = max(1.0, viewportSize.width)
    let height = max(1.0, viewportSize.height)
    let scrollSign = isNaturalScrolling ? 1.0 : -1.0

    switch phase {
    case .began:
      var actions = catchMomentumIfNeeded()
      lastScrollTranslation = translation
      state = .scrolling(hasMoved: false)
      actions.append(.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .began))
      return actions

    case .changed:
      let dx = Double((translation.x - lastScrollTranslation.x) / width) * scrollSign
      let dy = Double((translation.y - lastScrollTranslation.y) / height) * scrollSign
      lastScrollTranslation = translation
      guard dx != 0 || dy != 0 else { return [] }
      state = .scrolling(hasMoved: true)
      return [.scroll(x: targetCursor.x, y: targetCursor.y, dx: dx, dy: dy, phase: .changed)]

    case .ended:
      var actions: [GestureAction] = [.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .ended)]
      if hypot(velocity.x, velocity.y) > momentumVelocityThreshold {
        actions.append(
          .scroll(
            x: targetCursor.x,
            y: targetCursor.y,
            dx: Double(velocity.x / width) * scrollSign,
            dy: Double(velocity.y / height) * scrollSign,
            phase: .momentumBegan
          )
        )
        state = .scrollMomentum
      } else {
        state = .idle
      }
      lastScrollTranslation = .zero
      return actions

    case .cancelled:
      lastScrollTranslation = .zero
      state = .idle
      return [.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .ended)]
    }
  }

  /// Sends native macOS trackpad pinch-to-magnify events anchored at the current relative pointer.
  public mutating func handlePinch(phase: GesturePhase, scale: CGFloat) -> [GestureAction] {
    if state == .rotating || state == .fourFingerGesture || isDragging {
      return []
    }
    switch phase {
    case .began:
      var actions = catchMomentumIfNeeded()
      if case .scrolling = state {
        actions.append(.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .ended))
        lastScrollTranslation = .zero
      }
      isSmartZoomedIn = false
      pinchHasMoved = false
      lastPinchScale = (scale.isFinite && scale > 0.001) ? scale : 1.0
      state = .magnifying
      actions.append(.magnify(x: targetCursor.x, y: targetCursor.y, amount: 0, phase: .began))
      return actions

    case .changed:
      guard scale.isFinite, scale > 0.001 else { return [] }
      let rawDelta = Double((scale / max(0.001, lastPinchScale)) - 1.0)
      lastPinchScale = scale
      let delta = min(max(rawDelta, -maxMagnifyDelta), maxMagnifyDelta)
      guard delta != 0 else { return [] }
      if abs(scale - 1.0) >= 0.03 || abs(delta) >= 0.015 {
        pinchHasMoved = true
      }
      return [.magnify(x: targetCursor.x, y: targetCursor.y, amount: delta, phase: .changed)]

    case .ended, .cancelled:
      lastPinchScale = 1.0
      pinchHasMoved = false
      state = .idle
      return [.magnify(x: targetCursor.x, y: targetCursor.y, amount: 0, phase: .ended)]
    }
  }

  /// Triggers a macOS-style Smart Zoom toggle via a smooth native `.magnify` step pulse at `targetCursor`.
  public mutating func handleTwoFingerDoubleTapSmartZoom() -> [GestureAction] {
    var actions = catchMomentumIfNeeded()
    smoothedCursor = targetCursor
    isHoveringContent = true
    isHoverHighlighted = true

    let nextZoomIn = !isSmartZoomedIn
    isSmartZoomedIn = nextZoomIn
    let step1 = nextZoomIn ? 0.18 : -0.18
    let step2 = nextZoomIn ? 0.17 : -0.17

    actions.append(.haptic(style: .light))
    actions.append(.magnify(x: targetCursor.x, y: targetCursor.y, amount: 0, phase: .began))
    actions.append(.magnify(x: targetCursor.x, y: targetCursor.y, amount: step1, phase: .changed))
    actions.append(.magnify(x: targetCursor.x, y: targetCursor.y, amount: step2, phase: .changed))
    actions.append(.magnify(x: targetCursor.x, y: targetCursor.y, amount: 0, phase: .ended))
    actions.append(.cursorVisual(normalized: targetCursor, style: .trackpadHover, visible: isPointerVisible))
    return actions
  }

  /// Recognizes two-finger rotation with pinch mutual exclusion and emits macOS `⌘R` / `⌘L`
  /// steps per `rotationStepRadians` (45° threshold -> 90° rotate).
  public mutating func handleRotation(
    phase: GesturePhase,
    rotationRadians: CGFloat,
    pinchScaleDelta: CGFloat = 0
  ) -> [GestureAction] {
    switch phase {
    case .began:
      guard state != .fourFingerGesture, !isDragging, !(state == .magnifying && pinchHasMoved) else {
        return []
      }
      let actions = catchMomentumIfNeeded()
      lastRotationRadians = rotationRadians.isFinite ? rotationRadians : 0
      rotationAccumulatedRadians = 0
      rotationHasEntered = false
      return actions

    case .changed:
      guard rotationRadians.isFinite else { return [] }
      guard state != .fourFingerGesture, !isDragging else { return [] }
      if state == .magnifying && pinchHasMoved { return [] }
      if !rotationHasEntered && abs(pinchScaleDelta) >= 0.14 { return [] }

      let delta = rotationRadians - lastRotationRadians
      lastRotationRadians = rotationRadians
      rotationAccumulatedRadians += delta

      var actions: [GestureAction] = []
      if !rotationHasEntered {
        guard abs(rotationAccumulatedRadians) >= rotationActivationRadians else {
          return []
        }
        rotationHasEntered = true
        if case .scrolling = state {
          actions.append(.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .ended))
          lastScrollTranslation = .zero
        } else if state == .magnifying {
          actions.append(.magnify(x: targetCursor.x, y: targetCursor.y, amount: 0, phase: .ended))
          lastPinchScale = 1.0
          pinchHasMoved = false
        }
        state = .rotating
      }

      while abs(rotationAccumulatedRadians) >= rotationStepRadians {
        let isClockwise = rotationAccumulatedRadians >= rotationStepRadians
        let keysym = isClockwise ? UInt32(UnicodeScalar("r").value) : UInt32(UnicodeScalar("l").value)
        actions.append(.haptic(style: .light))
        actions.append(.keyCombo(modifiers: [Keysym.commandLeft], keysym: keysym))
        rotationAccumulatedRadians += isClockwise ? -rotationStepRadians : rotationStepRadians
      }
      return actions

    case .ended, .cancelled:
      lastRotationRadians = 0
      rotationAccumulatedRadians = 0
      rotationHasEntered = false
      if state == .rotating {
        state = .idle
      }
      return []
    }
  }

  /// Recognizes four-finger swipes (Mission Control, App Expose, Space Switch) and four-finger
  /// thumb-and-three-fingers spread/pinch (Show Desktop / Restore via `F11`).
  public mutating func handleFourFingerGesture(
    phase: GesturePhase,
    touchPoints: [CGPoint],
    timestamp: TimeInterval
  ) -> [GestureAction] {
    switch phase {
    case .began:
      var actions = catchMomentumIfNeeded()
      if isDragging {
        actions.append(.pointer(x: targetCursor.x, y: targetCursor.y, buttons: []))
      } else if case .scrolling = state {
        actions.append(.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .ended))
      } else if state == .magnifying {
        actions.append(.magnify(x: targetCursor.x, y: targetCursor.y, amount: 0, phase: .ended))
      }
      lastScrollTranslation = .zero
      lastPinchScale = 1.0
      pinchHasMoved = false
      lastRotationRadians = 0
      rotationAccumulatedRadians = 0
      rotationHasEntered = false
      rightEdgeSwipeTracking = false
      state = .fourFingerGesture
      fourFingerHasTriggered = false
      if let metrics = Self.centroidAndRadius(of: touchPoints) {
        fourFingerBaselineCentroid = metrics.centroid
        fourFingerBaselineRadius = metrics.meanRadius
      } else {
        fourFingerBaselineCentroid = nil
        fourFingerBaselineRadius = 0
      }
      return actions

    case .changed:
      guard state == .fourFingerGesture, !fourFingerHasTriggered else { return [] }
      guard let metrics = Self.centroidAndRadius(of: touchPoints) else { return [] }
      guard let baseline = fourFingerBaselineCentroid else {
        fourFingerBaselineCentroid = metrics.centroid
        fourFingerBaselineRadius = metrics.meanRadius
        return []
      }
      guard timestamp - lastFourFingerTriggerTime >= fourFingerCooldownSeconds else { return [] }

      let dx = metrics.centroid.x - baseline.x
      let dy = metrics.centroid.y - baseline.y
      let displacement = hypot(dx, dy)
      let deltaR = metrics.meanRadius - fourFingerBaselineRadius
      let ratio = metrics.meanRadius / max(20.0, fourFingerBaselineRadius)

      var resolved: (kind: FourFingerGestureKind, modifiers: [UInt32], keysym: UInt32)?
      if deltaR >= fourFingerSpreadDeltaThreshold, ratio >= 1.24, displacement < abs(deltaR) * 1.15 {
        resolved = (.showDesktop, [], Keysym.f11)
      } else if deltaR <= -fourFingerSpreadDeltaThreshold, ratio <= 0.78, displacement < abs(deltaR) * 1.15 {
        resolved = (.restoreDesktop, [], Keysym.f11)
      } else if abs(deltaR) < 26 {
        if abs(dy) >= fourFingerSwipeThreshold && abs(dy) >= abs(dx) * 1.25 {
          if dy < 0 {
            resolved = (.missionControl, [Keysym.controlLeft], Keysym.up)
          } else {
            resolved = (.appExpose, [Keysym.controlLeft], Keysym.down)
          }
        } else if abs(dx) >= fourFingerSwipeThreshold && abs(dx) >= abs(dy) * 1.25 {
          if dx < 0 {
            resolved = (.spaceNext, [Keysym.controlLeft], Keysym.right)
          } else {
            resolved = (.spacePrevious, [Keysym.controlLeft], Keysym.left)
          }
        }
      }

      guard let resolved else { return [] }
      fourFingerHasTriggered = true
      lastFourFingerTriggerTime = timestamp
      lastFourFingerGestureKind = resolved.kind
      return [
        .haptic(style: .light),
        .keyCombo(modifiers: resolved.modifiers, keysym: resolved.keysym),
      ]

    case .ended, .cancelled:
      fourFingerBaselineCentroid = nil
      fourFingerBaselineRadius = 0
      fourFingerHasTriggered = false
      if state == .fourFingerGesture {
        state = .idle
      }
      return []
    }
  }

  /// Detects a two-finger inward swipe originating inside the right edge band (`trailingEdgeX - edgeBandWidth...trailingEdgeX`)
  /// for Notification Center, cleanly cancelling back to normal two-finger scroll if the fingers move vertically.
  public mutating func handleTwoFingerRightEdgeSwipe(
    phase: GesturePhase,
    touchPoints: [CGPoint],
    translation: CGPoint,
    trailingEdgeX: CGFloat,
    edgeBandWidth: CGFloat = 48.0
  ) -> (result: RightEdgeSwipeResult, actions: [GestureAction]) {
    switch phase {
    case .began:
      rightEdgeSwipeTracking = false
      guard !isDragging,
            state != .magnifying,
            state != .rotating,
            state != .fourFingerGesture,
            touchPoints.count == 2,
            trailingEdgeX.isFinite,
            trailingEdgeX > edgeBandWidth
      else {
        return (.notEdgeGesture, [])
      }
      let minEdgeX = trailingEdgeX - edgeBandWidth
      let maxEdgeX = trailingEdgeX + 24.0
      let allInsideEdge = touchPoints.allSatisfy { $0.x >= minEdgeX && $0.x <= maxEdgeX }
      guard allInsideEdge else {
        return (.notEdgeGesture, [])
      }
      rightEdgeSwipeTracking = true
      return (.tracking, [])

    case .changed:
      if state == .rightEdgeSwipe {
        return (.triggeredNotificationCenter, [])
      }
      guard rightEdgeSwipeTracking else {
        return (.notEdgeGesture, [])
      }
      if translation.x <= -48.0 && abs(translation.x) >= abs(translation.y) * 1.5 {
        rightEdgeSwipeTracking = false
        state = .rightEdgeSwipe
        return (.triggeredNotificationCenter, [.haptic(style: .light)])
      }
      if abs(translation.y) >= 18.0 || translation.x >= 14.0 {
        rightEdgeSwipeTracking = false
        return (.cancelled, [])
      }
      return (.tracking, [])

    case .ended, .cancelled:
      let wasTriggered = (state == .rightEdgeSwipe)
      rightEdgeSwipeTracking = false
      if wasTriggered {
        state = .idle
      }
      return (wasTriggered ? .triggeredNotificationCenter : .cancelled, [])
    }
  }

  /// Safely releases any held drag button or scroll/magnify state when switching modes.
  public mutating func reset() -> [GestureAction] {
    var actions: [GestureAction] = []
    switch state {
    case .longPressDragging, .threeFingerDragging:
      actions.append(.pointer(x: smoothedCursor.x, y: smoothedCursor.y, buttons: []))
    case .scrolling:
      actions.append(.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .ended))
    case .scrollMomentum:
      actions.append(.scroll(x: targetCursor.x, y: targetCursor.y, dx: 0, dy: 0, phase: .momentumEnded))
    case .magnifying:
      actions.append(.magnify(x: targetCursor.x, y: targetCursor.y, amount: 0, phase: .ended))
    case .idle, .movingPointer, .rotating, .fourFingerGesture, .rightEdgeSwipe:
      break
    }
    lastTapTime = nil
    consecutiveTapCount = 0
    lastScrollTranslation = .zero
    lastPinchScale = 1.0
    pinchHasMoved = false
    isSmartZoomedIn = false
    lastRotationRadians = 0
    rotationAccumulatedRadians = 0
    rotationHasEntered = false
    fourFingerBaselineCentroid = nil
    fourFingerBaselineRadius = 0
    fourFingerHasTriggered = false
    rightEdgeSwipeTracking = false
    resetSpeedFilter()
    state = .idle
    return actions
  }

  private mutating func resetSpeedFilter() {
    currentFilteredSpeed = 0
    hasSpeedSampleInGesture = false
  }

  private mutating func applyRelativePointerDelta(
    deltaView: CGPoint,
    velocityView: CGPoint,
    viewportSize: CGSize,
    displayAspectRatio explicitAspectRatio: Double?
  ) {
    let dx = deltaView.x.isFinite ? Double(deltaView.x) : 0.0
    let dy = deltaView.y.isFinite ? Double(deltaView.y) : 0.0
    let vx = velocityView.x.isFinite ? Double(velocityView.x) : 0.0
    let vy = velocityView.y.isFinite ? Double(velocityView.y) : 0.0

    // Low-pass filter ONLY the instantaneous speed scalar used for acceleration lookup;
    // displacement itself applies with zero lag so small circles never drift or feel floaty.
    let rawSpeed = min(max(0.0, hypot(vx, vy)), Self.maxTrackedSpeedPtPerSec)
    if !hasSpeedSampleInGesture {
      currentFilteredSpeed = rawSpeed
      hasSpeedSampleInGesture = true
    } else {
      let alpha = rawSpeed >= currentFilteredSpeed ? Self.speedFilterRisingAlpha : Self.speedFilterFallingAlpha
      currentFilteredSpeed = currentFilteredSpeed * (1.0 - alpha) + rawSpeed * alpha
    }

    let multiplier = effectiveMultiplier(forSpeed: CGFloat(currentFilteredSpeed))
    let resolvedAspect: Double = if let explicit = explicitAspectRatio, explicit.isFinite, explicit > 0.1 {
      explicit
    } else if let configured = self.displayAspectRatio, configured.isFinite, configured > 0.1 {
      configured
    } else {
      max(1.0, Double(viewportSize.width)) / max(1.0, Double(viewportSize.height))
    }
    let refSize = Self.referenceDesktopSize(forAspectRatio: resolvedAspect)

    let next = Self.clamp(
      CGPoint(
        x: targetCursor.x + (dx * multiplier) / Double(refSize.width),
        y: targetCursor.y + (dy * multiplier) / Double(refSize.height)
      )
    )
    targetCursor = next
    smoothedCursor = next
  }

  private static func centroidAndRadius(of points: [CGPoint]) -> (centroid: CGPoint, meanRadius: CGFloat)? {
    guard points.count == 4 else { return nil }
    var sumX: CGFloat = 0
    var sumY: CGFloat = 0
    for pt in points {
      guard pt.x.isFinite, pt.y.isFinite else { return nil }
      sumX += pt.x
      sumY += pt.y
    }
    let cx = sumX / 4.0
    let cy = sumY / 4.0
    var radiusSum: CGFloat = 0
    for pt in points {
      radiusSum += hypot(pt.x - cx, pt.y - cy)
    }
    return (CGPoint(x: cx, y: cy), radiusSum / 4.0)
  }

  private mutating func stepSmoothing() {
    smoothedCursor = targetCursor
  }

  private static func clamp(_ point: CGPoint) -> CGPoint {
    CGPoint(
      x: min(max(point.x, 0), 1),
      y: min(max(point.y, 0), 1)
    )
  }
}
