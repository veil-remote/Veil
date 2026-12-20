import CoreGraphics
import Foundation
import PinnaceProtocol
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Maps UIKit indirect-pointer button masks and keyboard modifiers to remote `PointerButtons`
/// while preserving held buttons across coalesced moves (including iPadOS Tap-to-Drag).
public enum IndirectPointerButtonMapping: Sendable {
  private static let middleButtonMask = UIEvent.ButtonMask(rawValue: 1 << 2)

  public static func resolveButtons(
    buttonMask: UIEvent.ButtonMask,
    modifierFlags: UIKeyModifierFlags
  ) -> PointerButtons {
    var buttons: PointerButtons = []
    if buttonMask.contains(.secondary) {
      buttons.insert(.right)
    }
    if buttonMask.contains(middleButtonMask) {
      buttons.insert(.middle)
    }
    if buttonMask.contains(.primary) {
      buttons.insert(.left)
    }

    // macOS Control + primary click habit maps to secondary (right) click when no other modifier is active.
    if (buttons == .left || buttons.isEmpty),
       modifierFlags.contains(.control),
       !modifierFlags.contains(.command),
       !modifierFlags.contains(.alternate),
       !modifierFlags.contains(.shift)
    {
      return .right
    }

    // iPadOS Tap-to-Click can deliver an empty buttonMask on touchesBegan; treat an indirect touch as left-down.
    if buttons.isEmpty {
      return .left
    }
    return buttons
  }

  public static func updatedButtonsForMove(
    current: PointerButtons,
    buttonMask: UIEvent.ButtonMask,
    modifierFlags: UIKeyModifierFlags
  ) -> PointerButtons {
    if buttonMask.isEmpty {
      return current.isEmpty ? .left : current
    }

    var resolved = resolveButtons(buttonMask: buttonMask, modifierFlags: modifierFlags)
    if current == .right && resolved == .left && buttonMask == .primary {
      resolved = .right
    }
    return resolved.isEmpty ? current : resolved
  }
}

/// Dedicated `UITouch.TouchType.indirectPointer` stroke recognizer that delivers zero-delay button-down,
/// coalesced button-held drag samples, and clean release for trackpad click-drag, tap-click, and secondary click.
public final class IndirectPointerStrokeGestureRecognizer: UIGestureRecognizer {
  private var activeTouch: UITouch?
  private var latestCoalescedTouch: UITouch?
  public private(set) var activeButtons: PointerButtons = []
  public private(set) var strokeBeganTimestamp: CFTimeInterval = 0
  public private(set) var didMoveDuringStroke: Bool = false
  private var strokeStartLocationInView: CGPoint = .zero

  public override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    cancelsTouchesInView = true
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  public func latestLocation(in targetView: UIView?) -> CGPoint {
    if let touch = latestCoalescedTouch ?? activeTouch {
      return touch.location(in: targetView)
    }
    return location(in: targetView)
  }

  public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    let combined = (event.allTouches ?? []).union(touches)
    let indirectCount = combined.reduce(0) { $0 + ($1.type == .indirectPointer ? 1 : 0) }
    if activeTouch == nil && indirectCount >= 3 && event.buttonMask.isEmpty {
      for touch in touches {
        ignore(touch, for: event)
      }
      state = .failed
      return
    }

    var picked: UITouch? = activeTouch
    for touch in touches {
      if picked == nil, touch.type == .indirectPointer {
        picked = touch
      } else if touch !== picked {
        ignore(touch, for: event)
      }
    }

    guard let touch = picked else {
      if activeTouch == nil {
        state = .failed
      }
      return
    }

    if activeTouch == nil {
      activeTouch = touch
      let coalesced = event.coalescedTouches(for: touch)?.last ?? touch
      latestCoalescedTouch = coalesced
      activeButtons = IndirectPointerButtonMapping.resolveButtons(
        buttonMask: event.buttonMask,
        modifierFlags: event.modifierFlags
      )
      strokeBeganTimestamp = CACurrentMediaTime()
      strokeStartLocationInView = coalesced.location(in: view)
      didMoveDuringStroke = false
      state = .began
    }
  }

  public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = activeTouch, touches.contains(touch) else { return }
    let coalesced = event.coalescedTouches(for: touch)?.last ?? touch
    latestCoalescedTouch = coalesced
    let loc = coalesced.location(in: view)
    if hypot(loc.x - strokeStartLocationInView.x, loc.y - strokeStartLocationInView.y) >= 2.0 {
      didMoveDuringStroke = true
    }
    activeButtons = IndirectPointerButtonMapping.updatedButtonsForMove(
      current: activeButtons,
      buttonMask: event.buttonMask,
      modifierFlags: event.modifierFlags
    )
    state = .changed
  }

  public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = activeTouch, touches.contains(touch) else { return }
    latestCoalescedTouch = event.coalescedTouches(for: touch)?.last ?? touch
    state = .ended
  }

  public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = activeTouch, touches.contains(touch) else { return }
    latestCoalescedTouch = event.coalescedTouches(for: touch)?.last ?? touch
    state = .cancelled
  }

  public override func reset() {
    super.reset()
    activeTouch = nil
    latestCoalescedTouch = nil
    activeButtons = []
    strokeBeganTimestamp = 0
    didMoveDuringStroke = false
    strokeStartLocationInView = .zero
  }
}

/// Manages native iPadOS Magic Keyboard Trackpad and external mouse input across both `.touchscreen`
/// and `.trackpad` modes: `UIPointerInteraction` system-cursor hiding over the active video area,
/// continuous hover tracking, immediate left/right click & drag, three-finger drag, continuous/discrete
/// scrolling with non-duplicated inertia, and trackpad pinch-to-magnify.
@MainActor
public final class IndirectPointerController: NSObject, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
  public struct HardwareCursorState: Equatable, Sendable {
    public var isVisible: Bool
    public var normalizedPoint: CGPoint
    public var isPressed: Bool
    public var isDragging: Bool

    public init(
      isVisible: Bool,
      normalizedPoint: CGPoint,
      isPressed: Bool = false,
      isDragging: Bool = false
    ) {
      self.isVisible = isVisible
      self.normalizedPoint = normalizedPoint
      self.isPressed = isPressed
      self.isDragging = isDragging
    }
  }

  private static let hoverMoveEpsilon: CGFloat = 0.00025
  private static let strokeMoveEpsilon: CGFloat = 0.0002
  private static let syntheticRightTapMinHoldSeconds: CFTimeInterval = 0.016
  private static let syntheticRightTapReleaseDelayMs: Int = 20
  private static let momentumVelocityThresholdPointsPerSec: CGFloat = 85.0
  private static let momentumRecencyWindowSeconds: CFTimeInterval = 0.075
  private static let maxNormalizedMomentumVelocity: Double = 6.0
  private static let scrollMomentumMaxDuration: CFTimeInterval = 2.5
  private static let pointerHiddenRegionIdentifier = "com.veil.client.canvas.hiddenPointer"

  public var isInputBlockedProvider: (() -> Bool)?
  public var isPointerHidingBlockedProvider: (() -> Bool)?
  public var activeContentRectInViewProvider: (() -> CGRect)?
  public var isPointInsideContentProvider: ((CGPoint) -> Bool)?
  public var normalizedPointProvider: ((CGPoint) -> CGPoint)?
  public var activeSurfaceSizeProvider: (() -> CGSize)?

  public var onPointerEvent: ((Double, Double, PointerButtons) -> Void)?
  public var onScrollEvent: ((Double, Double, Double, Double, ScrollGesturePhase) -> Void)?
  public var onIndirectPinchEvent: ((GesturePhase, CGPoint, CGFloat) -> Void)?
  public var onIndirectCanvasClick: ((CGPoint, PointerButtons) -> Void)?
  public var onCursorNormalizedMoved: ((CGPoint) -> Void)?
  public var onHardwareCursorStateChanged: ((HardwareCursorState) -> Void)?

  public private(set) var hoverGestureRecognizer: UIHoverGestureRecognizer?
  public private(set) var strokeGestureRecognizer: IndirectPointerStrokeGestureRecognizer?
  public private(set) var threeFingerDragGestureRecognizer: UIPanGestureRecognizer?
  public private(set) var continuousScrollGestureRecognizer: UIPanGestureRecognizer?
  public private(set) var discreteScrollGestureRecognizer: UIPanGestureRecognizer?
  public private(set) var pinchGestureRecognizer: UIPinchGestureRecognizer?
  public private(set) var pointerInteraction: UIPointerInteraction?

  private weak var attachedView: UIView?
  public private(set) var lastPointerNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5)
  public private(set) var isHardwareCursorVisible: Bool = false
  private var hasKnownPointerLocation: Bool = false
  private var isHiddenPointerRegionActive: Bool = false
  private var isHoveringInsideContent: Bool = false
  private var lastEmittedNormalized: CGPoint?
  private var heldStrokeButtons: PointerButtons = []
  private var pendingSyntheticReleaseWorkItem: DispatchWorkItem?

  private var isThreeFingerDragActive: Bool = false
  private var threeFingerDragNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5)

  private var isContinuousScrollActive: Bool = false
  private var isDiscreteScrollActive: Bool = false
  private var activeScrollAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5)
  private var lastContinuousScrollSampleTime: CFTimeInterval = 0
  private var lastContinuousScrollMovedAt: CFTimeInterval = 0
  private var continuousScrollHasMoved: Bool = false
  private var smoothedContinuousScrollVelocity: CGPoint = .zero

  private var isScrollMomentumActive: Bool = false
  private var scrollMomentumAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5)
  private var scrollMomentumExpiresAt: CFTimeInterval = 0

  public private(set) var isPinching: Bool = false
  private var activePinchAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5)

  public override init() {
    super.init()
  }

  public func attach(to view: UIView) {
    detach()
    attachedView = view

    let indirectOnly = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]

    let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
    hover.allowedTouchTypes = indirectOnly
    hover.delegate = self
    view.addGestureRecognizer(hover)
    hoverGestureRecognizer = hover

    let stroke = IndirectPointerStrokeGestureRecognizer(target: self, action: #selector(handleStroke(_:)))
    stroke.delegate = self
    view.addGestureRecognizer(stroke)
    strokeGestureRecognizer = stroke

    let threeFingerDrag = UIPanGestureRecognizer(target: self, action: #selector(handleThreeFingerDrag(_:)))
    threeFingerDrag.allowedTouchTypes = indirectOnly
    threeFingerDrag.allowedScrollTypesMask = []
    threeFingerDrag.minimumNumberOfTouches = 3
    threeFingerDrag.maximumNumberOfTouches = 3
    threeFingerDrag.cancelsTouchesInView = true
    threeFingerDrag.delaysTouchesBegan = false
    threeFingerDrag.delaysTouchesEnded = false
    threeFingerDrag.delegate = self
    view.addGestureRecognizer(threeFingerDrag)
    threeFingerDragGestureRecognizer = threeFingerDrag

    let continuousScroll = UIPanGestureRecognizer(target: self, action: #selector(handleContinuousScroll(_:)))
    continuousScroll.allowedTouchTypes = []
    continuousScroll.allowedScrollTypesMask = .continuous
    continuousScroll.cancelsTouchesInView = false
    continuousScroll.delaysTouchesBegan = false
    continuousScroll.delaysTouchesEnded = false
    continuousScroll.delegate = self
    view.addGestureRecognizer(continuousScroll)
    continuousScrollGestureRecognizer = continuousScroll

    let discreteScroll = UIPanGestureRecognizer(target: self, action: #selector(handleDiscreteScroll(_:)))
    discreteScroll.allowedTouchTypes = []
    discreteScroll.allowedScrollTypesMask = .discrete
    discreteScroll.cancelsTouchesInView = false
    discreteScroll.delaysTouchesBegan = false
    discreteScroll.delaysTouchesEnded = false
    discreteScroll.delegate = self
    view.addGestureRecognizer(discreteScroll)
    discreteScrollGestureRecognizer = discreteScroll

    let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handleIndirectPinch(_:)))
    pinch.allowedTouchTypes = indirectOnly
    pinch.cancelsTouchesInView = true
    pinch.delaysTouchesBegan = false
    pinch.delaysTouchesEnded = false
    pinch.delegate = self
    view.addGestureRecognizer(pinch)
    pinchGestureRecognizer = pinch

    let interaction = UIPointerInteraction(delegate: self)
    view.addInteraction(interaction)
    pointerInteraction = interaction
  }

  public func detach() {
    reset()
    let recognizers: [UIGestureRecognizer?] = [
      hoverGestureRecognizer,
      strokeGestureRecognizer,
      threeFingerDragGestureRecognizer,
      continuousScrollGestureRecognizer,
      discreteScrollGestureRecognizer,
      pinchGestureRecognizer,
    ]
    for recognizer in recognizers {
      if let recognizer, let host = recognizer.view {
        host.removeGestureRecognizer(recognizer)
      }
    }
    hoverGestureRecognizer = nil
    strokeGestureRecognizer = nil
    threeFingerDragGestureRecognizer = nil
    continuousScrollGestureRecognizer = nil
    discreteScrollGestureRecognizer = nil
    pinchGestureRecognizer = nil

    if let interaction = pointerInteraction, let host = interaction.view {
      host.removeInteraction(interaction)
    }
    pointerInteraction = nil
    attachedView = nil
  }

  public func owns(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    gestureRecognizer === hoverGestureRecognizer
      || gestureRecognizer === strokeGestureRecognizer
      || gestureRecognizer === threeFingerDragGestureRecognizer
      || gestureRecognizer === continuousScrollGestureRecognizer
      || gestureRecognizer === discreteScrollGestureRecognizer
      || gestureRecognizer === pinchGestureRecognizer
  }

  public func invalidatePointerInteraction() {
    pointerInteraction?.invalidate()
    if isPointerBlocked {
      isHoveringInsideContent = false
      isHiddenPointerRegionActive = false
      emitHardwareCursorState(visible: false)
    }
  }

  public func hideHardwareCursor() {
    isHoveringInsideContent = false
    emitHardwareCursorState(visible: false)
  }

  public func reset() {
    cancelPendingSyntheticRelease(flushRelease: false)

    if !heldStrokeButtons.isEmpty {
      onPointerEvent?(lastPointerNormalized.x, lastPointerNormalized.y, [])
      heldStrokeButtons = []
    }
    if isThreeFingerDragActive {
      onPointerEvent?(threeFingerDragNormalized.x, threeFingerDragNormalized.y, [])
      isThreeFingerDragActive = false
    }

    endActiveScrollIfNeeded()
    catchScrollMomentumIfNeeded()

    if isPinching {
      isPinching = false
      onIndirectPinchEvent?(.cancelled, activePinchAnchor, 1.0)
    }

    lastEmittedNormalized = nil
    isHoveringInsideContent = false
    isHiddenPointerRegionActive = false
    emitHardwareCursorState(visible: false)
    invalidatePointerInteraction()
  }

  // MARK: - Gesture Handlers

  @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
    guard let hostView = attachedView else { return }
    guard !(isInputBlockedProvider?() ?? false) else {
      isHoveringInsideContent = false
      emitHardwareCursorState(visible: false)
      return
    }

    switch gesture.state {
    case .began, .changed:
      // During active click-drag or 3-finger drag, the stroke/drag recognizer owns pointer coordinates.
      guard heldStrokeButtons.isEmpty && !isThreeFingerDragActive else { return }
      let pt = gesture.location(in: hostView)
      let inside = (isPointInsideContentProvider?(pt) ?? true) && !(isPointerHidingBlockedProvider?() ?? false)
      guard inside else {
        isHoveringInsideContent = false
        lastEmittedNormalized = nil
        if !isActiveGestureRetainingCursor {
          emitHardwareCursorState(visible: false)
        }
        return
      }
      let norm = clampNormalized(normalizedPointProvider?(pt) ?? CGPoint(x: 0.5, y: 0.5))
      lastPointerNormalized = norm
      hasKnownPointerLocation = true
      isHoveringInsideContent = true
      onCursorNormalizedMoved?(norm)
      emitHardwareCursorState(visible: true, normalized: norm)

      let shouldEmit: Bool = if let prev = lastEmittedNormalized {
        hypot(norm.x - prev.x, norm.y - prev.y) >= Self.hoverMoveEpsilon
      } else {
        true
      }
      if shouldEmit {
        lastEmittedNormalized = norm
        onPointerEvent?(norm.x, norm.y, [])
      }

    case .ended, .cancelled, .failed:
      lastEmittedNormalized = nil
      isHoveringInsideContent = false
      guard !isActiveGestureRetainingCursor else { return }
      // UIKit cancels hover right before a click-drag stroke begins while keeping the hidden UIPointerRegion active.
      let shouldHide = isPointerBlocked
        || !isHiddenPointerRegionActive
        || (gesture.state == .ended && !isGestureLocationInsideContent(gesture, in: hostView))
      if shouldHide {
        emitHardwareCursorState(visible: false)
      }

    default:
      break
    }
  }

  @objc private func handleStroke(_ gesture: IndirectPointerStrokeGestureRecognizer) {
    guard let hostView = attachedView else { return }
    guard !(isInputBlockedProvider?() ?? false) else {
      reset()
      return
    }

    let pt = gesture.latestLocation(in: hostView)
    let norm = clampNormalized(normalizedPointProvider?(pt) ?? lastPointerNormalized)

    switch gesture.state {
    case .began:
      cancelPendingSyntheticRelease(flushRelease: true)
      endActiveScrollIfNeeded()
      catchScrollMomentumIfNeeded()

      let buttons = gesture.activeButtons.isEmpty ? PointerButtons.left : gesture.activeButtons
      lastPointerNormalized = norm
      hasKnownPointerLocation = true
      heldStrokeButtons = buttons
      onCursorNormalizedMoved?(norm)
      emitHardwareCursorState(visible: true, normalized: norm)
      onIndirectCanvasClick?(norm, buttons)

      if lastEmittedNormalized == nil
        || hypot(norm.x - (lastEmittedNormalized?.x ?? 0), norm.y - (lastEmittedNormalized?.y ?? 0)) >= 0.0005
      {
        onPointerEvent?(norm.x, norm.y, [])
      }
      onPointerEvent?(norm.x, norm.y, buttons)
      lastEmittedNormalized = norm

    case .changed:
      let buttons = gesture.activeButtons.isEmpty ? heldStrokeButtons : gesture.activeButtons
      let buttonsChanged = (buttons != heldStrokeButtons)
      heldStrokeButtons = buttons
      lastPointerNormalized = norm
      hasKnownPointerLocation = true
      onCursorNormalizedMoved?(norm)
      emitHardwareCursorState(visible: true, normalized: norm)

      let shouldEmit: Bool = if buttonsChanged {
        true
      } else if let prev = lastEmittedNormalized {
        hypot(norm.x - prev.x, norm.y - prev.y) >= Self.strokeMoveEpsilon
      } else {
        true
      }
      if shouldEmit {
        lastEmittedNormalized = norm
        onPointerEvent?(norm.x, norm.y, buttons)
      }

    case .ended, .cancelled, .failed:
      let wasButtons = heldStrokeButtons
      let heldDuration = CACurrentMediaTime() - gesture.strokeBeganTimestamp
      heldStrokeButtons = []
      lastPointerNormalized = norm
      hasKnownPointerLocation = true
      onCursorNormalizedMoved?(norm)
      let shouldRemainVisible = !isPointerBlocked
        && (isHiddenPointerRegionActive
          || isHoveringInsideContent
          || (gesture.state == .ended && (isPointInsideContentProvider?(pt) ?? true)))
      emitHardwareCursorState(visible: shouldRemainVisible, normalized: norm)

      guard !wasButtons.isEmpty else { return }
      if gesture.state == .ended,
         wasButtons == .right,
         !gesture.didMoveDuringStroke,
         heldDuration < Self.syntheticRightTapMinHoldSeconds
      {
        let releaseWork = DispatchWorkItem { [weak self] in
          guard let self else { return }
          self.pendingSyntheticReleaseWorkItem = nil
          guard self.heldStrokeButtons.isEmpty && !self.isThreeFingerDragActive else { return }
          self.onPointerEvent?(norm.x, norm.y, [])
          self.lastEmittedNormalized = norm
        }
        pendingSyntheticReleaseWorkItem = releaseWork
        DispatchQueue.main.asyncAfter(
          deadline: .now() + .milliseconds(Self.syntheticRightTapReleaseDelayMs),
          execute: releaseWork
        )
      } else {
        onPointerEvent?(norm.x, norm.y, [])
        lastEmittedNormalized = norm
      }

    default:
      break
    }
  }

  @objc private func handleThreeFingerDrag(_ gesture: UIPanGestureRecognizer) {
    guard let hostView = attachedView else { return }
    guard !(isInputBlockedProvider?() ?? false) else {
      reset()
      return
    }

    switch gesture.state {
    case .began:
      cancelPendingSyntheticRelease(flushRelease: true)
      endActiveScrollIfNeeded()
      catchScrollMomentumIfNeeded()

      let anchor: CGPoint = if hasKnownPointerLocation {
        lastPointerNormalized
      } else {
        clampNormalized(normalizedPointProvider?(gesture.location(in: hostView)) ?? CGPoint(x: 0.5, y: 0.5))
      }
      threeFingerDragNormalized = anchor
      isThreeFingerDragActive = true
      lastPointerNormalized = anchor
      hasKnownPointerLocation = true
      gesture.setTranslation(.zero, in: hostView)

      onCursorNormalizedMoved?(anchor)
      emitHardwareCursorState(visible: true, normalized: anchor)
      onIndirectCanvasClick?(anchor, .left)
      if lastEmittedNormalized == nil
        || hypot(anchor.x - (lastEmittedNormalized?.x ?? 0), anchor.y - (lastEmittedNormalized?.y ?? 0)) >= 0.0005
      {
        onPointerEvent?(anchor.x, anchor.y, [])
      }
      onPointerEvent?(anchor.x, anchor.y, .left)
      lastEmittedNormalized = anchor

    case .changed:
      guard isThreeFingerDragActive else { return }
      let delta = gesture.translation(in: hostView)
      gesture.setTranslation(.zero, in: hostView)

      let surface = activeSurfaceSizeProvider?() ?? hostView.bounds.size
      let width = max(1.0, Double(surface.width))
      let height = max(1.0, Double(surface.height))
      let next = clampNormalized(
        CGPoint(
          x: threeFingerDragNormalized.x + Double(delta.x) / width,
          y: threeFingerDragNormalized.y + Double(delta.y) / height
        )
      )
      threeFingerDragNormalized = next
      lastPointerNormalized = next
      hasKnownPointerLocation = true
      onCursorNormalizedMoved?(next)
      emitHardwareCursorState(visible: true, normalized: next)
      onPointerEvent?(next.x, next.y, .left)
      lastEmittedNormalized = next

    case .ended, .cancelled, .failed:
      guard isThreeFingerDragActive else { return }
      isThreeFingerDragActive = false
      onPointerEvent?(threeFingerDragNormalized.x, threeFingerDragNormalized.y, [])
      lastEmittedNormalized = threeFingerDragNormalized
      let shouldRemainVisible = !isPointerBlocked && (isHiddenPointerRegionActive || isHoveringInsideContent)
      emitHardwareCursorState(visible: shouldRemainVisible, normalized: threeFingerDragNormalized)

    default:
      break
    }
  }

  @objc private func handleContinuousScroll(_ gesture: UIPanGestureRecognizer) {
    guard let hostView = attachedView else { return }
    guard !(isInputBlockedProvider?() ?? false) else {
      reset()
      return
    }
    if isPinching {
      endActiveScrollIfNeeded()
      return
    }

    let anchor = resolvedEventAnchor(from: gesture, in: hostView)
    let surface = activeSurfaceSizeProvider?() ?? hostView.bounds.size
    let width = max(1.0, Double(surface.width))
    let height = max(1.0, Double(surface.height))
    let now = CACurrentMediaTime()

    switch gesture.state {
    case .began:
      catchScrollMomentumIfNeeded()
      isContinuousScrollActive = true
      activeScrollAnchor = anchor
      gesture.setTranslation(.zero, in: hostView)
      lastContinuousScrollSampleTime = now
      lastContinuousScrollMovedAt = now
      continuousScrollHasMoved = false
      smoothedContinuousScrollVelocity = .zero
      onScrollEvent?(anchor.x, anchor.y, 0, 0, .began)
      emitHardwareCursorState(visible: true, normalized: anchor)

    case .changed:
      guard isContinuousScrollActive else { return }
      let delta = gesture.translation(in: hostView)
      gesture.setTranslation(.zero, in: hostView)

      let dt = now - lastContinuousScrollSampleTime
      lastContinuousScrollSampleTime = now
      if dt > 0.001 && dt < 0.15 {
        let instVx = delta.x / CGFloat(dt)
        let instVy = delta.y / CGFloat(dt)
        smoothedContinuousScrollVelocity = CGPoint(
          x: smoothedContinuousScrollVelocity.x * 0.45 + instVx * 0.55,
          y: smoothedContinuousScrollVelocity.y * 0.45 + instVy * 0.55
        )
      } else if dt >= 0.15 {
        smoothedContinuousScrollVelocity = .zero
      }

      let dx = Double(delta.x) / width
      let dy = Double(delta.y) / height
      guard dx != 0 || dy != 0 else { return }

      activeScrollAnchor = anchor
      continuousScrollHasMoved = true
      lastContinuousScrollMovedAt = now
      emitHardwareCursorState(visible: true, normalized: anchor)
      onScrollEvent?(anchor.x, anchor.y, dx, dy, .changed)

    case .ended:
      guard isContinuousScrollActive else { return }
      isContinuousScrollActive = false
      let anchorOut = activeScrollAnchor
      onScrollEvent?(anchorOut.x, anchorOut.y, 0, 0, .ended)

      if continuousScrollHasMoved && (now - lastContinuousScrollMovedAt) <= Self.momentumRecencyWindowSeconds {
        let uiKitVel = gesture.velocity(in: hostView)
        let uiMag = hypot(uiKitVel.x, uiKitVel.y)
        let emaMag = hypot(smoothedContinuousScrollVelocity.x, smoothedContinuousScrollVelocity.y)

        let effectiveVel: CGPoint
        if uiMag >= 1.0 && emaMag >= 1.0 {
          let dot = uiKitVel.x * smoothedContinuousScrollVelocity.x + uiKitVel.y * smoothedContinuousScrollVelocity.y
          effectiveVel = dot > 0
            ? CGPoint(
              x: uiKitVel.x * 0.5 + smoothedContinuousScrollVelocity.x * 0.5,
              y: uiKitVel.y * 0.5 + smoothedContinuousScrollVelocity.y * 0.5
            )
            : smoothedContinuousScrollVelocity
        } else if uiMag >= 1.0 {
          effectiveVel = uiKitVel
        } else {
          effectiveVel = smoothedContinuousScrollVelocity
        }

        if hypot(effectiveVel.x, effectiveVel.y) > Self.momentumVelocityThresholdPointsPerSec {
          let vxNorm = min(
            max(Double(effectiveVel.x) / width, -Self.maxNormalizedMomentumVelocity),
            Self.maxNormalizedMomentumVelocity
          )
          let vyNorm = min(
            max(Double(effectiveVel.y) / height, -Self.maxNormalizedMomentumVelocity),
            Self.maxNormalizedMomentumVelocity
          )
          onScrollEvent?(anchorOut.x, anchorOut.y, vxNorm, vyNorm, .momentumBegan)
          isScrollMomentumActive = true
          scrollMomentumAnchor = anchorOut
          scrollMomentumExpiresAt = now + Self.scrollMomentumMaxDuration
        }
      }

      smoothedContinuousScrollVelocity = .zero
      continuousScrollHasMoved = false
      let shouldRemainVisible = !isPointerBlocked
        && (isHiddenPointerRegionActive
          || isHoveringInsideContent
          || isActiveGestureRetainingCursor
          || isGestureLocationInsideContent(gesture, in: hostView))
      emitHardwareCursorState(visible: shouldRemainVisible, normalized: anchorOut)

    case .cancelled, .failed:
      if isContinuousScrollActive {
        isContinuousScrollActive = false
        onScrollEvent?(activeScrollAnchor.x, activeScrollAnchor.y, 0, 0, .ended)
      }
      smoothedContinuousScrollVelocity = .zero
      continuousScrollHasMoved = false
      let shouldRemainVisible = !isPointerBlocked
        && (isHiddenPointerRegionActive
          || isHoveringInsideContent
          || isActiveGestureRetainingCursor
          || isGestureLocationInsideContent(gesture, in: hostView))
      emitHardwareCursorState(visible: shouldRemainVisible, normalized: activeScrollAnchor)

    default:
      break
    }
  }

  @objc private func handleDiscreteScroll(_ gesture: UIPanGestureRecognizer) {
    guard let hostView = attachedView else { return }
    guard !(isInputBlockedProvider?() ?? false) else {
      reset()
      return
    }
    if isPinching { return }

    let anchor = resolvedEventAnchor(from: gesture, in: hostView)
    let surface = activeSurfaceSizeProvider?() ?? hostView.bounds.size
    let width = max(1.0, Double(surface.width))
    let height = max(1.0, Double(surface.height))

    switch gesture.state {
    case .began:
      catchScrollMomentumIfNeeded()
      isDiscreteScrollActive = true
      activeScrollAnchor = anchor
      emitHardwareCursorState(visible: true, normalized: anchor)
      onScrollEvent?(anchor.x, anchor.y, 0, 0, .began)

      let initialDelta = gesture.translation(in: hostView)
      gesture.setTranslation(.zero, in: hostView)
      let dx = Double(initialDelta.x) / width
      let dy = Double(initialDelta.y) / height
      if dx != 0 || dy != 0 {
        onScrollEvent?(anchor.x, anchor.y, dx, dy, .changed)
      }

    case .changed:
      guard isDiscreteScrollActive else { return }
      let delta = gesture.translation(in: hostView)
      gesture.setTranslation(.zero, in: hostView)
      let dx = Double(delta.x) / width
      let dy = Double(delta.y) / height
      guard dx != 0 || dy != 0 else { return }
      activeScrollAnchor = anchor
      emitHardwareCursorState(visible: true, normalized: anchor)
      onScrollEvent?(anchor.x, anchor.y, dx, dy, .changed)

    case .ended, .cancelled, .failed:
      guard isDiscreteScrollActive else { return }
      isDiscreteScrollActive = false
      onScrollEvent?(activeScrollAnchor.x, activeScrollAnchor.y, 0, 0, .ended)
      let shouldRemainVisible = !isPointerBlocked
        && (isHiddenPointerRegionActive
          || isHoveringInsideContent
          || isActiveGestureRetainingCursor
          || isGestureLocationInsideContent(gesture, in: hostView))
      emitHardwareCursorState(visible: shouldRemainVisible, normalized: activeScrollAnchor)

    default:
      break
    }
  }

  @objc private func handleIndirectPinch(_ gesture: UIPinchGestureRecognizer) {
    guard let hostView = attachedView else { return }
    guard !(isInputBlockedProvider?() ?? false) else {
      reset()
      return
    }

    switch gesture.state {
    case .began:
      endActiveScrollIfNeeded()
      catchScrollMomentumIfNeeded()
      let anchor = resolvedEventAnchor(from: gesture, in: hostView)
      activePinchAnchor = anchor
      isPinching = true
      emitHardwareCursorState(visible: true, normalized: anchor)
      onIndirectPinchEvent?(.began, anchor, gesture.scale)

    case .changed:
      guard isPinching else { return }
      emitHardwareCursorState(visible: true, normalized: activePinchAnchor)
      onIndirectPinchEvent?(.changed, activePinchAnchor, gesture.scale)

    case .ended, .cancelled, .failed:
      guard isPinching else { return }
      isPinching = false
      let phase: GesturePhase = (gesture.state == .ended) ? .ended : .cancelled
      onIndirectPinchEvent?(phase, activePinchAnchor, gesture.scale)
      let shouldRemainVisible = !isPointerBlocked
        && (isHiddenPointerRegionActive
          || isHoveringInsideContent
          || isActiveGestureRetainingCursor
          || isGestureLocationInsideContent(gesture, in: hostView))
      emitHardwareCursorState(visible: shouldRemainVisible, normalized: activePinchAnchor)

    default:
      break
    }
  }

  // MARK: - Helpers

  private var isActiveGestureRetainingCursor: Bool {
    !heldStrokeButtons.isEmpty
      || isThreeFingerDragActive
      || isContinuousScrollActive
      || isDiscreteScrollActive
      || isPinching
  }

  private var isPointerBlocked: Bool {
    (isInputBlockedProvider?() ?? false) || (isPointerHidingBlockedProvider?() ?? false)
  }

  private func emitHardwareCursorState(visible: Bool, normalized: CGPoint? = nil) {
    let point = clampNormalized(normalized ?? lastPointerNormalized)
    let effectiveVisible = visible && !isPointerBlocked
    let isPressed = effectiveVisible && (!heldStrokeButtons.isEmpty || isThreeFingerDragActive)
    let isDragging = effectiveVisible && (
      isThreeFingerDragActive
        || (!heldStrokeButtons.isEmpty && (strokeGestureRecognizer?.didMoveDuringStroke ?? false))
    )
    let previousVisible = isHardwareCursorVisible
    isHardwareCursorVisible = effectiveVisible
    guard effectiveVisible || previousVisible else { return }
    onHardwareCursorStateChanged?(
      HardwareCursorState(
        isVisible: effectiveVisible,
        normalizedPoint: point,
        isPressed: isPressed,
        isDragging: isDragging
      )
    )
  }

  private func isGestureLocationInsideContent(_ gesture: UIGestureRecognizer, in hostView: UIView) -> Bool {
    let pt = gesture.location(in: hostView)
    guard pt.x.isFinite, pt.y.isFinite, pt != .zero else { return false }
    return isPointInsideContentProvider?(pt) ?? true
  }

  private func resolvedEventAnchor(from gesture: UIGestureRecognizer, in hostView: UIView) -> CGPoint {
    let pt = gesture.location(in: hostView)
    if pt.x.isFinite && pt.y.isFinite && (pt != .zero || !hasKnownPointerLocation) && (isPointInsideContentProvider?(pt) ?? true) {
      let norm = clampNormalized(normalizedPointProvider?(pt) ?? lastPointerNormalized)
      lastPointerNormalized = norm
      hasKnownPointerLocation = true
      onCursorNormalizedMoved?(norm)
      return norm
    }
    if hasKnownPointerLocation {
      return lastPointerNormalized
    }
    return clampNormalized(normalizedPointProvider?(pt) ?? CGPoint(x: 0.5, y: 0.5))
  }

  private func cancelPendingSyntheticRelease(flushRelease: Bool) {
    guard let work = pendingSyntheticReleaseWorkItem else { return }
    work.cancel()
    pendingSyntheticReleaseWorkItem = nil
    if flushRelease {
      onPointerEvent?(lastPointerNormalized.x, lastPointerNormalized.y, [])
    }
  }

  private func endActiveScrollIfNeeded() {
    if isContinuousScrollActive {
      isContinuousScrollActive = false
      onScrollEvent?(activeScrollAnchor.x, activeScrollAnchor.y, 0, 0, .ended)
    }
    if isDiscreteScrollActive {
      isDiscreteScrollActive = false
      onScrollEvent?(activeScrollAnchor.x, activeScrollAnchor.y, 0, 0, .ended)
    }
    smoothedContinuousScrollVelocity = .zero
    continuousScrollHasMoved = false
  }

  private func catchScrollMomentumIfNeeded() {
    guard isScrollMomentumActive else { return }
    isScrollMomentumActive = false
    if CACurrentMediaTime() <= scrollMomentumExpiresAt {
      onScrollEvent?(scrollMomentumAnchor.x, scrollMomentumAnchor.y, 0, 0, .momentumEnded)
    }
  }

  private func clampNormalized(_ point: CGPoint) -> CGPoint {
    CGPoint(
      x: min(max(point.x, 0), 1),
      y: min(max(point.y, 0), 1)
    )
  }

  // MARK: - UIPointerInteractionDelegate

  public func pointerInteraction(
    _ interaction: UIPointerInteraction,
    regionFor request: UIPointerRegionRequest,
    defaultRegion: UIPointerRegion
  ) -> UIPointerRegion? {
    guard !isPointerBlocked else {
      isHiddenPointerRegionActive = false
      isHoveringInsideContent = false
      emitHardwareCursorState(visible: false)
      return nil
    }
    let contentRect = activeContentRectInViewProvider?() ?? .zero
    guard contentRect.width > 1, contentRect.height > 1 else {
      isHiddenPointerRegionActive = false
      isHoveringInsideContent = false
      if !isActiveGestureRetainingCursor {
        emitHardwareCursorState(visible: false)
      }
      return nil
    }
    guard contentRect.contains(request.location),
          isPointInsideContentProvider?(request.location) ?? true
    else {
      isHiddenPointerRegionActive = false
      isHoveringInsideContent = false
      if !isActiveGestureRetainingCursor {
        emitHardwareCursorState(visible: false)
      }
      return nil
    }

    isHiddenPointerRegionActive = true
    if heldStrokeButtons.isEmpty && !isThreeFingerDragActive {
      let norm = clampNormalized(normalizedPointProvider?(request.location) ?? lastPointerNormalized)
      lastPointerNormalized = norm
      hasKnownPointerLocation = true
      onCursorNormalizedMoved?(norm)
      emitHardwareCursorState(visible: true, normalized: norm)
    } else {
      emitHardwareCursorState(visible: true, normalized: lastPointerNormalized)
    }
    return UIPointerRegion(rect: contentRect, identifier: Self.pointerHiddenRegionIdentifier)
  }

  public func pointerInteraction(
    _ interaction: UIPointerInteraction,
    styleFor region: UIPointerRegion
  ) -> UIPointerStyle? {
    UIPointerStyle.hidden()
  }

  public func pointerInteraction(
    _ interaction: UIPointerInteraction,
    willEnter region: UIPointerRegion,
    animator: any UIPointerInteractionAnimating
  ) {
    guard (region.identifier as? String) == Self.pointerHiddenRegionIdentifier else { return }
    isHiddenPointerRegionActive = true
    if !isPointerBlocked && hasKnownPointerLocation {
      emitHardwareCursorState(visible: true, normalized: lastPointerNormalized)
    }
  }

  public func pointerInteraction(
    _ interaction: UIPointerInteraction,
    willExit region: UIPointerRegion,
    animator: any UIPointerInteractionAnimating
  ) {
    guard (region.identifier as? String) == Self.pointerHiddenRegionIdentifier else { return }
    isHiddenPointerRegionActive = false
    if !isActiveGestureRetainingCursor {
      isHoveringInsideContent = false
      emitHardwareCursorState(visible: false)
    }
  }

  // MARK: - UIGestureRecognizerDelegate

  public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
    guard owns(gestureRecognizer) else { return true }
    guard !(isInputBlockedProvider?() ?? false) else { return false }

    if gestureRecognizer === hoverGestureRecognizer {
      guard event.type == .hover else { return false }
      if let touches = event.allTouches, !touches.isEmpty {
        return touches.contains { $0.type == .indirectPointer }
      }
      return true
    }

    if gestureRecognizer === continuousScrollGestureRecognizer
      || gestureRecognizer === discreteScrollGestureRecognizer
    {
      return event.type == .scroll
    }

    if gestureRecognizer === pinchGestureRecognizer {
      if event.type == .transform {
        return true
      }
      if event.type == .touches, let touches = event.allTouches, !touches.isEmpty {
        return touches.allSatisfy { $0.type == .indirectPointer }
      }
      return false
    }

    if gestureRecognizer === strokeGestureRecognizer || gestureRecognizer === threeFingerDragGestureRecognizer {
      return event.type == .touches
    }

    return false
  }

  public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    guard owns(gestureRecognizer) else { return true }
    guard !(isInputBlockedProvider?() ?? false) else { return false }

    if gestureRecognizer === continuousScrollGestureRecognizer
      || gestureRecognizer === discreteScrollGestureRecognizer
    {
      return false
    }

    guard touch.type == .indirectPointer else { return false }

    if gestureRecognizer === strokeGestureRecognizer || gestureRecognizer === threeFingerDragGestureRecognizer,
       let hostView = attachedView
    {
      return isPointInsideContentProvider?(touch.location(in: hostView)) ?? true
    }

    return true
  }

  public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard owns(gestureRecognizer) else { return true }
    guard !(isInputBlockedProvider?() ?? false) else { return false }

    if gestureRecognizer === continuousScrollGestureRecognizer
      || gestureRecognizer === discreteScrollGestureRecognizer
      || gestureRecognizer === pinchGestureRecognizer
    {
      if let hostView = attachedView {
        let pt = gestureRecognizer.location(in: hostView)
        if pt.x.isFinite && pt.y.isFinite && pt != .zero {
          return isPointInsideContentProvider?(pt) ?? true
        }
        return hasKnownPointerLocation
      }
    }

    return true
  }

  public func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    guard owns(gestureRecognizer), owns(otherGestureRecognizer) else { return false }

    if gestureRecognizer === hoverGestureRecognizer || otherGestureRecognizer === hoverGestureRecognizer {
      return true
    }

    let isScrollGesture: (UIGestureRecognizer) -> Bool = { rec in
      rec === self.continuousScrollGestureRecognizer || rec === self.discreteScrollGestureRecognizer
    }
    if (gestureRecognizer === pinchGestureRecognizer && isScrollGesture(otherGestureRecognizer))
      || (otherGestureRecognizer === pinchGestureRecognizer && isScrollGesture(gestureRecognizer))
    {
      return true
    }

    return false
  }
}
