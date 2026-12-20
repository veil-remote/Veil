import CoreGraphics
import Foundation
import PinnaceProtocol
import UIKit

/// macOS-native hardware cursor shapes supported by Veil's 120Hz vector overlay.
///
/// Designed for direct 1:1 mapping from Host Batch B `ControlResponse.cursorShape` strings
/// as well as client-side local inference (`TextInputState` `.iBeam` fallback).
public enum MacCursorShape: String, CaseIterable, Hashable, Sendable {
  case arrow
  case iBeam
  case pointingHand
  case openHand
  case closedHand
  case crosshair
  case resizeLeftRight
  case resizeUpDown

  /// Direct 1:1 mapping from Host Batch B `ControlResponse.cursorShape`.
  public init(protocolShape: CursorShape) {
    switch protocolShape {
    case .arrow: self = .arrow
    case .iBeam: self = .iBeam
    case .pointingHand: self = .pointingHand
    case .openHand: self = .openHand
    case .closedHand: self = .closedHand
    case .crosshair: self = .crosshair
    case .resizeLeftRight: self = .resizeLeftRight
    case .resizeUpDown: self = .resizeUpDown
    }
  }

  /// Parses wire/host cursor identifiers (case-insensitive, `-`/`_` tolerant).
  public init?(wireName: String) {
    let normalized = wireName
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .replacingOccurrences(of: "-", with: "")
      .replacingOccurrences(of: "_", with: "")
      .replacingOccurrences(of: " ", with: "")

    switch normalized {
    case "arrow", "default":
      self = .arrow
    case "ibeam", "text", "verticaltext":
      self = .iBeam
    case "pointinghand", "pointer", "hand":
      self = .pointingHand
    case "openhand", "grab":
      self = .openHand
    case "closedhand", "grabbing":
      self = .closedHand
    case "crosshair", "cross":
      self = .crosshair
    case "resizeleftright", "ewresize", "colresize", "leftright":
      self = .resizeLeftRight
    case "resizeupdown", "nsresize", "rowresize", "updown":
      self = .resizeUpDown
    default:
      return nil
    }
  }
}

@MainActor
private enum MacCursorSpriteCache {
  struct Sprite {
    let cgImage: CGImage
    let logicalSize: CGSize
    let hotspot: CGPoint
    let scale: CGFloat

    var anchorPoint: CGPoint {
      CGPoint(
        x: hotspot.x / max(1, logicalSize.width),
        y: hotspot.y / max(1, logicalSize.height)
      )
    }
  }

  private static let renderScale: CGFloat = 3.0
  private static var cache: [MacCursorShape: Sprite] = [:]

  static func sprite(for shape: MacCursorShape) -> Sprite {
    if let existing = cache[shape] {
      return existing
    }
    let rendered = renderSprite(for: shape)
    cache[shape] = rendered
    return rendered
  }

  private static func renderSprite(for shape: MacCursorShape) -> Sprite {
    let spec: (size: CGSize, hotspot: CGPoint) = switch shape {
    case .arrow:
      (CGSize(width: 32, height: 36), CGPoint(x: 6.0, y: 6.0))
    case .iBeam:
      (CGSize(width: 24, height: 32), CGPoint(x: 12.0, y: 16.0))
    case .pointingHand:
      (CGSize(width: 32, height: 34), CGPoint(x: 12.5, y: 6.0))
    case .openHand:
      (CGSize(width: 32, height: 32), CGPoint(x: 16.0, y: 16.0))
    case .closedHand:
      (CGSize(width: 30, height: 30), CGPoint(x: 15.0, y: 15.0))
    case .crosshair:
      (CGSize(width: 30, height: 30), CGPoint(x: 15.0, y: 15.0))
    case .resizeLeftRight:
      (CGSize(width: 34, height: 24), CGPoint(x: 17.0, y: 12.0))
    case .resizeUpDown:
      (CGSize(width: 24, height: 34), CGPoint(x: 12.0, y: 17.0))
    }

    let format = UIGraphicsImageRendererFormat()
    format.scale = renderScale
    format.opaque = false
    format.preferredRange = .standard

    let renderer = UIGraphicsImageRenderer(size: spec.size, format: format)
    let image = renderer.image { context in
      let cgContext = context.cgContext
      cgContext.setAllowsAntialiasing(true)
      cgContext.setShouldAntialias(true)
      cgContext.translateBy(x: spec.hotspot.x, y: spec.hotspot.y)

      switch shape {
      case .arrow:
        drawArrow(in: cgContext)
      case .iBeam:
        drawIBeam(in: cgContext)
      case .pointingHand:
        drawPointingHand(in: cgContext)
      case .openHand:
        drawOpenHand(in: cgContext)
      case .closedHand:
        drawClosedHand(in: cgContext)
      case .crosshair:
        drawCrosshair(in: cgContext)
      case .resizeLeftRight:
        drawResizeLeftRight(in: cgContext)
      case .resizeUpDown:
        drawResizeUpDown(in: cgContext)
      }
    }

    guard let cgImage = image.cgImage else {
      preconditionFailure("Failed to rasterize MacCursorShape.\(shape.rawValue) sprite")
    }
    return Sprite(
      cgImage: cgImage,
      logicalSize: spec.size,
      hotspot: spec.hotspot,
      scale: renderScale
    )
  }

  private static func applyDropShadow(to cgContext: CGContext) {
    cgContext.setShadow(
      offset: CGSize(width: 0, height: 1.2),
      blur: 2.0,
      color: UIColor(white: 0.0, alpha: 0.34).cgColor
    )
  }

  private static func clearShadow(in cgContext: CGContext) {
    cgContext.setShadow(offset: .zero, blur: 0, color: nil)
  }

  /// Classic macOS arrow pointer: hotspot `(0, 0)` strictly at upper-left tip.
  private static func drawArrow(in cgContext: CGContext) {
    let path = UIBezierPath()
    path.move(to: .zero)
    path.addLine(to: CGPoint(x: 0.0, y: 17.0))
    path.addLine(to: CGPoint(x: 4.2, y: 13.1))
    path.addLine(to: CGPoint(x: 7.3, y: 20.1))
    path.addLine(to: CGPoint(x: 9.8, y: 18.9))
    path.addLine(to: CGPoint(x: 6.7, y: 11.9))
    path.addLine(to: CGPoint(x: 12.2, y: 11.9))
    path.close()

    cgContext.saveGState()
    applyDropShadow(to: cgContext)
    cgContext.addPath(path.cgPath)
    cgContext.setStrokeColor(UIColor.white.cgColor)
    cgContext.setLineWidth(2.6)
    cgContext.setLineJoin(.round)
    cgContext.strokePath()
    cgContext.restoreGState()

    clearShadow(in: cgContext)
    cgContext.addPath(path.cgPath)
    cgContext.setFillColor(UIColor(white: 0.04, alpha: 1.0).cgColor)
    cgContext.fillPath()
  }

  /// Classic macOS I-beam text cursor: hotspot `(0, 0)` centered on vertical stem.
  private static func drawIBeam(in cgContext: CGContext) {
    let path = UIBezierPath()
    // Vertical stem
    path.move(to: CGPoint(x: 0.0, y: -7.5))
    path.addLine(to: CGPoint(x: 0.0, y: 7.5))

    // Top flared macOS serifs
    path.move(to: CGPoint(x: -4.0, y: -9.0))
    path.addQuadCurve(to: CGPoint(x: 0.0, y: -7.5), controlPoint: CGPoint(x: -1.6, y: -9.0))
    path.addQuadCurve(to: CGPoint(x: 4.0, y: -9.0), controlPoint: CGPoint(x: 1.6, y: -9.0))

    // Bottom flared macOS serifs
    path.move(to: CGPoint(x: -4.0, y: 9.0))
    path.addQuadCurve(to: CGPoint(x: 0.0, y: 7.5), controlPoint: CGPoint(x: -1.6, y: 9.0))
    path.addQuadCurve(to: CGPoint(x: 4.0, y: 9.0), controlPoint: CGPoint(x: 1.6, y: 9.0))

    // Subtle center crossbar
    path.move(to: CGPoint(x: -2.2, y: 0.0))
    path.addLine(to: CGPoint(x: 2.2, y: 0.0))

    cgContext.saveGState()
    applyDropShadow(to: cgContext)
    cgContext.addPath(path.cgPath)
    cgContext.setStrokeColor(UIColor.white.cgColor)
    cgContext.setLineWidth(3.2)
    cgContext.setLineCap(.round)
    cgContext.setLineJoin(.round)
    cgContext.strokePath()
    cgContext.restoreGState()

    clearShadow(in: cgContext)
    cgContext.addPath(path.cgPath)
    cgContext.setStrokeColor(UIColor(white: 0.04, alpha: 1.0).cgColor)
    cgContext.setLineWidth(1.4)
    cgContext.setLineCap(.round)
    cgContext.setLineJoin(.round)
    cgContext.strokePath()
  }

  /// Classic macOS white-glove pointing hand: hotspot `(0, 0)` at index fingertip.
  private static func drawPointingHand(in cgContext: CGContext) {
    let silhouette = UIBezierPath()
    silhouette.move(to: CGPoint(x: -1.8, y: 1.8))
    silhouette.addQuadCurve(to: CGPoint(x: 0.0, y: 0.0), controlPoint: CGPoint(x: -1.8, y: 0.0))
    silhouette.addQuadCurve(to: CGPoint(x: 1.8, y: 1.8), controlPoint: CGPoint(x: 1.8, y: 0.0))
    silhouette.addLine(to: CGPoint(x: 1.8, y: 7.4))
    // Middle finger knuckle
    silhouette.addQuadCurve(to: CGPoint(x: 3.5, y: 6.4), controlPoint: CGPoint(x: 2.4, y: 6.4))
    silhouette.addQuadCurve(to: CGPoint(x: 5.1, y: 7.8), controlPoint: CGPoint(x: 5.0, y: 6.4))
    // Ring finger knuckle
    silhouette.addQuadCurve(to: CGPoint(x: 6.7, y: 6.9), controlPoint: CGPoint(x: 5.7, y: 6.9))
    silhouette.addQuadCurve(to: CGPoint(x: 8.2, y: 8.3), controlPoint: CGPoint(x: 8.1, y: 6.9))
    // Pinky knuckle
    silhouette.addQuadCurve(to: CGPoint(x: 9.7, y: 7.7), controlPoint: CGPoint(x: 8.8, y: 7.7))
    silhouette.addQuadCurve(to: CGPoint(x: 11.0, y: 9.4), controlPoint: CGPoint(x: 11.0, y: 7.8))
    // Outer palm & wrist
    silhouette.addLine(to: CGPoint(x: 11.0, y: 13.8))
    silhouette.addQuadCurve(to: CGPoint(x: 8.2, y: 19.6), controlPoint: CGPoint(x: 11.0, y: 17.6))
    silhouette.addLine(to: CGPoint(x: -1.8, y: 19.6))
    silhouette.addQuadCurve(to: CGPoint(x: -5.2, y: 14.5), controlPoint: CGPoint(x: -3.2, y: 17.4))
    // Angled thumb
    silhouette.addLine(to: CGPoint(x: -7.1, y: 11.8))
    silhouette.addQuadCurve(to: CGPoint(x: -6.9, y: 9.3), controlPoint: CGPoint(x: -8.0, y: 10.4))
    silhouette.addQuadCurve(to: CGPoint(x: -4.2, y: 9.7), controlPoint: CGPoint(x: -5.6, y: 8.5))
    silhouette.addLine(to: CGPoint(x: -1.8, y: 11.6))
    silhouette.close()

    cgContext.saveGState()
    applyDropShadow(to: cgContext)
    cgContext.addPath(silhouette.cgPath)
    cgContext.setFillColor(UIColor.white.cgColor)
    cgContext.fillPath()
    cgContext.restoreGState()

    clearShadow(in: cgContext)
    cgContext.addPath(silhouette.cgPath)
    cgContext.setStrokeColor(UIColor(white: 0.05, alpha: 1.0).cgColor)
    cgContext.setLineWidth(1.45)
    cgContext.setLineJoin(.round)
    cgContext.setLineCap(.round)
    cgContext.strokePath()

    // Subtle finger separation creases
    let creases = UIBezierPath()
    creases.move(to: CGPoint(x: 1.8, y: 7.4))
    creases.addLine(to: CGPoint(x: 1.8, y: 11.2))
    creases.move(to: CGPoint(x: 5.1, y: 7.8))
    creases.addLine(to: CGPoint(x: 5.1, y: 11.4))
    creases.move(to: CGPoint(x: 8.2, y: 8.3))
    creases.addLine(to: CGPoint(x: 8.2, y: 11.6))

    cgContext.addPath(creases.cgPath)
    cgContext.setStrokeColor(UIColor(white: 0.05, alpha: 0.85).cgColor)
    cgContext.setLineWidth(1.0)
    cgContext.setLineCap(.round)
    cgContext.strokePath()
  }

  /// Classic macOS open grab hand: hotspot `(0, 0)` centered in palm.
  private static func drawOpenHand(in cgContext: CGContext) {
    let hand = UIBezierPath()
    // Start at thumb base left
    hand.move(to: CGPoint(x: -4.2, y: 7.8))
    hand.addLine(to: CGPoint(x: -8.6, y: 2.8))
    hand.addQuadCurve(to: CGPoint(x: -8.4, y: 0.3), controlPoint: CGPoint(x: -9.6, y: 1.5))
    hand.addQuadCurve(to: CGPoint(x: -5.8, y: 0.6), controlPoint: CGPoint(x: -7.1, y: -0.6))
    hand.addLine(to: CGPoint(x: -3.5, y: 2.6))
    // Index finger
    hand.addLine(to: CGPoint(x: -4.5, y: -6.2))
    hand.addQuadCurve(to: CGPoint(x: -3.0, y: -7.9), controlPoint: CGPoint(x: -4.6, y: -7.8))
    hand.addQuadCurve(to: CGPoint(x: -1.4, y: -6.3), controlPoint: CGPoint(x: -1.5, y: -7.9))
    hand.addLine(to: CGPoint(x: -1.1, y: -2.0))
    // Middle finger
    hand.addLine(to: CGPoint(x: -0.8, y: -8.2))
    hand.addQuadCurve(to: CGPoint(x: 0.8, y: -9.7), controlPoint: CGPoint(x: -0.7, y: -9.7))
    hand.addQuadCurve(to: CGPoint(x: 2.3, y: -8.1), controlPoint: CGPoint(x: 2.3, y: -9.6))
    hand.addLine(to: CGPoint(x: 2.1, y: -2.0))
    // Ring finger
    hand.addLine(to: CGPoint(x: 3.1, y: -7.0))
    hand.addQuadCurve(to: CGPoint(x: 4.6, y: -8.3), controlPoint: CGPoint(x: 3.3, y: -8.4))
    hand.addQuadCurve(to: CGPoint(x: 6.0, y: -6.7), controlPoint: CGPoint(x: 6.0, y: -8.1))
    hand.addLine(to: CGPoint(x: 5.0, y: -1.2))
    // Pinky finger
    hand.addLine(to: CGPoint(x: 6.7, y: -4.2))
    hand.addQuadCurve(to: CGPoint(x: 8.1, y: -5.1), controlPoint: CGPoint(x: 7.0, y: -5.3))
    hand.addQuadCurve(to: CGPoint(x: 9.2, y: -3.3), controlPoint: CGPoint(x: 9.4, y: -4.7))
    hand.addLine(to: CGPoint(x: 7.6, y: 3.2))
    // Right palm & cuff
    hand.addQuadCurve(to: CGPoint(x: 5.0, y: 8.6), controlPoint: CGPoint(x: 7.4, y: 6.8))
    hand.addLine(to: CGPoint(x: -3.2, y: 8.6))
    hand.addQuadCurve(to: CGPoint(x: -4.2, y: 7.8), controlPoint: CGPoint(x: -3.8, y: 8.6))
    hand.close()

    cgContext.saveGState()
    applyDropShadow(to: cgContext)
    cgContext.addPath(hand.cgPath)
    cgContext.setFillColor(UIColor.white.cgColor)
    cgContext.fillPath()
    cgContext.restoreGState()

    clearShadow(in: cgContext)
    cgContext.addPath(hand.cgPath)
    cgContext.setStrokeColor(UIColor(white: 0.05, alpha: 1.0).cgColor)
    cgContext.setLineWidth(1.4)
    cgContext.setLineJoin(.round)
    cgContext.setLineCap(.round)
    cgContext.strokePath()

    // Subtle palm/finger separation creases
    let creases = UIBezierPath()
    creases.move(to: CGPoint(x: -1.1, y: -2.0))
    creases.addLine(to: CGPoint(x: -1.0, y: 0.4))
    creases.move(to: CGPoint(x: 2.1, y: -2.0))
    creases.addLine(to: CGPoint(x: 2.0, y: 0.4))
    creases.move(to: CGPoint(x: 5.0, y: -1.2))
    creases.addLine(to: CGPoint(x: 4.7, y: 1.0))

    cgContext.addPath(creases.cgPath)
    cgContext.setStrokeColor(UIColor(white: 0.05, alpha: 0.85).cgColor)
    cgContext.setLineWidth(1.0)
    cgContext.setLineCap(.round)
    cgContext.strokePath()
  }

  /// Classic macOS closed grabbing fist: hotspot `(0, 0)` centered in fist.
  private static func drawClosedHand(in cgContext: CGContext) {
    let fist = UIBezierPath()
    fist.move(to: CGPoint(x: -4.2, y: 6.4))
    fist.addQuadCurve(to: CGPoint(x: -6.8, y: 2.0), controlPoint: CGPoint(x: -6.4, y: 5.2))
    // Tucked thumb
    fist.addQuadCurve(to: CGPoint(x: -7.2, y: -1.2), controlPoint: CGPoint(x: -7.6, y: 0.4))
    fist.addQuadCurve(to: CGPoint(x: -4.6, y: -1.8), controlPoint: CGPoint(x: -6.2, y: -2.4))
    // 4 curled upper fingers
    fist.addQuadCurve(to: CGPoint(x: -4.2, y: -5.4), controlPoint: CGPoint(x: -4.9, y: -4.2))
    fist.addQuadCurve(to: CGPoint(x: -1.4, y: -5.6), controlPoint: CGPoint(x: -3.2, y: -6.6))
    fist.addQuadCurve(to: CGPoint(x: 1.6, y: -6.0), controlPoint: CGPoint(x: -0.2, y: -7.0))
    fist.addQuadCurve(to: CGPoint(x: 4.5, y: -5.2), controlPoint: CGPoint(x: 3.1, y: -6.8))
    fist.addQuadCurve(to: CGPoint(x: 7.2, y: -3.4), controlPoint: CGPoint(x: 6.2, y: -5.6))
    // Right side & palm base
    fist.addLine(to: CGPoint(x: 7.2, y: 2.0))
    fist.addQuadCurve(to: CGPoint(x: 4.6, y: 6.4), controlPoint: CGPoint(x: 7.0, y: 5.2))
    fist.close()

    cgContext.saveGState()
    applyDropShadow(to: cgContext)
    cgContext.addPath(fist.cgPath)
    cgContext.setFillColor(UIColor.white.cgColor)
    cgContext.fillPath()
    cgContext.restoreGState()

    clearShadow(in: cgContext)
    cgContext.addPath(fist.cgPath)
    cgContext.setStrokeColor(UIColor(white: 0.05, alpha: 1.0).cgColor)
    cgContext.setLineWidth(1.4)
    cgContext.setLineJoin(.round)
    cgContext.setLineCap(.round)
    cgContext.strokePath()

    // Knuckle crease ticks
    let creases = UIBezierPath()
    creases.move(to: CGPoint(x: -1.4, y: -5.2))
    creases.addLine(to: CGPoint(x: -1.4, y: -1.2))
    creases.move(to: CGPoint(x: 1.6, y: -5.6))
    creases.addLine(to: CGPoint(x: 1.6, y: -1.2))
    creases.move(to: CGPoint(x: 4.5, y: -4.8))
    creases.addLine(to: CGPoint(x: 4.5, y: -1.0))

    cgContext.addPath(creases.cgPath)
    cgContext.setStrokeColor(UIColor(white: 0.05, alpha: 0.85).cgColor)
    cgContext.setLineWidth(1.0)
    cgContext.setLineCap(.round)
    cgContext.strokePath()
  }

  /// Crisp macOS crosshair: hotspot `(0, 0)` at exact intersection center.
  private static func drawCrosshair(in cgContext: CGContext) {
    let cross = UIBezierPath()
    cross.move(to: CGPoint(x: -9.5, y: 0.0))
    cross.addLine(to: CGPoint(x: 9.5, y: 0.0))
    cross.move(to: CGPoint(x: 0.0, y: -9.5))
    cross.addLine(to: CGPoint(x: 0.0, y: 9.5))

    cgContext.saveGState()
    applyDropShadow(to: cgContext)
    cgContext.addPath(cross.cgPath)
    cgContext.setStrokeColor(UIColor.white.cgColor)
    cgContext.setLineWidth(3.2)
    cgContext.setLineCap(.butt)
    cgContext.strokePath()
    cgContext.restoreGState()

    clearShadow(in: cgContext)
    cgContext.addPath(cross.cgPath)
    cgContext.setStrokeColor(UIColor(white: 0.04, alpha: 1.0).cgColor)
    cgContext.setLineWidth(1.4)
    cgContext.setLineCap(.butt)
    cgContext.strokePath()
  }

  /// Symmetrical horizontal double-headed resize arrow: hotspot `(0, 0)` centered.
  private static func drawResizeLeftRight(in cgContext: CGContext) {
    let path = doubleArrowPath(horizontal: true)
    drawTwoPassFilledCursor(path: path, in: cgContext)
  }

  /// Symmetrical vertical double-headed resize arrow: hotspot `(0, 0)` centered.
  private static func drawResizeUpDown(in cgContext: CGContext) {
    let path = doubleArrowPath(horizontal: false)
    drawTwoPassFilledCursor(path: path, in: cgContext)
  }

  private static func doubleArrowPath(horizontal: Bool) -> UIBezierPath {
    let tip: CGFloat = 10.5
    let headInner: CGFloat = 5.7 // 4.8pt head depth
    let headHalfHeight: CGFloat = 4.4
    let shaftHalfThickness: CGFloat = 1.1

    let points: [CGPoint] = [
      CGPoint(x: -tip, y: 0.0),
      CGPoint(x: -headInner, y: -headHalfHeight),
      CGPoint(x: -headInner, y: -shaftHalfThickness),
      CGPoint(x: headInner, y: -shaftHalfThickness),
      CGPoint(x: headInner, y: -headHalfHeight),
      CGPoint(x: tip, y: 0.0),
      CGPoint(x: headInner, y: headHalfHeight),
      CGPoint(x: headInner, y: shaftHalfThickness),
      CGPoint(x: -headInner, y: shaftHalfThickness),
      CGPoint(x: -headInner, y: headHalfHeight),
    ]

    let path = UIBezierPath()
    for (index, rawPoint) in points.enumerated() {
      let pt = horizontal ? rawPoint : CGPoint(x: rawPoint.y, y: rawPoint.x)
      if index == 0 {
        path.move(to: pt)
      } else {
        path.addLine(to: pt)
      }
    }
    path.close()
    return path
  }

  private static func drawTwoPassFilledCursor(path: UIBezierPath, in cgContext: CGContext) {
    cgContext.saveGState()
    applyDropShadow(to: cgContext)
    cgContext.addPath(path.cgPath)
    cgContext.setStrokeColor(UIColor.white.cgColor)
    cgContext.setLineWidth(2.6)
    cgContext.setLineJoin(.round)
    cgContext.strokePath()
    cgContext.restoreGState()

    clearShadow(in: cgContext)
    cgContext.addPath(path.cgPath)
    cgContext.setFillColor(UIColor(white: 0.04, alpha: 1.0).cgColor)
    cgContext.fillPath()
  }
}

/// 120Hz zero-latency macOS-native hardware cursor overlay rendered purely via Core Animation `CALayer`
/// backed by cached `@3x` vector `CGImage` sprites.
///
/// Updates position, shape, and visibility synchronously with implicit Core Animation actions disabled
/// (`CATransaction.setDisableActions(true)`) so the cursor tracks 120Hz ProMotion pointer/drag samples
/// with zero SwiftUI layout passes, zero lag, and zero overshoot bounce.
public final class MacCursorOverlayView: UIView {
  private let cursorLayer = CALayer()
  private var lastLaidOutSize: CGSize = .zero
  private var hasConfiguredInitialSprite: Bool = false

  public private(set) var shape: MacCursorShape = .arrow
  public private(set) var isCursorVisible: Bool = false
  public private(set) var cursorPosition: CGPoint = .zero
  public private(set) var cursorScale: CGFloat = 1.0

  /// Computes a proportional cursor scale factor for an external monitor so the macOS cursor keeps
  /// ~2.0% display height across 720p, 1080p, 1440p, and 4K@1x/2x monitors without looking tiny or oversized.
  nonisolated public static func recommendedExternalDisplayCursorScale(
    videoRectSize: CGSize,
    screenScale: CGFloat = 1.0
  ) -> CGFloat {
    _ = screenScale
    guard videoRectSize.height.isFinite, videoRectSize.height > 1 else {
      return 1.0
    }
    return min(max(videoRectSize.height / 1000.0, 0.85), 2.25)
  }

  /// Invoked when the overlay bounds change (rotation, split view, or external display resize)
  /// so the owner can re-project the normalized cursor position into the updated coordinate space.
  public var onBoundsDidChange: (() -> Void)?

  public override init(frame: CGRect) {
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
    accessibilityIdentifier = "macCursorOverlayView"

    cursorLayer.allowsEdgeAntialiasing = true
    cursorLayer.magnificationFilter = .linear
    cursorLayer.minificationFilter = .trilinear
    cursorLayer.isHidden = true
    cursorLayer.opacity = 0.0
    layer.addSublayer(cursorLayer)
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    if bounds.size != lastLaidOutSize {
      lastLaidOutSize = bounds.size
      onBoundsDidChange?()
    }
  }

  /// Synchronously updates cursor position, shape, and visibility without animation lag.
  public func update(position: CGPoint, shape: MacCursorShape, visible: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    guard visible, position.x.isFinite, position.y.isFinite else {
      isCursorVisible = false
      cursorLayer.isHidden = true
      cursorLayer.opacity = 0.0
      return
    }

    if !hasConfiguredInitialSprite || self.shape != shape {
      applySprite(for: shape)
    }

    self.shape = shape
    cursorPosition = position
    isCursorVisible = true

    cursorLayer.position = position
    cursorLayer.isHidden = false
    cursorLayer.opacity = 1.0
  }

  /// Updates the active macOS cursor shape while preserving current position and visibility.
  public func setShape(_ shape: MacCursorShape) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    if !hasConfiguredInitialSprite || self.shape != shape {
      applySprite(for: shape)
      self.shape = shape
    }
  }

  /// Updates the cursor scale factor while preserving exact normalized hotspot alignment.
  public func setCursorScale(_ scale: CGFloat) {
    let clamped: CGFloat = scale.isFinite ? min(max(scale, 0.5), 3.0) : 1.0
    guard abs(clamped - cursorScale) > 0.005 else { return }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    cursorScale = clamped
    if hasConfiguredInitialSprite {
      applySprite(for: shape)
    }
  }

  /// Shows or hides the cursor at its last known position and shape.
  public func setVisible(_ visible: Bool) {
    if visible {
      update(position: cursorPosition, shape: shape, visible: true)
    } else {
      hide()
    }
  }

  /// Immediately hides the cursor without implicit fade animations.
  public func hide() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    isCursorVisible = false
    cursorLayer.isHidden = true
    cursorLayer.opacity = 0.0
  }

  /// Normalized `[0, 1] × [0, 1]` hotspot anchor (`CALayer.anchorPoint`) for the given shape.
  public static func hotspotNormalized(for shape: MacCursorShape) -> CGPoint {
    MacCursorSpriteCache.sprite(for: shape).anchorPoint
  }

  private func applySprite(for shape: MacCursorShape) {
    let sprite = MacCursorSpriteCache.sprite(for: shape)
    cursorLayer.contents = sprite.cgImage
    cursorLayer.contentsScale = sprite.scale
    cursorLayer.bounds = CGRect(
      origin: .zero,
      size: CGSize(
        width: sprite.logicalSize.width * cursorScale,
        height: sprite.logicalSize.height * cursorScale
      )
    )
    cursorLayer.anchorPoint = sprite.anchorPoint
    hasConfiguredInitialSprite = true
  }
}
