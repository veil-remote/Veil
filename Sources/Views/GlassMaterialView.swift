import UIKit

/// UIKit counterpart of `LiquidGlassStyle`'s SwiftUI helpers.
///
/// On iOS 26+ the background is a real `UIGlassEffect` (Liquid Glass); older
/// systems — and any context where glass is unavailable, such as snapshot
/// rendering in tests — fall back to an `ultraThinMaterialDark` blur with a
/// hairline highlight rim, so contrast stays readable on both light and dark
/// backdrops without a hard fill or a bright white edge.
final class GlassMaterialView: UIVisualEffectView {
  enum Style {
    case regular
    case clear
  }

  /// The rim stroke drawn on top of the material. Deliberately faint: the
  /// native glass already carries its own specular edge, so this only adds
  /// definition where the system material is flat.
  private static let rimAlpha: CGFloat = 0.14
  private static let fallbackRimAlpha: CGFloat = 0.20

  let cornerRadius: CGFloat
  /// `true` when the effect really is Liquid Glass (iOS 26+).
  let usesNativeGlass: Bool
  let isInteractive: Bool

  private let rimLayer = CAShapeLayer()

  init(
    cornerRadius: CGFloat,
    style: Style = .regular,
    tint: UIColor? = nil,
    isInteractive: Bool = true
  ) {
    self.cornerRadius = cornerRadius
    self.usesNativeGlass = GlassMaterialView.isGlassAvailable
    self.isInteractive = isInteractive
    super.init(effect: GlassMaterialView.makeEffect(style: style, tint: tint, isInteractive: isInteractive))
    configure()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard !usesNativeGlass else { return }
    rimLayer.frame = bounds
    rimLayer.path = UIBezierPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
      cornerRadius: cornerRadius
    ).cgPath
  }

  /// `true` on iOS 26+, where `UIGlassEffect` renders the Liquid Glass material.
  static var isGlassAvailable: Bool {
    if #available(iOS 26.0, *) { return true }
    return false
  }

  private func configure() {
    clipsToBounds = true
    layer.cornerRadius = cornerRadius
    layer.cornerCurve = .continuous

    if #available(iOS 26.0, *) {
      cornerConfiguration = .capsule(maximumRadius: cornerRadius)
    }

    // Native UIGlassEffect already renders its own specular rim and lighting;
    // adding a manual stroke/gradient inside contentView creates a double border.
    guard !usesNativeGlass else { return }

    rimLayer.fillColor = UIColor.clear.cgColor
    rimLayer.strokeColor = UIColor.white
      .withAlphaComponent(Self.fallbackRimAlpha)
      .cgColor
    rimLayer.lineWidth = 1
    rimLayer.isOpaque = false
    contentView.layer.addSublayer(rimLayer)
  }

  private static func makeEffect(style: Style, tint: UIColor?, isInteractive: Bool) -> UIVisualEffect {
    if #available(iOS 26.0, *) {
      let effect = UIGlassEffect(style: style == .regular ? .regular : .clear)
      effect.isInteractive = isInteractive
      effect.tintColor = tint
      return effect
    }
    return UIBlurEffect(style: .systemUltraThinMaterialDark)
  }
}
