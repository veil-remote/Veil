import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Visual feedback intensity & tint used on the built-in trackpad surface while outputting
/// to an external display.
public enum TrackpadTouchFeedbackStyle: Equatable, Sendable {
  case move
  case click
  case drag
  case multiFinger
  case systemAction
}

/// Non-observable 120Hz controller bridging `SessionCanvasViewController` touch samples directly
/// to Core Animation layers on `TrackpadTouchFeedbackOverlayView` without SwiftUI body rebuilds.
@MainActor
public final class TrackpadTouchFeedbackController {
  public weak var overlayView: TrackpadTouchFeedbackOverlayView?

  public init() {}

  public func updateActiveTouches(windowPoints: [CGPoint], style: TrackpadTouchFeedbackStyle) {
    overlayView?.updateActiveTouches(windowPoints: windowPoints, style: style)
  }

  public func emitPulse(atWindowPoints windowPoints: [CGPoint], style: TrackpadTouchFeedbackStyle) {
    overlayView?.emitPulse(atWindowPoints: windowPoints, style: style)
  }

  public func clearAll(animated: Bool = true) {
    overlayView?.clearAll(animated: animated)
  }
}

@MainActor
private enum TrackpadTouchGlowSpriteCache {
  private static let logicalSize = CGSize(width: 54, height: 54)
  private static let renderScale: CGFloat = 3.0
  private static var neutralSprite: CGImage?
  private static var accentSprite: CGImage?

  static func sprite(isAccent: Bool) -> (image: CGImage, size: CGSize, scale: CGFloat) {
    if isAccent, let existing = accentSprite {
      return (existing, logicalSize, renderScale)
    }
    if !isAccent, let existing = neutralSprite {
      return (existing, logicalSize, renderScale)
    }
    let rendered = renderGlow(isAccent: isAccent)
    if isAccent {
      accentSprite = rendered
    } else {
      neutralSprite = rendered
    }
    return (rendered, logicalSize, renderScale)
  }

  private static func renderGlow(isAccent: Bool) -> CGImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = renderScale
    format.opaque = false
    format.preferredRange = .standard

    let renderer = UIGraphicsImageRenderer(size: logicalSize, format: format)
    let image = renderer.image { context in
      let cgContext = context.cgContext
      let center = CGPoint(x: logicalSize.width * 0.5, y: logicalSize.height * 0.5)
      let radius = logicalSize.width * 0.5

      let colors: [CGColor] = if isAccent {
        [
          UIColor(red: 0.42, green: 0.74, blue: 1.0, alpha: 0.28).cgColor,
          UIColor(red: 0.42, green: 0.74, blue: 1.0, alpha: 0.12).cgColor,
          UIColor(red: 0.42, green: 0.74, blue: 1.0, alpha: 0.0).cgColor,
        ]
      } else {
        [
          UIColor(red: 0.88, green: 0.93, blue: 1.0, alpha: 0.22).cgColor,
          UIColor(red: 0.88, green: 0.93, blue: 1.0, alpha: 0.08).cgColor,
          UIColor(red: 0.88, green: 0.93, blue: 1.0, alpha: 0.0).cgColor,
        ]
      }

      let locations: [CGFloat] = [0.0, 0.45, 1.0]
      if let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: colors as CFArray,
        locations: locations
      ) {
        cgContext.drawRadialGradient(
          gradient,
          startCenter: center,
          startRadius: 0,
          endCenter: center,
          endRadius: radius,
          options: [.drawsAfterEndLocation]
        )
      }
    }
    guard let cgImage = image.cgImage else {
      preconditionFailure("Failed to rasterize TrackpadTouchGlowSprite")
    }
    return cgImage
  }
}

/// 120Hz zero-ghosting Core Animation touch glow and pulse overlay rendered inside the
/// Magic Trackpad surface.
@MainActor
public final class TrackpadTouchFeedbackOverlayView: UIView {
  private static let maxSlots = 5

  private let glowLayers: [CALayer]
  private var slotIsActive: [Bool]
  private var slotIsAccent: [Bool]

  public override init(frame: CGRect) {
    var layers: [CALayer] = []
    for _ in 0..<Self.maxSlots {
      let layer = CALayer()
      let sprite = TrackpadTouchGlowSpriteCache.sprite(isAccent: false)
      layer.contents = sprite.image
      layer.contentsScale = sprite.scale
      layer.bounds = CGRect(origin: .zero, size: sprite.size)
      layer.opacity = 0.0
      layer.allowsEdgeAntialiasing = true
      layers.append(layer)
    }
    self.glowLayers = layers
    self.slotIsActive = Array(repeating: false, count: Self.maxSlots)
    self.slotIsAccent = Array(repeating: false, count: Self.maxSlots)
    super.init(frame: frame)
    configureView()
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func configureView() {
    isUserInteractionEnabled = false
    backgroundColor = .clear
    isOpaque = false
    clipsToBounds = true
    accessibilityIdentifier = "trackpadTouchFeedbackOverlay"
    for glowLayer in glowLayers {
      layer.addSublayer(glowLayer)
    }
  }

  public func updateActiveTouches(windowPoints: [CGPoint], style: TrackpadTouchFeedbackStyle) {
    let validPoints = windowPoints.filter { $0.x.isFinite && $0.y.isFinite }
    let activeCount = min(validPoints.count, Self.maxSlots)
    let wantsAccent = (style == .drag || style == .systemAction)
    let targetScale: CGFloat = switch style {
    case .move: 0.88
    case .click: 0.96
    case .drag: 1.08
    case .multiFinger: 0.95
    case .systemAction: 1.14
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    for index in 0..<Self.maxSlots {
      let glowLayer = glowLayers[index]
      if index < activeCount {
        let localPoint = convertWindowPoint(validPoints[index])
        glowLayer.removeAnimation(forKey: "touchGlowFadeOut")
        glowLayer.removeAnimation(forKey: "touchGlowFadeScale")
        if slotIsAccent[index] != wantsAccent {
          let sprite = TrackpadTouchGlowSpriteCache.sprite(isAccent: wantsAccent)
          glowLayer.contents = sprite.image
          glowLayer.contentsScale = sprite.scale
          glowLayer.bounds = CGRect(origin: .zero, size: sprite.size)
          slotIsAccent[index] = wantsAccent
        }
        glowLayer.position = localPoint
        glowLayer.transform = CATransform3DMakeScale(targetScale, targetScale, 1.0)
        glowLayer.opacity = 1.0
        slotIsActive[index] = true
      } else if slotIsActive[index] {
        slotIsActive[index] = false
        animateFadeOut(glowLayer: glowLayer)
      }
    }

    CATransaction.commit()
  }

  public func emitPulse(atWindowPoints windowPoints: [CGPoint], style: TrackpadTouchFeedbackStyle) {
    let validPoints = windowPoints.filter { $0.x.isFinite && $0.y.isFinite }.prefix(Self.maxSlots)
    guard !validPoints.isEmpty else { return }

    let strokeColor: UIColor = switch style {
    case .drag, .systemAction:
      UIColor(red: 0.42, green: 0.74, blue: 1.0, alpha: 0.88)
    default:
      UIColor(white: 1.0, alpha: 0.72)
    }

    for windowPoint in validPoints {
      let localPoint = convertWindowPoint(windowPoint)
      let ringLayer = CAShapeLayer()
      ringLayer.path = UIBezierPath(ovalIn: CGRect(x: -12, y: -12, width: 24, height: 24)).cgPath
      ringLayer.fillColor = UIColor.clear.cgColor
      ringLayer.strokeColor = strokeColor.cgColor
      ringLayer.lineWidth = 1.25
      ringLayer.position = localPoint
      ringLayer.opacity = 0.0
      ringLayer.transform = CATransform3DMakeScale(2.333, 2.333, 1.0)
      layer.addSublayer(ringLayer)

      let scaleAnim = CABasicAnimation(keyPath: "transform")
      scaleAnim.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
      scaleAnim.toValue = NSValue(caTransform3D: CATransform3DMakeScale(2.333, 2.333, 1.0))

      let opacityAnim = CABasicAnimation(keyPath: "opacity")
      opacityAnim.fromValue = Float(0.28)
      opacityAnim.toValue = Float(0.0)

      let group = CAAnimationGroup()
      group.animations = [scaleAnim, opacityAnim]
      group.duration = 0.22
      group.timingFunction = CAMediaTimingFunction(name: .easeOut)
      group.isRemovedOnCompletion = true
      ringLayer.add(group, forKey: "touchPulseRing")

      DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak ringLayer] in
        ringLayer?.removeFromSuperlayer()
      }
    }
  }

  public func clearAll(animated: Bool = true) {
    if animated {
      updateActiveTouches(windowPoints: [], style: .move)
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for index in 0..<Self.maxSlots {
      let glowLayer = glowLayers[index]
      glowLayer.removeAllAnimations()
      glowLayer.opacity = 0.0
      glowLayer.transform = CATransform3DIdentity
      slotIsActive[index] = false
    }
    CATransaction.commit()
  }

  private func animateFadeOut(glowLayer: CALayer) {
    let startOpacity = glowLayer.presentation()?.opacity ?? glowLayer.opacity
    let startTransform = glowLayer.presentation()?.transform ?? glowLayer.transform
    let endTransform = CATransform3DMakeScale(0.85, 0.85, 1.0)

    glowLayer.opacity = 0.0
    glowLayer.transform = endTransform

    guard startOpacity > 0.005 else { return }

    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = startOpacity
    fade.toValue = Float(0.0)
    fade.duration = 0.16
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    glowLayer.add(fade, forKey: "touchGlowFadeOut")

    let shrink = CABasicAnimation(keyPath: "transform")
    shrink.fromValue = NSValue(caTransform3D: startTransform)
    shrink.toValue = NSValue(caTransform3D: endTransform)
    shrink.duration = 0.16
    shrink.timingFunction = CAMediaTimingFunction(name: .easeOut)
    glowLayer.add(shrink, forKey: "touchGlowFadeScale")
  }

  private func convertWindowPoint(_ windowPoint: CGPoint) -> CGPoint {
    if let window {
      return convert(windowPoint, from: window)
    }
    return convert(windowPoint, from: nil)
  }
}

/// SwiftUI representable hosting `TrackpadTouchFeedbackOverlayView` inside the Magic Trackpad surface.
public struct TrackpadTouchFeedbackRepresentable: UIViewRepresentable {
  public let controller: TrackpadTouchFeedbackController

  public init(controller: TrackpadTouchFeedbackController) {
    self.controller = controller
  }

  public func makeUIView(context: Context) -> TrackpadTouchFeedbackOverlayView {
    let view = TrackpadTouchFeedbackOverlayView(frame: .zero)
    controller.overlayView = view
    return view
  }

  public func updateUIView(_ uiView: TrackpadTouchFeedbackOverlayView, context: Context) {
    if controller.overlayView !== uiView {
      controller.overlayView = uiView
    }
  }

  public static func dismantleUIView(_ uiView: TrackpadTouchFeedbackOverlayView, coordinator: ()) {
    uiView.clearAll(animated: false)
  }
}

// MARK: - Dedicated Trackpad Direct-Touch Recognizers

/// Two-finger double-tap recognizer with a tight inter-tap fail window (~185ms) so single two-finger
/// right-clicks stay crisp and responsive while still preventing phantom right-clicks on Smart Zoom.
public final class ShortWindowTwoFingerDoubleTapRecognizer: UITapGestureRecognizer {
  public var interTapFailTimeout: TimeInterval = 0.185

  private var hasSeenFirstTapTouches = false
  private var awaitingSecondTap = false
  private var failWorkItem: DispatchWorkItem?

  public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    if awaitingSecondTap {
      cancelFailTimer()
      awaitingSecondTap = false
    }
    super.touchesBegan(touches, with: event)
    let activeDirectCount = activeDirectTouchCount(in: event, fallback: touches)
    if activeDirectCount >= numberOfTouchesRequired {
      hasSeenFirstTapTouches = true
    }
  }

  public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesEnded(touches, with: event)
    guard interTapFailTimeout > 0,
          numberOfTapsRequired == 2,
          state == .possible,
          hasSeenFirstTapTouches
    else { return }

    let remaining = activeDirectTouchCount(in: event, excluding: touches)
    if remaining == 0 {
      hasSeenFirstTapTouches = false
      awaitingSecondTap = true
      scheduleFailTimer()
    }
  }

  public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    cancelFailTimer()
    hasSeenFirstTapTouches = false
    awaitingSecondTap = false
    super.touchesCancelled(touches, with: event)
  }

  public override func reset() {
    cancelFailTimer()
    hasSeenFirstTapTouches = false
    awaitingSecondTap = false
    super.reset()
  }

  private func scheduleFailTimer() {
    cancelFailTimer()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.awaitingSecondTap, self.state == .possible else { return }
      self.awaitingSecondTap = false
      self.state = .failed
    }
    failWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + interTapFailTimeout, execute: work)
  }

  private func cancelFailTimer() {
    failWorkItem?.cancel()
    failWorkItem = nil
  }

  private func activeDirectTouchCount(in event: UIEvent, fallback: Set<UITouch> = [], excluding: Set<UITouch> = []) -> Int {
    let pool = (event.allTouches ?? fallback).union(fallback)
    return pool.reduce(0) { count, touch in
      guard touch.type == .direct,
            !excluding.contains(touch),
            touch.phase != .ended,
            touch.phase != .cancelled
      else { return count }
      return count + 1
    }
  }
}

/// Recognizes four-finger swipes (Mission Control, App Expose, Space Switch) and four-finger
/// thumb-and-three-fingers spread/pinch (Show Desktop / Restore).
public final class TrackpadFourFingerGestureRecognizer: UIGestureRecognizer {
  public private(set) var activeTouchPoints: [CGPoint] = []
  private var trackedTouches: [UITouch] = []

  public override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    cancelsTouchesInView = true
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches where touch.type == .direct {
      if !trackedTouches.contains(where: { $0 === touch }) {
        trackedTouches.append(touch)
      }
    }
    refreshTouchPoints()
    if state == .possible, trackedTouches.count >= 4 {
      state = .began
    } else if state == .began || state == .changed {
      state = .changed
    }
  }

  public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard trackedTouches.contains(where: { touches.contains($0) }) else { return }
    refreshTouchPoints()
    if (state == .began || state == .changed), trackedTouches.count >= 4 {
      state = .changed
    }
  }

  public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    handleTouchRemoval(touches, cancelled: false)
  }

  public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    handleTouchRemoval(touches, cancelled: true)
  }

  public override func reset() {
    super.reset()
    trackedTouches.removeAll()
    activeTouchPoints.removeAll()
  }

  private func handleTouchRemoval(_ touches: Set<UITouch>, cancelled: Bool) {
    trackedTouches.removeAll { touches.contains($0) }
    refreshTouchPoints()
    if state == .began || state == .changed {
      if trackedTouches.count < 4 {
        state = cancelled ? .cancelled : .ended
      }
    } else if state == .possible, trackedTouches.isEmpty {
      state = .failed
    }
  }

  private func refreshTouchPoints() {
    activeTouchPoints = trackedTouches.prefix(4).map { $0.location(in: view) }
  }
}

/// Passive non-interfering direct-touch observer tracking live touch counts, staggered 3rd-finger
/// timing, and window-space contact coordinates for 120Hz trackpad surface feedback and momentum catch.
public final class TrackpadTouchObservationRecognizer: UIGestureRecognizer {
  public private(set) var activeDirectTouchCount: Int = 0
  public private(set) var thirdTouchBeganAt: CFTimeInterval = 0
  public private(set) var activeWindowTouchPoints: [CGPoint] = []

  public var onTouchesBegan: ((Int) -> Void)?
  public var onActiveTouchesChanged: (([CGPoint], Int) -> Void)?

  private var trackedTouches: [UITouch] = []

  public override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  public override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
    false
  }

  public override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
    false
  }

  public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    let previousCount = trackedTouches.count
    for touch in touches where touch.type == .direct {
      if !trackedTouches.contains(where: { $0 === touch }) {
        trackedTouches.append(touch)
      }
    }
    let nextCount = trackedTouches.count
    if previousCount < 3, nextCount >= 3 {
      thirdTouchBeganAt = CACurrentMediaTime()
    }
    publishTouchState(notifyBegan: true)
  }

  public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard trackedTouches.contains(where: { touches.contains($0) }) else { return }
    publishTouchState(notifyBegan: false)
  }

  public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    trackedTouches.removeAll { touches.contains($0) }
    if trackedTouches.count < 3 {
      thirdTouchBeganAt = 0
    }
    publishTouchState(notifyBegan: false)
  }

  public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    trackedTouches.removeAll { touches.contains($0) }
    if trackedTouches.count < 3 {
      thirdTouchBeganAt = 0
    }
    publishTouchState(notifyBegan: false)
  }

  public override func reset() {
    super.reset()
    trackedTouches.removeAll()
    activeDirectTouchCount = 0
    thirdTouchBeganAt = 0
    activeWindowTouchPoints.removeAll()
  }

  private func publishTouchState(notifyBegan: Bool) {
    let hostWindow = view?.window
    activeDirectTouchCount = trackedTouches.count
    activeWindowTouchPoints = trackedTouches.map { $0.location(in: hostWindow) }
    if notifyBegan {
      onTouchesBegan?(activeDirectTouchCount)
    }
    onActiveTouchesChanged?(activeWindowTouchPoints, activeDirectTouchCount)
  }
}
