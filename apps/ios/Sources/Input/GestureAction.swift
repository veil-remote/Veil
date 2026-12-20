import CoreGraphics
import Foundation
import PinnaceProtocol

/// Normalized lifecycle phase forwarded from UIKit recognizers into pure gesture state machines.
public enum GesturePhase: Equatable, Sendable {
  case began
  case changed
  case ended
  case cancelled
}

/// Visual state for the on-screen touch ripple or relative trackpad pointer overlay.
public enum CursorVisualStyle: Equatable, Sendable {
  case hidden
  case touchTap
  case touchDrag
  case touchLongPress
  case trackpadHover
  case trackpadClick
  case trackpadDrag
}

/// Tactile feedback style triggered on state-machine transitions.
public enum HapticStyle: Equatable, Sendable {
  case light
  case medium
}

/// Single step of a live Settings gesture demonstration produced by the real gesture state machines.
public struct GestureDemoFrame: Equatable, Sendable {
  public let delayMs: Int
  public let fingerPoints: [CGPoint]
  public let actions: [GestureAction]

  public init(delayMs: Int, fingerPoints: [CGPoint], actions: [GestureAction]) {
    self.delayMs = delayMs
    self.fingerPoints = fingerPoints
    self.actions = actions
  }
}

/// Pure output actions and single-source-of-truth behavior catalog produced by
/// `TouchscreenGestureStateMachine` and `TrackpadGestureStateMachine`.
///
/// Gesture Conflict Resolution Rules:
/// - **Touchscreen (`InteractionMode.touchscreen`)**:
///   1. `点按` (`touchTap`) / `连按两次` (`touchDoubleTap`) vs `滚动` (`touchScroll`) vs `辅助点按`/`拖拽`:
///      `singleTapGesture` calls `require(toFail: oneFingerPanGesture)` and `require(toFail: longPressGesture)`,
///      so immediate swiping or holding never misfires a click.
///   2. `滚动` (`touchScroll`) vs `辅助点按`/`拖拽` (`0.5s` long press):
///      An immediate 1-finger pan (`> 14 pt` before `0.5s`) fails `longPressGesture` (`allowableMovement = 14`)
///      and enters `oneFingerPanGesture` -> inertial `.scroll`. Conversely, holding still for `0.5s` starts
///      `longPressGesture` (entering `.longPressArmed` without emitting `.right` yet) and locks out
///      `oneFingerPanGesture`.
///   3. `辅助点按` (`touchSecondaryClick`) vs `拖拽` (`touchDrag`):
///      While `.longPressArmed`, lifting the finger within `< 10 pt` (`< 0.025` normalized) emits `.right`
///      click (`辅助点按`); dragging `>= 10 pt` transitions to `.dragging` holding `.left` (`拖拽`) and
///      releases `.left` on lift without emitting `.right` or `.scroll`.
///   4. `放大或缩小` (`touchZoom`): single-window mode forwards native macOS `.magnify` events anchored at
///      the pinch center; built-in full-desktop mode drives local viewport zoom/pan (`1.0x...4.0x`).
///
/// - **Trackpad (`InteractionMode.trackpad`)**:
///   1. `移动指针` (`trackpadMove`) vs `轻点来点按` (`trackpadTapClick`) vs `拖拽` (`trackpadDrag`):
///      `singleTapGesture` requires `oneFingerPanGesture` and `longPressGesture` to fail. Immediate 1-finger
///      pan drives relative pointer movement; 1-finger tap clicks at `targetCursor` (not finger location);
///      0.5s 1-finger hold enters `.longPressDragging` holding `.left` while dragging at `targetCursor`.
///   2. `辅助点按` (`trackpadSecondaryClick`) vs `滚动` (`trackpadScroll`) vs `放大或缩小` (`trackpadZoom`):
///      `twoFingerTapGesture` requires `twoFingerScrollGesture`, `pinchGesture`, and `twoFingerDoubleTapGesture`
///      to fail so two-finger scrolling, pinching, or HUD toggles never misfire right-click; `handleScroll` is
///      additionally suppressed whenever `state == .magnifying`, local zoom pinch is active, or `isDragging`.
///      In built-in full-desktop mode, pinching zooms the local viewport while moving the cursor near the
///      visible edge band smoothly pans the viewport; rotation and two-finger double-tap Smart Zoom are suppressed.
public enum GestureAction: Equatable, Sendable {
  case pointer(x: Double, y: Double, buttons: PointerButtons)
  case delayedPointerRelease(x: Double, y: Double, delayMs: Int)
  case scroll(x: Double, y: Double, dx: Double, dy: Double, phase: ScrollGesturePhase)
  case magnify(x: Double, y: Double, amount: Double, phase: MagnifyPhase)
  case keyCombo(modifiers: [UInt32], keysym: UInt32)
  case haptic(style: HapticStyle)
  case cursorVisual(normalized: CGPoint, style: CursorVisualStyle, visible: Bool)

  /// Unified 6-row behavior definitions shared identically by Settings UI, live state machines, and demonstrations.
  public enum Behavior: String, CaseIterable, Hashable, Sendable, Identifiable {
    case touchTap
    case touchDoubleTap
    case touchSecondaryClick
    case touchDrag
    case touchScroll
    case touchZoom

    case trackpadMove
    case trackpadTapClick
    case trackpadSecondaryClick
    case trackpadDrag
    case trackpadScroll
    case trackpadZoom

    public var id: String { rawValue }

    public var interactionMode: InteractionMode {
      switch self {
      case .touchTap, .touchDoubleTap, .touchSecondaryClick, .touchDrag, .touchScroll, .touchZoom:
        .touchscreen
      case .trackpadMove, .trackpadTapClick, .trackpadSecondaryClick, .trackpadDrag, .trackpadScroll, .trackpadZoom:
        .trackpad
      }
    }

    public var title: String {
      switch self {
      case .touchTap: "点按"
      case .touchDoubleTap: "连按两次"
      case .touchSecondaryClick: "辅助点按"
      case .touchDrag: "拖拽"
      case .touchScroll: "滚动"
      case .touchZoom: "放大或缩小"
      case .trackpadMove: "移动指针"
      case .trackpadTapClick: "轻点来点按"
      case .trackpadSecondaryClick: "辅助点按"
      case .trackpadDrag: "拖拽"
      case .trackpadScroll: "滚动"
      case .trackpadZoom: "放大或缩小"
      }
    }

    public var subtitle: String {
      switch self {
      case .touchTap: "单指轻点"
      case .touchDoubleTap: "单指快速点两下"
      case .touchSecondaryClick: "单指长按后松开"
      case .touchDrag: "单指长按后拖移"
      case .touchScroll: "单指滑动，内容跟随手指移动"
      case .touchZoom: "单窗口双指捏合缩放内容；完整桌面双指捏合缩放并拖动画面"
      case .trackpadMove: "单指滑动"
      case .trackpadTapClick: "单指轻点，点按指针所在的位置"
      case .trackpadSecondaryClick: "双指点按"
      case .trackpadDrag: "单指长按后拖移"
      case .trackpadScroll: "双指滑动，内容跟随手指移动"
      case .trackpadZoom: "单窗口双指捏合缩放内容；完整桌面双指捏合缩放画面，指针靠边自动跟随"
      }
    }
  }

  public static func behaviors(for mode: InteractionMode) -> [Behavior] {
    switch mode {
    case .touchscreen:
      [.touchTap, .touchDoubleTap, .touchSecondaryClick, .touchDrag, .touchScroll, .touchZoom]
    case .trackpad:
      [.trackpadMove, .trackpadTapClick, .trackpadSecondaryClick, .trackpadDrag, .trackpadScroll, .trackpadZoom]
    }
  }

  public static func footerText(for mode: InteractionMode) -> String {
    switch mode {
    case .touchscreen: "直观，简单的触控操作。"
    case .trackpad: "操作鼠标，获得更为精确的操作体验。"
    }
  }

  /// Generates Settings demo frames by feeding synthetic phases into the real `TouchscreenGestureStateMachine`
  /// or `TrackpadGestureStateMachine` so illustrations share the exact same `GestureAction` pipeline as live input.
  public static func simulateDemoFrames(for behavior: Behavior) -> [GestureDemoFrame] {
    switch behavior {
    case .touchTap:
      var sm = TouchscreenGestureStateMachine()
      let target = CGPoint(x: 0.77, y: 0.16)
      return [
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [target],
          actions: sm.handleTap(at: target, timestamp: 1.0)
        ),
      ]

    case .touchDoubleTap:
      var sm = TouchscreenGestureStateMachine()
      let target = CGPoint(x: 0.77, y: 0.16)
      return [
        GestureDemoFrame(
          delayMs: 140,
          fingerPoints: [target],
          actions: sm.handleTap(at: target, timestamp: 1.0)
        ),
        GestureDemoFrame(
          delayMs: 200,
          fingerPoints: [target],
          actions: sm.handleTap(at: target, timestamp: 1.15)
        ),
      ]

    case .touchSecondaryClick:
      var sm = TouchscreenGestureStateMachine()
      let target = CGPoint(x: 0.77, y: 0.16)
      return [
        GestureDemoFrame(
          delayMs: 380,
          fingerPoints: [target],
          actions: sm.handleLongPress(phase: .began, at: target)
        ),
        GestureDemoFrame(
          delayMs: 360,
          fingerPoints: [target],
          actions: sm.handleLongPress(phase: .ended, at: target)
        ),
      ]

    case .touchDrag:
      var sm = TouchscreenGestureStateMachine()
      let rect = CGRect(x: 0, y: 0, width: 200, height: 400)
      let p0 = CGPoint(x: 0.75, y: 0.16)
      let p1 = CGPoint(x: 0.54, y: 0.25)
      let p2 = CGPoint(x: 0.34, y: 0.34)
      let toView: (CGPoint) -> CGPoint = { pt in
        CGPoint(x: pt.x * rect.width, y: pt.y * rect.height)
      }
      return [
        GestureDemoFrame(
          delayMs: 320,
          fingerPoints: [p0],
          actions: sm.handleLongPress(phase: .began, atViewPoint: toView(p0), inVideoRect: rect)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [p1],
          actions: sm.handleLongPress(phase: .changed, atViewPoint: toView(p1), inVideoRect: rect)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [p2],
          actions: sm.handleLongPress(phase: .changed, atViewPoint: toView(p2), inVideoRect: rect)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [p2],
          actions: sm.handleLongPress(phase: .ended, atViewPoint: toView(p2), inVideoRect: rect)
        ),
      ]

    case .touchScroll:
      var sm = TouchscreenGestureStateMachine()
      let viewport = CGSize(width: 200, height: 400)
      let anchor = CGPoint(x: 0.52, y: 0.56)
      return [
        GestureDemoFrame(
          delayMs: 140,
          fingerPoints: [CGPoint(x: 0.52, y: 0.68)],
          actions: sm.handleScroll(phase: .began, anchorNormalized: anchor, translation: .zero, velocity: .zero, viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [CGPoint(x: 0.52, y: 0.52)],
          actions: sm.handleScroll(phase: .changed, anchorNormalized: anchor, translation: CGPoint(x: 0, y: -56), velocity: CGPoint(x: 0, y: -420), viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 280,
          fingerPoints: [CGPoint(x: 0.52, y: 0.38)],
          actions: sm.handleScroll(phase: .changed, anchorNormalized: anchor, translation: CGPoint(x: 0, y: -112), velocity: CGPoint(x: 0, y: -540), viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 280,
          fingerPoints: [CGPoint(x: 0.52, y: 0.38)],
          actions: sm.handleScroll(phase: .ended, anchorNormalized: anchor, translation: CGPoint(x: 0, y: -112), velocity: CGPoint(x: 0, y: -540), viewportSize: viewport)
        ),
      ]

    case .touchZoom:
      var sm = TouchscreenGestureStateMachine()
      let anchor = CGPoint(x: 0.50, y: 0.45)
      return [
        GestureDemoFrame(
          delayMs: 150,
          fingerPoints: [CGPoint(x: 0.44, y: 0.52), CGPoint(x: 0.58, y: 0.40)],
          actions: sm.handlePinch(phase: .began, anchorNormalized: anchor, scale: 1.0)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [CGPoint(x: 0.36, y: 0.58), CGPoint(x: 0.66, y: 0.34)],
          actions: sm.handlePinch(phase: .changed, anchorNormalized: anchor, scale: 1.18)
        ),
        GestureDemoFrame(
          delayMs: 320,
          fingerPoints: [CGPoint(x: 0.28, y: 0.64), CGPoint(x: 0.74, y: 0.28)],
          actions: sm.handlePinch(phase: .changed, anchorNormalized: anchor, scale: 1.32)
        ),
        GestureDemoFrame(
          delayMs: 220,
          fingerPoints: [CGPoint(x: 0.28, y: 0.64), CGPoint(x: 0.74, y: 0.28)],
          actions: sm.handlePinch(phase: .ended, anchorNormalized: anchor, scale: 1.32)
        ),
      ]

    case .trackpadMove:
      var sm = TrackpadGestureStateMachine()
      let viewport = CGSize(width: 200, height: 400)
      return [
        GestureDemoFrame(
          delayMs: 160,
          fingerPoints: [CGPoint(x: 0.36, y: 0.76)],
          actions: sm.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [CGPoint(x: 0.50, y: 0.70)],
          actions: sm.handleRelativeMove(phase: .changed, deltaView: CGPoint(x: 24, y: -42), velocityView: CGPoint(x: 260, y: -260), viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [CGPoint(x: 0.64, y: 0.64)],
          actions: sm.handleRelativeMove(phase: .changed, deltaView: CGPoint(x: 24, y: -42), velocityView: CGPoint(x: 280, y: -280), viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 240,
          fingerPoints: [CGPoint(x: 0.64, y: 0.64)],
          actions: sm.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
        ),
      ]

    case .trackpadTapClick:
      var sm = TrackpadGestureStateMachine()
      let viewport = CGSize(width: 200, height: 400)
      _ = sm.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
      let glide1 = sm.handleRelativeMove(phase: .changed, deltaView: CGPoint(x: -28, y: -76), velocityView: CGPoint(x: 180, y: 240), viewportSize: viewport)
      let glide2 = sm.handleRelativeMove(phase: .changed, deltaView: CGPoint(x: -14, y: -38), velocityView: CGPoint(x: 120, y: 120), viewportSize: viewport)
      _ = sm.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
      let tapActions = sm.handleTap(timestamp: 1.0)
      return [
        GestureDemoFrame(delayMs: 200, fingerPoints: [CGPoint(x: 0.56, y: 0.74)], actions: glide1),
        GestureDemoFrame(delayMs: 200, fingerPoints: [CGPoint(x: 0.56, y: 0.74)], actions: glide2),
        GestureDemoFrame(delayMs: 320, fingerPoints: [CGPoint(x: 0.56, y: 0.74)], actions: tapActions),
      ]

    case .trackpadSecondaryClick:
      var sm = TrackpadGestureStateMachine()
      let viewport = CGSize(width: 200, height: 400)
      _ = sm.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
      let moveToTarget = sm.handleRelativeMove(phase: .changed, deltaView: CGPoint(x: -40, y: -110), velocityView: CGPoint(x: 180, y: 220), viewportSize: viewport)
      _ = sm.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
      let rightClick = sm.handleTwoFingerTap()
      return [
        GestureDemoFrame(delayMs: 220, fingerPoints: [CGPoint(x: 0.44, y: 0.72), CGPoint(x: 0.62, y: 0.72)], actions: moveToTarget),
        GestureDemoFrame(delayMs: 420, fingerPoints: [CGPoint(x: 0.44, y: 0.72), CGPoint(x: 0.62, y: 0.72)], actions: rightClick),
      ]

    case .trackpadDrag:
      var sm = TrackpadGestureStateMachine()
      let viewport = CGSize(width: 200, height: 400)
      _ = sm.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
      let prep = sm.handleRelativeMove(phase: .changed, deltaView: CGPoint(x: -36, y: -110), velocityView: CGPoint(x: 180, y: 200), viewportSize: viewport)
      _ = sm.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
      return [
        GestureDemoFrame(delayMs: 180, fingerPoints: [CGPoint(x: 0.36, y: 0.74)], actions: prep),
        GestureDemoFrame(
          delayMs: 280,
          fingerPoints: [CGPoint(x: 0.36, y: 0.74)],
          actions: sm.handleLongPressDrag(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 280,
          fingerPoints: [CGPoint(x: 0.56, y: 0.70)],
          actions: sm.handleLongPressDrag(phase: .changed, deltaView: CGPoint(x: 34, y: 28), velocityView: CGPoint(x: 180, y: 140), viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 280,
          fingerPoints: [CGPoint(x: 0.56, y: 0.70)],
          actions: sm.handleLongPressDrag(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
        ),
      ]

    case .trackpadScroll:
      var sm = TrackpadGestureStateMachine()
      let viewport = CGSize(width: 200, height: 400)
      return [
        GestureDemoFrame(
          delayMs: 140,
          fingerPoints: [CGPoint(x: 0.42, y: 0.80), CGPoint(x: 0.58, y: 0.80)],
          actions: sm.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [CGPoint(x: 0.42, y: 0.68), CGPoint(x: 0.58, y: 0.68)],
          actions: sm.handleScroll(phase: .changed, translation: CGPoint(x: 0, y: -56), velocity: CGPoint(x: 0, y: -380), viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 280,
          fingerPoints: [CGPoint(x: 0.42, y: 0.58), CGPoint(x: 0.58, y: 0.58)],
          actions: sm.handleScroll(phase: .changed, translation: CGPoint(x: 0, y: -104), velocity: CGPoint(x: 0, y: -440), viewportSize: viewport)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [CGPoint(x: 0.42, y: 0.58), CGPoint(x: 0.58, y: 0.58)],
          actions: sm.handleScroll(phase: .ended, translation: CGPoint(x: 0, y: -104), velocity: CGPoint(x: 0, y: -440), viewportSize: viewport)
        ),
      ]

    case .trackpadZoom:
      var sm = TrackpadGestureStateMachine()
      return [
        GestureDemoFrame(
          delayMs: 150,
          fingerPoints: [CGPoint(x: 0.44, y: 0.74), CGPoint(x: 0.58, y: 0.68)],
          actions: sm.handlePinch(phase: .began, scale: 1.0)
        ),
        GestureDemoFrame(
          delayMs: 260,
          fingerPoints: [CGPoint(x: 0.36, y: 0.78), CGPoint(x: 0.66, y: 0.62)],
          actions: sm.handlePinch(phase: .changed, scale: 1.15)
        ),
        GestureDemoFrame(
          delayMs: 320,
          fingerPoints: [CGPoint(x: 0.28, y: 0.82), CGPoint(x: 0.74, y: 0.58)],
          actions: sm.handlePinch(phase: .changed, scale: 1.30)
        ),
        GestureDemoFrame(
          delayMs: 220,
          fingerPoints: [CGPoint(x: 0.28, y: 0.82), CGPoint(x: 0.74, y: 0.58)],
          actions: sm.handlePinch(phase: .ended, scale: 1.30)
        ),
      ]
    }
  }
}
