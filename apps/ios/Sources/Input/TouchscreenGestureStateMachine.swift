import CoreGraphics
import Foundation
import PinnaceProtocol

/// Explicit state machine for direct-touch interaction: tap, double-tap, 0.5s long-press context menu
/// (right-click on stationary release, left-button drag when moved after long press),
/// single-finger inertial scroll, and two-finger native pinch-to-magnify forwarded to macOS.
public struct TouchscreenGestureStateMachine: Sendable {
  public enum State: Equatable, Sendable {
    case idle
    case dragging(isEdgeResize: Bool, current: CGPoint)
    case longPressArmed(origin: CGPoint, isEdgeResize: Bool)
    case scrolling(anchor: CGPoint, hasMoved: Bool)
    case scrollMomentum(anchor: CGPoint)
    case pinching(anchor: CGPoint)
  }

  public enum RecognizedTapKind: Equatable, Sendable {
    case single
    case double
    case triple
  }

  private struct TapRecord: Equatable, Sendable {
    let point: CGPoint
    let time: TimeInterval
    let count: Int
  }

  public private(set) var state: State = .idle
  public private(set) var lastTapKind: RecognizedTapKind?

  public let doubleTapWindow: TimeInterval = 0.35
  public let doubleTapNormalizedTolerance: Double = 0.06
  public let edgeResizeInsetPoints: CGFloat = 18.0
  public let longPressDragThresholdPoints: CGFloat = 10.0
  public let longPressDragThresholdNormalized: Double = 0.025
  public let momentumVelocityThreshold: CGFloat = 80.0
  public let pinchDeadzone: CGFloat = 0.01
  public let maxMagnifyDelta: Double = 0.5

  private var lastTap: TapRecord?
  private var lastScrollTranslation: CGPoint = .zero
  private var lastPinchScale: CGFloat = 1.0
  private var pinchActivated = false

  public init() {}

  /// Ends any ongoing host scroll glide when a new touch lands on the canvas.
  public mutating func catchMomentumIfNeeded() -> [GestureAction] {
    guard case .scrollMomentum(let anchor) = state else { return [] }
    state = .idle
    return [.scroll(x: anchor.x, y: anchor.y, dx: 0, dy: 0, phase: .momentumEnded)]
  }

  /// Handles single-finger tap and preserves the first tap coordinate on rapid consecutive taps
  /// so macOS `PointerInjector`'s `< 8pt` double-click check recognizes double/triple clicks reliably.
  public mutating func handleTap(
    at normalizedPoint: CGPoint,
    timestamp: TimeInterval,
    contentZoomScale: CGFloat = 1.0
  ) -> [GestureAction] {
    var actions = catchMomentumIfNeeded()
    let point = Self.clamp(normalizedPoint)
    let effectiveTolerance = doubleTapNormalizedTolerance / Double(max(1.0, contentZoomScale))

    let target: CGPoint
    let nextCount: Int
    if let prev = lastTap,
       timestamp - prev.time <= doubleTapWindow,
       hypot(point.x - prev.point.x, point.y - prev.point.y) <= effectiveTolerance
    {
      target = prev.point
      nextCount = prev.count >= 3 ? 1 : prev.count + 1
    } else {
      target = point
      nextCount = 1
    }

    lastTap = TapRecord(point: target, time: timestamp, count: nextCount)
    lastTapKind = switch nextCount {
    case 2: .double
    case 3: .triple
    default: .single
    }

    actions.append(.pointer(x: target.x, y: target.y, buttons: []))
    actions.append(.pointer(x: target.x, y: target.y, buttons: .left))
    actions.append(.delayedPointerRelease(x: target.x, y: target.y, delayMs: 25))
    actions.append(.cursorVisual(normalized: target, style: .touchTap, visible: true))
    return actions
  }

  /// Emits an immediate double-click sequence at `normalizedPoint` (used for programmatic/explicit double-tap paths).
  public mutating func handleExplicitDoubleTap(at normalizedPoint: CGPoint) -> [GestureAction] {
    var actions = catchMomentumIfNeeded()
    let point = Self.clamp(normalizedPoint)
    lastTap = nil
    lastTapKind = .double
    actions.append(.pointer(x: point.x, y: point.y, buttons: []))
    actions.append(.pointer(x: point.x, y: point.y, buttons: .left))
    actions.append(.pointer(x: point.x, y: point.y, buttons: []))
    actions.append(.pointer(x: point.x, y: point.y, buttons: .left))
    actions.append(.delayedPointerRelease(x: point.x, y: point.y, delayMs: 25))
    actions.append(.cursorVisual(normalized: point, style: .touchTap, visible: true))
    return actions
  }

  /// Arms a 0.5s long press: stationary release emits right-click (`辅助点按`), while moving past the drag
  /// threshold transitions smoothly into left-button drag (`拖拽`, including edge resize) without firing right-click.
  public mutating func handleLongPress(phase: GesturePhase, at normalizedPoint: CGPoint) -> [GestureAction] {
    let point = Self.clamp(normalizedPoint)
    return processLongPress(phase: phase, point: point, isEdge: false, viewDistance: nil)
  }

  /// View-space overload of `handleLongPress` preserving pixel drag threshold and 18pt edge-resize snapping.
  public mutating func handleLongPress(
    phase: GesturePhase,
    atViewPoint viewPoint: CGPoint,
    inVideoRect videoRect: CGRect
  ) -> [GestureAction] {
    let (point, isEdge) = Self.normalizedPoint(
      from: viewPoint,
      in: videoRect,
      snapEdgeInset: phase == .began ? edgeResizeInsetPoints : nil
    )
    let pixelDistance: CGFloat? = if case .longPressArmed(let origin, _) = state {
      hypot((point.x - origin.x) * videoRect.width, (point.y - origin.y) * videoRect.height)
    } else {
      nil
    }
    return processLongPress(phase: phase, point: point, isEdge: isEdge, viewDistance: pixelDistance)
  }

  private mutating func processLongPress(
    phase: GesturePhase,
    point: CGPoint,
    isEdge: Bool,
    viewDistance: CGFloat?
  ) -> [GestureAction] {
    switch phase {
    case .began:
      var actions = catchMomentumIfNeeded()
      lastTap = nil
      state = .longPressArmed(origin: point, isEdgeResize: isEdge)
      actions.append(.haptic(style: .light))
      actions.append(.cursorVisual(normalized: point, style: .touchLongPress, visible: true))
      return actions

    case .changed:
      switch state {
      case .longPressArmed(let origin, let armedEdge):
        let normDist = hypot(point.x - origin.x, point.y - origin.y)
        let movedBeyondThreshold = if let viewDistance {
          viewDistance >= longPressDragThresholdPoints || normDist >= longPressDragThresholdNormalized
        } else {
          normDist >= longPressDragThresholdNormalized
        }
        guard movedBeyondThreshold else { return [] }
        state = .dragging(isEdgeResize: armedEdge, current: point)
        return [
          .haptic(style: .medium),
          .pointer(x: origin.x, y: origin.y, buttons: []),
          .pointer(x: origin.x, y: origin.y, buttons: .left),
          .pointer(x: point.x, y: point.y, buttons: .left),
          .cursorVisual(normalized: point, style: .touchDrag, visible: true),
        ]

      case .dragging(let existingEdge, _):
        state = .dragging(isEdgeResize: existingEdge, current: point)
        return [
          .pointer(x: point.x, y: point.y, buttons: .left),
          .cursorVisual(normalized: point, style: .touchDrag, visible: true),
        ]

      default:
        return []
      }

    case .ended:
      switch state {
      case .longPressArmed(let origin, _):
        state = .idle
        return [
          .haptic(style: .medium),
          .pointer(x: origin.x, y: origin.y, buttons: []),
          .pointer(x: origin.x, y: origin.y, buttons: .right),
          .delayedPointerRelease(x: origin.x, y: origin.y, delayMs: 30),
          .cursorVisual(normalized: origin, style: .hidden, visible: false),
        ]

      case .dragging:
        state = .idle
        return [
          .pointer(x: point.x, y: point.y, buttons: []),
          .cursorVisual(normalized: point, style: .hidden, visible: false),
        ]

      default:
        return [.cursorVisual(normalized: point, style: .hidden, visible: false)]
      }

    case .cancelled:
      switch state {
      case .dragging(_, let current):
        state = .idle
        return [
          .pointer(x: current.x, y: current.y, buttons: []),
          .cursorVisual(normalized: current, style: .hidden, visible: false),
        ]
      case .longPressArmed(let origin, _):
        state = .idle
        return [.cursorVisual(normalized: origin, style: .hidden, visible: false)]
      default:
        return [.cursorVisual(normalized: point, style: .hidden, visible: false)]
      }
    }
  }

  /// Handles single-finger drag for text selection, window moving, or edge-anchored window resizing.
  public mutating func handleDrag(
    phase: GesturePhase,
    atViewPoint viewPoint: CGPoint,
    inVideoRect videoRect: CGRect
  ) -> [GestureAction] {
    switch phase {
    case .began:
      var actions = catchMomentumIfNeeded()
      lastTap = nil
      let (norm, isEdge) = Self.normalizedPoint(
        from: viewPoint,
        in: videoRect,
        snapEdgeInset: edgeResizeInsetPoints
      )
      state = .dragging(isEdgeResize: isEdge, current: norm)
      actions.append(.pointer(x: norm.x, y: norm.y, buttons: []))
      actions.append(.pointer(x: norm.x, y: norm.y, buttons: .left))
      actions.append(.cursorVisual(normalized: norm, style: .touchDrag, visible: true))
      return actions

    case .changed:
      let (norm, _) = Self.normalizedPoint(from: viewPoint, in: videoRect, snapEdgeInset: nil)
      let isEdge: Bool = if case .dragging(let existingEdge, _) = state {
        existingEdge
      } else {
        false
      }
      state = .dragging(isEdgeResize: isEdge, current: norm)
      return [
        .pointer(x: norm.x, y: norm.y, buttons: .left),
        .cursorVisual(normalized: norm, style: .touchDrag, visible: true),
      ]

    case .ended, .cancelled:
      let (norm, _) = Self.normalizedPoint(from: viewPoint, in: videoRect, snapEdgeInset: nil)
      state = .idle
      return [
        .pointer(x: norm.x, y: norm.y, buttons: []),
        .cursorVisual(normalized: norm, style: .hidden, visible: false),
      ]
    }
  }

  /// Translates two-finger pan into trackpad-phased scroll events with inertial momentum on flick.
  public mutating func handleScroll(
    phase: GesturePhase,
    anchorNormalized: CGPoint,
    translation: CGPoint,
    velocity: CGPoint,
    viewportSize: CGSize
  ) -> [GestureAction] {
    if case .pinching = state { return [] }
    let anchor = Self.clamp(anchorNormalized)
    let width = max(1.0, viewportSize.width)
    let height = max(1.0, viewportSize.height)

    switch phase {
    case .began:
      var actions = catchMomentumIfNeeded()
      lastScrollTranslation = translation
      state = .scrolling(anchor: anchor, hasMoved: false)
      actions.append(.scroll(x: anchor.x, y: anchor.y, dx: 0, dy: 0, phase: .began))
      return actions

    case .changed:
      let dx = Double((translation.x - lastScrollTranslation.x) / width)
      let dy = Double((translation.y - lastScrollTranslation.y) / height)
      lastScrollTranslation = translation
      guard dx != 0 || dy != 0 else { return [] }
      state = .scrolling(anchor: anchor, hasMoved: true)
      return [.scroll(x: anchor.x, y: anchor.y, dx: dx, dy: dy, phase: .changed)]

    case .ended:
      var actions: [GestureAction] = [.scroll(x: anchor.x, y: anchor.y, dx: 0, dy: 0, phase: .ended)]
      if hypot(velocity.x, velocity.y) > momentumVelocityThreshold {
        actions.append(
          .scroll(
            x: anchor.x,
            y: anchor.y,
            dx: Double(velocity.x / width),
            dy: Double(velocity.y / height),
            phase: .momentumBegan
          )
        )
        state = .scrollMomentum(anchor: anchor)
      } else {
        state = .idle
      }
      lastScrollTranslation = .zero
      return actions

    case .cancelled:
      lastScrollTranslation = .zero
      state = .idle
      return [.scroll(x: anchor.x, y: anchor.y, dx: 0, dy: 0, phase: .ended)]
    }
  }

  /// Handles two-finger pinch by forwarding native macOS `.magnify` events anchored at the pinch center.
  public mutating func handlePinch(
    phase: GesturePhase,
    anchorNormalized: CGPoint,
    scale: CGFloat
  ) -> [GestureAction] {
    let anchor = Self.clamp(anchorNormalized)
    switch phase {
    case .began:
      var actions = catchMomentumIfNeeded()
      if case .scrolling(let scrollAnchor, _) = state {
        actions.append(.scroll(x: scrollAnchor.x, y: scrollAnchor.y, dx: 0, dy: 0, phase: .ended))
        lastScrollTranslation = .zero
      }
      lastPinchScale = (scale.isFinite && scale > 0.001) ? scale : 1.0
      pinchActivated = false
      state = .pinching(anchor: anchor)
      actions.append(.magnify(x: anchor.x, y: anchor.y, amount: 0, phase: .began))
      return actions

    case .changed:
      guard scale.isFinite, scale > 0.001 else { return [] }
      if !pinchActivated, abs(scale - 1.0) < pinchDeadzone {
        return []
      }
      pinchActivated = true
      let rawDelta = Double((scale / max(0.001, lastPinchScale)) - 1.0)
      lastPinchScale = scale
      let clampedDelta = min(max(rawDelta, -maxMagnifyDelta), maxMagnifyDelta)
      state = .pinching(anchor: anchor)
      guard clampedDelta != 0 else { return [] }
      return [.magnify(x: anchor.x, y: anchor.y, amount: clampedDelta, phase: .changed)]

    case .ended, .cancelled:
      lastPinchScale = 1.0
      pinchActivated = false
      state = .idle
      return [.magnify(x: anchor.x, y: anchor.y, amount: 0, phase: .ended)]
    }
  }

  /// Safely clears in-progress drags, scroll momentum, or pinch magnify when switching modes or tearing down.
  public mutating func reset() -> [GestureAction] {
    var actions: [GestureAction] = []
    switch state {
    case .dragging(_, let current):
      actions.append(.pointer(x: current.x, y: current.y, buttons: []))
      actions.append(.cursorVisual(normalized: current, style: .hidden, visible: false))
    case .longPressArmed(let origin, _):
      actions.append(.cursorVisual(normalized: origin, style: .hidden, visible: false))
    case .scrolling(let anchor, _):
      actions.append(.scroll(x: anchor.x, y: anchor.y, dx: 0, dy: 0, phase: .ended))
    case .scrollMomentum(let anchor):
      actions.append(.scroll(x: anchor.x, y: anchor.y, dx: 0, dy: 0, phase: .momentumEnded))
    case .pinching(let anchor):
      actions.append(.magnify(x: anchor.x, y: anchor.y, amount: 0, phase: .ended))
    case .idle:
      break
    }
    lastTap = nil
    lastScrollTranslation = .zero
    lastPinchScale = 1.0
    pinchActivated = false
    state = .idle
    return actions
  }

  private static func clamp(_ point: CGPoint) -> CGPoint {
    CGPoint(
      x: min(max(point.x, 0), 1),
      y: min(max(point.y, 0), 1)
    )
  }

  private static func normalizedPoint(
    from viewPoint: CGPoint,
    in videoRect: CGRect,
    snapEdgeInset: CGFloat?
  ) -> (point: CGPoint, isEdgeResize: Bool) {
    let width = max(1.0, videoRect.width)
    let height = max(1.0, videoRect.height)
    var nx = min(max((viewPoint.x - videoRect.minX) / width, 0), 1)
    var ny = min(max((viewPoint.y - videoRect.minY) / height, 0), 1)
    var isEdge = false

    if let inset = snapEdgeInset {
      let leftDist = viewPoint.x - videoRect.minX
      let rightDist = videoRect.maxX - viewPoint.x
      let topDist = viewPoint.y - videoRect.minY
      let bottomDist = videoRect.maxY - viewPoint.y
      let borderX = min(0.02, 2.0 / width)
      let borderY = min(0.02, 2.0 / height)

      if leftDist >= -inset && leftDist <= inset {
        nx = borderX
        isEdge = true
      } else if rightDist >= -inset && rightDist <= inset {
        nx = 1.0 - borderX
        isEdge = true
      }

      if topDist >= -inset && topDist <= inset {
        ny = borderY
        isEdge = true
      } else if bottomDist >= -inset && bottomDist <= inset {
        ny = 1.0 - borderY
        isEdge = true
      }
    }

    return (CGPoint(x: nx, y: ny), isEdge)
  }
}
