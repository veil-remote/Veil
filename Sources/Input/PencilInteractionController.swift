import CoreGraphics
import Foundation
import PinnaceProtocol
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Normalized stylus telemetry sample collected from iPadOS `UITouch` / `UIHoverGestureRecognizer`.
///
/// When connected to a Host Batch B peer declaring `HostFeature.stylusPressure`, `PencilInteractionController`
/// forwards normalized pressure (`0...1`) and tilt (`-1...1`) directly via `InputEvent.stylus`. On legacy
/// `v0.1.4` hosts, it smoothly degrades to hysteresis-gated `.pointer` events.
public struct PencilStrokeSample: Equatable, Sendable {
  public var normalizedPoint: CGPoint
  public var normalizedForce: CGFloat
  public var supportsForce: Bool
  public var altitudeAngle: CGFloat
  public var azimuthAngle: CGFloat
  public var zOffset: CGFloat

  public init(
    normalizedPoint: CGPoint,
    normalizedForce: CGFloat,
    supportsForce: Bool,
    altitudeAngle: CGFloat = .pi * 0.5,
    azimuthAngle: CGFloat = 0,
    zOffset: CGFloat = 0
  ) {
    self.normalizedPoint = normalizedPoint
    self.normalizedForce = normalizedForce
    self.supportsForce = supportsForce
    self.altitudeAngle = altitudeAngle
    self.azimuthAngle = azimuthAngle
    self.zOffset = zOffset
  }

  /// Maps UIKit Apple Pencil `altitudeAngle` (`0` flat .. `pi/2` upright) and `azimuthAngle` (`0` = +X right,
  /// `+pi/2` = +Y bottom/toward user) into normalized tablet tilt `(tiltX, tiltY)` in `[-1, 1]`.
  public static func normalizedTilt(
    altitudeAngle: CGFloat,
    azimuthAngle: CGFloat
  ) -> (tiltX: Float, tiltY: Float) {
    guard altitudeAngle.isFinite, azimuthAngle.isFinite else { return (0, 0) }
    let clampedAltitude = min(max(altitudeAngle, 0), .pi * 0.5)
    let magnitude = cos(clampedAltitude)
    let rawX = Float(min(max(magnitude * cos(azimuthAngle), -1), 1))
    let rawY = Float(min(max(magnitude * sin(azimuthAngle), -1), 1))
    return (abs(rawX) < 1e-6 ? 0 : rawX, abs(rawY) < 1e-6 ? 0 : rawY)
  }

  /// Returns finite normalized stylus force in `[0, 1]`, defaulting to `1.0` on non-force styluses.
  public var normalizedPressureFloat: Float {
    guard supportsForce else { return 1.0 }
    guard normalizedForce.isFinite else { return 0.0 }
    return Float(min(max(normalizedForce, 0), 1))
  }
}

/// Pure hysteresis state machine turning Apple Pencil touch force into clean `leftDown` / `drag` / `leftUp`
/// pointer transitions while preventing light accidental grazes from firing clicks.
public struct PencilPressureStateMachine: Equatable, Sendable {
  public static let defaultEngageThreshold: CGFloat = 0.08
  public static let defaultReleaseThreshold: CGFloat = 0.04

  public let engageThreshold: CGFloat
  public let releaseThreshold: CGFloat

  public private(set) var isEngaged: Bool = false
  public private(set) var lastSample: PencilStrokeSample?

  public init(
    engageThreshold: CGFloat = defaultEngageThreshold,
    releaseThreshold: CGFloat = defaultReleaseThreshold
  ) {
    self.engageThreshold = engageThreshold
    self.releaseThreshold = min(engageThreshold, releaseThreshold)
  }

  public mutating func processTouch(
    phase: GesturePhase,
    sample: PencilStrokeSample
  ) -> (emitPointer: Bool, buttons: PointerButtons, didJustEngage: Bool) {
    switch phase {
    case .began, .changed:
      lastSample = sample
      let wasEngaged = isEngaged
      if !sample.supportsForce {
        isEngaged = true
      } else if !isEngaged && sample.normalizedForce >= engageThreshold {
        isEngaged = true
      } else if isEngaged && sample.normalizedForce < releaseThreshold {
        isEngaged = false
      }
      let didJustEngage = !wasEngaged && isEngaged
      return (true, isEngaged ? .left : [], didJustEngage)

    case .ended, .cancelled:
      let wasEngaged = isEngaged
      isEngaged = false
      lastSample = nil
      guard wasEngaged else {
        return (false, [], false)
      }
      return (true, [], false)
    }
  }

  public mutating func reset() -> (wasEngaged: Bool, lastPoint: CGPoint?) {
    let wasEngaged = isEngaged
    let lastPoint = lastSample?.normalizedPoint
    isEngaged = false
    lastSample = nil
    return (wasEngaged, lastPoint)
  }
}

/// Lightweight reticle rendering Apple Pencil hover proximity (`zOffset`), tilt azimuth,
/// and engaged contact pressure without adding extra framing noise to the canvas.
final class PencilHoverCursorView: UIView {
  private let outerRingLayer = CAShapeLayer()
  private let centerDotLayer = CAShapeLayer()
  private let azimuthTickLayer = CAShapeLayer()
  private var isVisibleState = false

  override init(frame: CGRect) {
    super.init(frame: .zero)
    configureLayers()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func configureLayers() {
    isUserInteractionEnabled = false
    backgroundColor = .clear
    clipsToBounds = false
    layer.opacity = 0

    let ringSize: CGFloat = 18
    outerRingLayer.path = UIBezierPath(
      ovalIn: CGRect(x: -ringSize * 0.5, y: -ringSize * 0.5, width: ringSize, height: ringSize)
    ).cgPath
    outerRingLayer.fillColor = UIColor.clear.cgColor
    outerRingLayer.strokeColor = UIColor.white.withAlphaComponent(0.78).cgColor
    outerRingLayer.lineWidth = 1.25
    outerRingLayer.position = .zero
    layer.addSublayer(outerRingLayer)

    let tickPath = UIBezierPath()
    tickPath.move(to: CGPoint(x: ringSize * 0.5 + 1.5, y: 0))
    tickPath.addLine(to: CGPoint(x: ringSize * 0.5 + 5.5, y: 0))
    azimuthTickLayer.path = tickPath.cgPath
    azimuthTickLayer.strokeColor = UIColor.white.withAlphaComponent(0.68).cgColor
    azimuthTickLayer.lineWidth = 1.25
    azimuthTickLayer.lineCap = .round
    azimuthTickLayer.opacity = 0
    layer.addSublayer(azimuthTickLayer)

    let dotSize: CGFloat = 3.5
    centerDotLayer.path = UIBezierPath(
      ovalIn: CGRect(x: -dotSize * 0.5, y: -dotSize * 0.5, width: dotSize, height: dotSize)
    ).cgPath
    centerDotLayer.fillColor = UIColor.white.cgColor
    centerDotLayer.strokeColor = UIColor.black.withAlphaComponent(0.75).cgColor
    centerDotLayer.lineWidth = 0.75
    centerDotLayer.position = .zero
    layer.addSublayer(centerDotLayer)
  }

  func updateHover(
    at point: CGPoint,
    zOffset: CGFloat,
    altitudeAngle: CGFloat,
    azimuthAngle: CGFloat,
    showHoverRing: Bool
  ) {
    let clampedZ = min(max(zOffset, 0), 1)
    let ringScale = 0.72 + 0.42 * clampedZ
    let tiltFactor = max(0, min(1, ((.pi * 0.5) - altitudeAngle) / 0.8))

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.position = point
    outerRingLayer.transform = CATransform3DMakeScale(ringScale, ringScale, 1)
    outerRingLayer.fillColor = UIColor.white.withAlphaComponent(0.08 * (1.0 - clampedZ * 0.6)).cgColor
    outerRingLayer.strokeColor = UIColor.white.withAlphaComponent(showHoverRing ? 0.78 : 0.32).cgColor
    outerRingLayer.lineWidth = 1.25
    azimuthTickLayer.opacity = (showHoverRing && altitudeAngle < 1.35) ? Float(0.72 * tiltFactor) : 0
    azimuthTickLayer.transform = CATransform3DMakeRotation(azimuthAngle, 0, 0, 1)
    centerDotLayer.fillColor = UIColor.white.cgColor
    CATransaction.commit()

    setVisible(true)
  }

  func updateStroke(
    at point: CGPoint,
    normalizedForce: CGFloat,
    isEngaged: Bool,
    altitudeAngle: CGFloat,
    azimuthAngle: CGFloat
  ) {
    let clampedForce = min(max(normalizedForce, 0), 1)
    let accent = UIColor(red: 0.40, green: 0.72, blue: 1.0, alpha: 1.0)

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.position = point
    if isEngaged {
      let scale = 0.86 + 0.54 * clampedForce
      outerRingLayer.transform = CATransform3DMakeScale(scale, scale, 1)
      outerRingLayer.fillColor = accent.withAlphaComponent(0.14 + 0.24 * clampedForce).cgColor
      outerRingLayer.strokeColor = accent.withAlphaComponent(0.92).cgColor
      outerRingLayer.lineWidth = 1.4 + 0.8 * clampedForce
      centerDotLayer.fillColor = accent.cgColor
    } else {
      outerRingLayer.transform = CATransform3DMakeScale(0.74, 0.74, 1)
      outerRingLayer.fillColor = UIColor.clear.cgColor
      outerRingLayer.strokeColor = UIColor.white.withAlphaComponent(0.55).cgColor
      outerRingLayer.lineWidth = 1.15
      centerDotLayer.fillColor = UIColor.white.cgColor
    }
    azimuthTickLayer.opacity = altitudeAngle < 1.35 ? 0.55 : 0
    azimuthTickLayer.transform = CATransform3DMakeRotation(azimuthAngle, 0, 0, 1)
    CATransaction.commit()

    setVisible(true)
  }

  func hide() {
    setVisible(false)
  }

  private func setVisible(_ visible: Bool) {
    guard visible != isVisibleState else { return }
    isVisibleState = visible

    let currentOpacity = layer.presentation()?.opacity ?? layer.opacity
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: "pencilCursorOpacity")
    layer.opacity = visible ? 1.0 : 0.0
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = currentOpacity
    fade.toValue = Float(visible ? 1.0 : 0.0)
    fade.duration = 0.14
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.add(fade, forKey: "pencilCursorOpacity")
    CATransaction.commit()
  }
}

/// Dedicated single-stylus recognizer capturing coalesced Apple Pencil force and tilt samples
/// independently of finger touch/pan recognizers.
public final class PencilDirectStrokeGestureRecognizer: UIGestureRecognizer {
  private var activeTouch: UITouch?
  private var latestCoalescedTouch: UITouch?

  public override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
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

  public func latestSample(in targetView: UIView?, normalizedPoint: CGPoint) -> PencilStrokeSample {
    let touch = latestCoalescedTouch ?? activeTouch
    guard let touch else {
      return PencilStrokeSample(normalizedPoint: normalizedPoint, normalizedForce: 1.0, supportsForce: false)
    }
    let maxForce = touch.maximumPossibleForce
    let supportsForce = maxForce > 0.001
    let normalizedForce = supportsForce ? min(max(touch.force / maxForce, 0), 1) : 1.0
    return PencilStrokeSample(
      normalizedPoint: normalizedPoint,
      normalizedForce: normalizedForce,
      supportsForce: supportsForce,
      altitudeAngle: touch.altitudeAngle,
      azimuthAngle: touch.azimuthAngle(in: targetView)
    )
  }

  public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    var picked: UITouch? = activeTouch
    for touch in touches {
      if picked == nil, touch.type == .pencil {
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
    activeTouch = touch
    latestCoalescedTouch = event.coalescedTouches(for: touch)?.last ?? touch
    state = .began
  }

  public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = activeTouch, touches.contains(touch) else { return }
    latestCoalescedTouch = event.coalescedTouches(for: touch)?.last ?? touch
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
  }
}

/// Manages Apple Pencil hover cursor preview, force-threshold touch/drag, and barrel double-tap
/// mode switching (`UIPencilInteraction`) on iPadOS session canvases.
@MainActor
public final class PencilInteractionController: NSObject, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
  private static let hoverMoveEpsilon: CGFloat = 0.0005
  private static let hoverMinInterval: CFTimeInterval = 0.008
  private static let strokeMoveEpsilon: CGFloat = 0.0006
  private static let strokeMinInterval: CFTimeInterval = 0.006
  private static let stylusPressureEpsilon: Float = 0.015
  private static let stylusTiltEpsilon: Float = 0.03

  public var isDirectCanvasInputEnabled: Bool = true {
    didSet {
      guard oldValue != isDirectCanvasInputEnabled else { return }
      if !isDirectCanvasInputEnabled {
        reset()
      }
    }
  }

  public var isStylusPressureEnabled: Bool = false {
    didSet {
      guard oldValue != isStylusPressureEnabled else { return }
      if isStylusStrokeActive || isStylusHoverActive || pressureStateMachine.isEngaged {
        reset()
      }
    }
  }

  public var isInputBlockedProvider: (() -> Bool)?
  public var isPointInsideContentProvider: ((CGPoint) -> Bool)?
  public var normalizedPointProvider: ((CGPoint) -> CGPoint)?
  public var onPointerEvent: ((Double, Double, PointerButtons) -> Void)?
  public var onStylusEvent: ((Double, Double, Float, Float, Float, PointerButtons, StylusPhase) -> Void)?
  public var onPencilCanvasTap: ((CGPoint) -> Void)?
  public var onBarrelDoubleTap: ((UIPencilPreferredAction) -> Void)?

  public private(set) var hoverGestureRecognizer: UIHoverGestureRecognizer?
  public private(set) var strokeGestureRecognizer: PencilDirectStrokeGestureRecognizer?
  private var pencilInteraction: UIPencilInteraction?
  private weak var attachedView: UIView?
  private let cursorView = PencilHoverCursorView()

  private var pressureStateMachine = PencilPressureStateMachine()
  private var isStylusHoverActive = false
  private var isStylusStrokeActive = false
  private var lastStylusNormalized: CGPoint?
  private var lastEmittedHoverNormalized: CGPoint?
  private var lastEmittedHoverTimestamp: CFTimeInterval = 0
  private var lastEmittedStrokeNormalized: CGPoint?
  private var lastEmittedStrokeTimestamp: CFTimeInterval = 0
  private var lastEmittedStylusPressure: Float = 0
  private var lastEmittedStylusTiltX: Float = 0
  private var lastEmittedStylusTiltY: Float = 0

  public override init() {
    super.init()
  }

  public func attach(to view: UIView) {
    detach()
    attachedView = view

    if cursorView.superview !== view {
      view.addSubview(cursorView)
    }

    let hover = UIHoverGestureRecognizer(target: self, action: #selector(handlePencilHover(_:)))
    hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    hover.delegate = self
    view.addGestureRecognizer(hover)
    hoverGestureRecognizer = hover

    let stroke = PencilDirectStrokeGestureRecognizer(target: self, action: #selector(handlePencilStroke(_:)))
    stroke.delegate = self
    view.addGestureRecognizer(stroke)
    strokeGestureRecognizer = stroke

    let interaction = UIPencilInteraction(delegate: self)
    view.addInteraction(interaction)
    pencilInteraction = interaction
  }

  public func detach() {
    reset()
    if let hover = hoverGestureRecognizer, let host = hover.view {
      host.removeGestureRecognizer(hover)
    }
    hoverGestureRecognizer = nil
    if let stroke = strokeGestureRecognizer, let host = stroke.view {
      host.removeGestureRecognizer(stroke)
    }
    strokeGestureRecognizer = nil
    if let interaction = pencilInteraction, let host = interaction.view {
      host.removeInteraction(interaction)
    }
    pencilInteraction = nil
    cursorView.removeFromSuperview()
    attachedView = nil
  }

  public func owns(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    gestureRecognizer === hoverGestureRecognizer || gestureRecognizer === strokeGestureRecognizer
  }

  public func reset() {
    if isStylusStrokeActive {
      let pt = lastStylusNormalized ?? CGPoint(x: 0.5, y: 0.5)
      onStylusEvent?(pt.x, pt.y, 0, 0, 0, [], .cancelled)
    } else if isStylusHoverActive {
      let pt = lastStylusNormalized ?? CGPoint(x: 0.5, y: 0.5)
      onStylusEvent?(pt.x, pt.y, 0, 0, 0, [], .exit)
    }
    isStylusStrokeActive = false
    isStylusHoverActive = false
    lastStylusNormalized = nil
    lastEmittedStylusPressure = 0
    lastEmittedStylusTiltX = 0
    lastEmittedStylusTiltY = 0

    let resetInfo = pressureStateMachine.reset()
    if resetInfo.wasEngaged, let point = resetInfo.lastPoint {
      onPointerEvent?(point.x, point.y, [])
    }
    lastEmittedHoverNormalized = nil
    lastEmittedHoverTimestamp = 0
    lastEmittedStrokeNormalized = nil
    lastEmittedStrokeTimestamp = 0
    cursorView.hide()
  }

  // MARK: - Gesture Handlers

  @objc private func handlePencilHover(_ gesture: UIHoverGestureRecognizer) {
    guard let hostView = attachedView else { return }
    guard isDirectCanvasInputEnabled, !(isInputBlockedProvider?() ?? false) else {
      if isStylusHoverActive && !isStylusStrokeActive {
        let pt = lastStylusNormalized ?? CGPoint(x: 0.5, y: 0.5)
        onStylusEvent?(pt.x, pt.y, 0, 0, 0, [], .exit)
      }
      isStylusHoverActive = false
      cursorView.hide()
      return
    }

    switch gesture.state {
    case .began, .changed:
      let point = gesture.location(in: hostView)
      guard isPointInsideContentProvider?(point) ?? true else {
        if isStylusHoverActive && !isStylusStrokeActive {
          let pt = lastStylusNormalized ?? CGPoint(x: 0.5, y: 0.5)
          onStylusEvent?(pt.x, pt.y, 0, 0, 0, [], .exit)
        }
        isStylusHoverActive = false
        cursorView.hide()
        return
      }
      let norm = normalizedPointProvider?(point) ?? CGPoint(x: 0.5, y: 0.5)
      let altitude = gesture.altitudeAngle
      let azimuth = gesture.azimuthAngle(in: hostView)
      let now = CACurrentMediaTime()

      if isStylusPressureEnabled {
        let tilt = PencilStrokeSample.normalizedTilt(altitudeAngle: altitude, azimuthAngle: azimuth)
        let shouldEmit: Bool = if !isStylusHoverActive {
          true
        } else if let prev = lastEmittedHoverNormalized {
          hypot(norm.x - prev.x, norm.y - prev.y) >= Self.hoverMoveEpsilon
            || abs(tilt.tiltX - lastEmittedStylusTiltX) >= Self.stylusTiltEpsilon
            || abs(tilt.tiltY - lastEmittedStylusTiltY) >= Self.stylusTiltEpsilon
            || (now - lastEmittedHoverTimestamp) >= Self.hoverMinInterval
        } else {
          true
        }
        isStylusHoverActive = true
        lastStylusNormalized = norm
        if shouldEmit {
          lastEmittedHoverNormalized = norm
          lastEmittedHoverTimestamp = now
          lastEmittedStylusTiltX = tilt.tiltX
          lastEmittedStylusTiltY = tilt.tiltY
          onStylusEvent?(norm.x, norm.y, 0, tilt.tiltX, tilt.tiltY, [], .hover)
        }
      } else {
        let shouldEmitMove: Bool = if let prev = lastEmittedHoverNormalized {
          hypot(norm.x - prev.x, norm.y - prev.y) >= Self.hoverMoveEpsilon
            || (now - lastEmittedHoverTimestamp) >= Self.hoverMinInterval
        } else {
          true
        }
        if shouldEmitMove {
          lastEmittedHoverNormalized = norm
          lastEmittedHoverTimestamp = now
          onPointerEvent?(norm.x, norm.y, [])
        }
      }

      cursorView.updateHover(
        at: point,
        zOffset: gesture.zOffset,
        altitudeAngle: altitude,
        azimuthAngle: azimuth,
        showHoverRing: UIPencilInteraction.prefersHoverToolPreview
      )

    case .ended, .cancelled, .failed:
      // Guard against emitting `.exit` once the stroke recognizer has taken over on touch-down,
      // because `.exit` tells the Mac host's PointerInjector to release held tablet buttons.
      if isStylusHoverActive && !isStylusStrokeActive {
        let pt = lastStylusNormalized ?? CGPoint(x: 0.5, y: 0.5)
        onStylusEvent?(pt.x, pt.y, 0, 0, 0, [], .exit)
      }
      isStylusHoverActive = false
      lastEmittedHoverNormalized = nil
      cursorView.hide()

    default:
      break
    }
  }

  @objc private func handlePencilStroke(_ gesture: PencilDirectStrokeGestureRecognizer) {
    guard let hostView = attachedView else { return }
    guard isDirectCanvasInputEnabled, !(isInputBlockedProvider?() ?? false) else {
      reset()
      return
    }

    let phase: GesturePhase
    switch gesture.state {
    case .began: phase = .began
    case .changed: phase = .changed
    case .ended: phase = .ended
    case .cancelled, .failed: phase = .cancelled
    default: return
    }

    let point = gesture.latestLocation(in: hostView)
    let norm = normalizedPointProvider?(point) ?? CGPoint(x: 0.5, y: 0.5)
    let sample = gesture.latestSample(in: hostView, normalizedPoint: norm)

    if isStylusPressureEnabled {
      let pressure = sample.normalizedPressureFloat
      let tilt = PencilStrokeSample.normalizedTilt(
        altitudeAngle: sample.altitudeAngle,
        azimuthAngle: sample.azimuthAngle
      )
      let now = CACurrentMediaTime()
      lastStylusNormalized = norm

      switch phase {
      case .began:
        isStylusStrokeActive = true
        isStylusHoverActive = false
        onPencilCanvasTap?(norm)
        lastEmittedStrokeNormalized = norm
        lastEmittedStrokeTimestamp = now
        lastEmittedStylusPressure = pressure
        lastEmittedStylusTiltX = tilt.tiltX
        lastEmittedStylusTiltY = tilt.tiltY
        onStylusEvent?(norm.x, norm.y, pressure, tilt.tiltX, tilt.tiltY, .left, .down)

      case .changed:
        let movedOrChanged: Bool = if let prev = lastEmittedStrokeNormalized {
          hypot(norm.x - prev.x, norm.y - prev.y) >= Self.strokeMoveEpsilon
            || abs(pressure - lastEmittedStylusPressure) >= Self.stylusPressureEpsilon
            || abs(tilt.tiltX - lastEmittedStylusTiltX) >= Self.stylusTiltEpsilon
            || abs(tilt.tiltY - lastEmittedStylusTiltY) >= Self.stylusTiltEpsilon
            || (now - lastEmittedStrokeTimestamp) >= Self.strokeMinInterval
        } else {
          true
        }
        if movedOrChanged {
          lastEmittedStrokeNormalized = norm
          lastEmittedStrokeTimestamp = now
          lastEmittedStylusPressure = pressure
          lastEmittedStylusTiltX = tilt.tiltX
          lastEmittedStylusTiltY = tilt.tiltY
          onStylusEvent?(norm.x, norm.y, pressure, tilt.tiltX, tilt.tiltY, .left, .move)
        }

      case .ended:
        isStylusStrokeActive = false
        lastEmittedStrokeNormalized = nil
        lastEmittedStylusPressure = 0
        onStylusEvent?(norm.x, norm.y, 0, tilt.tiltX, tilt.tiltY, [], .up)

      case .cancelled:
        isStylusStrokeActive = false
        lastEmittedStrokeNormalized = nil
        lastEmittedStylusPressure = 0
        onStylusEvent?(norm.x, norm.y, 0, tilt.tiltX, tilt.tiltY, [], .cancelled)
      }

      if phase == .ended || phase == .cancelled {
        cursorView.hide()
      } else {
        cursorView.updateStroke(
          at: point,
          normalizedForce: sample.normalizedForce,
          isEngaged: true,
          altitudeAngle: sample.altitudeAngle,
          azimuthAngle: sample.azimuthAngle
        )
      }
      return
    }

    let transition = pressureStateMachine.processTouch(phase: phase, sample: sample)

    if transition.didJustEngage {
      onPencilCanvasTap?(norm)
      lastEmittedStrokeNormalized = norm
      lastEmittedStrokeTimestamp = CACurrentMediaTime()
      onPointerEvent?(norm.x, norm.y, [])
      onPointerEvent?(norm.x, norm.y, .left)
    } else if transition.emitPointer {
      let now = CACurrentMediaTime()
      let isTerminal = (phase == .ended || phase == .cancelled)
      let buttonsChanged = transition.buttons.isEmpty && phase == .changed
      let movedEnough: Bool = if let prev = lastEmittedStrokeNormalized {
        hypot(norm.x - prev.x, norm.y - prev.y) >= Self.strokeMoveEpsilon
          || (now - lastEmittedStrokeTimestamp) >= Self.strokeMinInterval
      } else {
        true
      }
      if isTerminal || buttonsChanged || movedEnough {
        lastEmittedStrokeNormalized = norm
        lastEmittedStrokeTimestamp = now
        onPointerEvent?(norm.x, norm.y, transition.buttons)
      }
    }

    if phase == .ended || phase == .cancelled {
      lastEmittedStrokeNormalized = nil
      cursorView.hide()
    } else {
      cursorView.updateStroke(
        at: point,
        normalizedForce: sample.normalizedForce,
        isEngaged: pressureStateMachine.isEngaged,
        altitudeAngle: sample.altitudeAngle,
        azimuthAngle: sample.azimuthAngle
      )
    }
  }

  // MARK: - UIPencilInteractionDelegate

  public func pencilInteraction(
    _ interaction: UIPencilInteraction,
    didReceiveTap tap: UIPencilInteraction.Tap
  ) {
    let preferred = UIPencilInteraction.preferredTapAction
    guard preferred != .ignore else { return }
    HapticFeedback.shared.impact(.selection)
    onBarrelDoubleTap?(preferred)
  }

  // MARK: - UIGestureRecognizerDelegate

  public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    guard owns(gestureRecognizer) else { return true }
    guard touch.type == .pencil, isDirectCanvasInputEnabled else { return false }
    guard !(isInputBlockedProvider?() ?? false) else { return false }
    if let hostView = attachedView {
      let pt = touch.location(in: hostView)
      if !(isPointInsideContentProvider?(pt) ?? true) {
        return false
      }
    }
    return true
  }

  public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard owns(gestureRecognizer) else { return true }
    return isDirectCanvasInputEnabled && !(isInputBlockedProvider?() ?? false)
  }

  public func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    if (gestureRecognizer === hoverGestureRecognizer && otherGestureRecognizer === strokeGestureRecognizer)
      || (gestureRecognizer === strokeGestureRecognizer && otherGestureRecognizer === hoverGestureRecognizer)
    {
      return true
    }
    return false
  }
}
