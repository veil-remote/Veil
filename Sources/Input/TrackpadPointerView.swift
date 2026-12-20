import UIKit

/// Crisp macOS-style relative pointer overlay with a subtle luminous hover highlight ring.
/// The layer's origin `(0, 0)` corresponds to the exact click hotspot at the arrow tip.
public final class TrackpadPointerView: UIView {
  private let hoverHaloLayer = CAShapeLayer()
  private let arrowLayer = CAShapeLayer()
  private var isCurrentlyVisible = false
  private var currentStyle: CursorVisualStyle = .hidden

  public override init(frame: CGRect) {
    super.init(frame: .zero)
    configureLayers()
  }

  public required init?(coder: NSCoder) {
    super.init(coder: coder)
    configureLayers()
  }

  private func configureLayers() {
    isUserInteractionEnabled = false
    clipsToBounds = false
    backgroundColor = .clear
    layer.opacity = 0

    let haloSize: CGFloat = 28
    hoverHaloLayer.path = UIBezierPath(
      ovalIn: CGRect(x: -haloSize / 2, y: -haloSize / 2, width: haloSize, height: haloSize)
    ).cgPath
    hoverHaloLayer.fillColor = UIColor(red: 59 / 255, green: 134 / 255, blue: 247 / 255, alpha: 0.24).cgColor
    hoverHaloLayer.strokeColor = UIColor(red: 120 / 255, green: 185 / 255, blue: 1.0, alpha: 0.80).cgColor
    hoverHaloLayer.lineWidth = 1.25
    hoverHaloLayer.position = .zero
    layer.addSublayer(hoverHaloLayer)

    let arrow = UIBezierPath()
    arrow.move(to: .zero)
    arrow.addLine(to: CGPoint(x: 0, y: 20))
    arrow.addLine(to: CGPoint(x: 5.2, y: 15.2))
    arrow.addLine(to: CGPoint(x: 8.8, y: 22.8))
    arrow.addLine(to: CGPoint(x: 11.6, y: 21.4))
    arrow.addLine(to: CGPoint(x: 7.9, y: 13.8))
    arrow.addLine(to: CGPoint(x: 14.2, y: 13.6))
    arrow.close()

    arrowLayer.path = arrow.cgPath
    arrowLayer.fillColor = UIColor(red: 0.06, green: 0.08, blue: 0.11, alpha: 1.0).cgColor
    arrowLayer.strokeColor = UIColor.white.cgColor
    arrowLayer.lineWidth = 1.75
    arrowLayer.lineJoin = .round
    arrowLayer.shadowColor = UIColor.black.cgColor
    arrowLayer.shadowOpacity = 0.45
    arrowLayer.shadowRadius = 3.0
    arrowLayer.shadowOffset = CGSize(width: 0, height: 1.5)
    layer.addSublayer(arrowLayer)
  }

  public func update(position: CGPoint, style: CursorVisualStyle, visible: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.position = position
    CATransaction.commit()

    let shouldUpdateStyle = visible != isCurrentlyVisible || style != currentStyle
    isCurrentlyVisible = visible
    currentStyle = style
    guard shouldUpdateStyle else { return }

    let haloScale: CGFloat
    let haloFill: UIColor
    let haloStroke: UIColor
    switch style {
    case .trackpadClick:
      haloScale = 0.78
      haloFill = UIColor(red: 59 / 255, green: 134 / 255, blue: 247 / 255, alpha: 0.42)
      haloStroke = UIColor.white.withAlphaComponent(0.92)
    case .trackpadDrag:
      haloScale = 1.08
      haloFill = UIColor(red: 59 / 255, green: 134 / 255, blue: 247 / 255, alpha: 0.36)
      haloStroke = UIColor(red: 145 / 255, green: 205 / 255, blue: 1.0, alpha: 0.95)
    default:
      haloScale = 1.0
      haloFill = UIColor(red: 59 / 255, green: 134 / 255, blue: 247 / 255, alpha: 0.24)
      haloStroke = UIColor(red: 120 / 255, green: 185 / 255, blue: 1.0, alpha: 0.80)
    }

    CATransaction.begin()
    CATransaction.setAnimationDuration(0.12)
    layer.opacity = visible ? 1.0 : 0.0
    hoverHaloLayer.opacity = visible ? 1.0 : 0.0
    hoverHaloLayer.transform = CATransform3DMakeScale(haloScale, haloScale, 1.0)
    hoverHaloLayer.fillColor = haloFill.cgColor
    hoverHaloLayer.strokeColor = haloStroke.cgColor
    CATransaction.commit()
  }
}
