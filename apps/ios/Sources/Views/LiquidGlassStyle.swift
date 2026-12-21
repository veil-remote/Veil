import CoreGraphics
import SwiftUI
import UIKit

// MARK: - Native System Glass (iOS 26 Liquid Glass + .regularMaterial fallback)

/// Groups adjacent glass surfaces in iOS 26 `GlassEffectContainer(spacing:)` so system refraction and morphing unify.
public struct SystemGlassContainer<Content: View>: View {
  public let spacing: CGFloat?
  @ViewBuilder public let content: () -> Content

  public init(spacing: CGFloat? = 12, @ViewBuilder content: @escaping () -> Content) {
    self.spacing = spacing
    self.content = content
  }

  public var body: some View {
    if #available(iOS 26.0, *) {
      GlassEffectContainer(spacing: spacing) {
        content()
      }
    } else {
      content()
    }
  }
}

public extension View {
  /// System interactive or static Liquid Glass capsule (`Glass.regular.interactive()` on iOS 26, `.regularMaterial` fallback).
  @ViewBuilder
  func systemGlassCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
    if #available(iOS 26.0, *) {
      let baseGlass: Glass = interactive ? Glass.regular.interactive() : Glass.regular
      if let tint {
        self.glassEffect(baseGlass.tint(tint), in: .capsule)
      } else {
        self.glassEffect(baseGlass, in: .capsule)
      }
    } else {
      self.background(.regularMaterial, in: Capsule())
    }
  }

  /// System Liquid Glass circle (`Glass.regular.interactive()` in `.circle` on iOS 26, `.regularMaterial` fallback).
  @ViewBuilder
  func systemGlassCircle(interactive: Bool = true, tint: Color? = nil) -> some View {
    if #available(iOS 26.0, *) {
      let baseGlass: Glass = interactive ? Glass.regular.interactive() : Glass.regular
      if let tint {
        self.glassEffect(baseGlass.tint(tint), in: .circle)
      } else {
        self.glassEffect(baseGlass, in: .circle)
      }
    } else {
      self.background(.regularMaterial, in: Circle())
    }
  }

  /// System Liquid Glass panel (`Glass.regular` in `.rect(cornerRadius:)` on iOS 26, `.regularMaterial` fallback).
  @ViewBuilder
  func systemGlassPanel(cornerRadius: CGFloat = 28, tint: Color? = nil) -> some View {
    if #available(iOS 26.0, *) {
      if let tint {
        self.glassEffect(Glass.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
      } else {
        self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
      }
    } else {
      self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
  }

  /// Participates in native iOS 26 `GlassEffectContainer` matched-geometry shape morphing,
  /// with an optional anchor-aligned scale+opacity transition on `< iOS 26`.
  @ViewBuilder
  func systemGlassMorph(
    id: String,
    in namespace: Namespace.ID,
    fallbackTransitionAnchor: UnitPoint? = nil
  ) -> some View {
    if #available(iOS 26.0, *) {
      self
        .glassEffectID(id, in: namespace)
        .glassEffectTransition(.matchedGeometry)
    } else if let anchor = fallbackTransitionAnchor {
      self
        .transition(.opacity.combined(with: .scale(0.92, anchor: anchor)))
    } else {
      self
    }
  }

  /// Transparent canvas for native iOS 26 floating Liquid Glass sheets so system glass shows through
  /// (`NavigationStack`, `Form`, and `List` clear backgrounds), falling back to `VeilSurface.pageBackground` on `< iOS 26`.
  @ViewBuilder
  func veilLiquidGlassSheetCanvas() -> some View {
    if #available(iOS 26.0, *) {
      self
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .scrollContentBackground(.hidden)
        .containerBackground(.clear, for: .navigation)
        .background(
          CompactHeightSheetConfigurator()
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
    } else {
      self
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(VeilSurface.pageBackground)
        .background(
          CompactHeightSheetConfigurator()
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
    }
  }

  /// Solid opaque grouped sheet canvas for Settings and connectivity subpages so 120Hz scrolling stays crisp
  /// without compositing translucent washes over live sheet blur, while preserving landscape sheet attachment.
  @ViewBuilder
  func veilSolidGroupedSheetCanvas() -> some View {
    self
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .background(VeilSurface.groupedSheetBackground.ignoresSafeArea())
      .containerBackground(VeilSurface.groupedSheetBackground, for: .navigation)
      .background(
        CompactHeightSheetConfigurator()
          .frame(width: 0, height: 0)
          .allowsHitTesting(false)
      )
  }

  /// Disables iOS 26 automatic scroll-edge blur refraction on grouped Settings scroll views to eliminate
  /// double-layered text ghosting during fast 120Hz scrolling.
  @ViewBuilder
  func veilCrispSheetScrollView() -> some View {
    if #available(iOS 26.0, *) {
      self
        .scrollEdgeEffectHidden(true, for: .all)
        .clipped()
    } else {
      self.clipped()
    }
  }

  /// Applies partial-height initial detents + drag indicator for iOS 26 floating Liquid Glass Sheet morphing
  /// without overriding `.presentationBackground(...)`.
  @ViewBuilder
  func veilLiquidGlassSheetDetents(_ detents: Set<PresentationDetent>, enabled: Bool) -> some View {
    if enabled, #available(iOS 26.0, *) {
      self
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
    } else {
      self
    }
  }
}

/// Ensures presented sheets attach edge-to-edge in compact-height (iPhone landscape) instead of collapsing
/// into a detached narrow portrait-width column, while leaving portrait and regular-height iPad sheets untouched.
struct CompactHeightSheetConfigurator: UIViewRepresentable {
  func makeUIView(context: Context) -> ConfiguratorView {
    ConfiguratorView(frame: .zero)
  }

  func updateUIView(_ uiView: ConfiguratorView, context: Context) {
    uiView.applyConfigurationIfNeeded()
  }

  final class ConfiguratorView: UIView {
    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      isUserInteractionEnabled = false
      registerForTraitChanges([UITraitVerticalSizeClass.self]) { (self: Self, _) in
        self.applyConfigurationIfNeeded()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      applyConfigurationIfNeeded()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      applyConfigurationIfNeeded()
    }

    func applyConfigurationIfNeeded() {
      guard traitCollection.verticalSizeClass == .compact else { return }
      guard let sheet = resolveSheetPresentationController() else { return }
      if !sheet.prefersEdgeAttachedInCompactHeight {
        sheet.prefersEdgeAttachedInCompactHeight = true
      }
      if sheet.widthFollowsPreferredContentSizeWhenEdgeAttached {
        sheet.widthFollowsPreferredContentSizeWhenEdgeAttached = false
      }
    }

    private func resolveSheetPresentationController() -> UISheetPresentationController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController {
          if let sheet = vc.sheetPresentationController {
            return sheet
          }
          if let sheet = vc.navigationController?.sheetPresentationController {
            return sheet
          }
          if let sheet = vc.parent?.sheetPresentationController {
            return sheet
          }
        }
        responder = current.next
      }
      return nil
    }
  }
}

/// Adaptive sheet sizing across iPad/regular-height (`.fitted`), compact landscape iPhone (`.page`),
/// and portrait iPhone (default system detent behavior).
struct AdaptiveSheetPresentationSizing: ViewModifier {
  let useRegularFitted: Bool
  let isCompactLandscape: Bool

  func body(content: Content) -> some View {
    if useRegularFitted {
      content.presentationSizing(.fitted)
    } else if isCompactLandscape {
      content.presentationSizing(.page)
    } else {
      content
    }
  }
}

// MARK: - Veil Motion Tokens & Unified Press Feedback

/// Restrained, zero-overshoot motion language (`extraBounce: 0`) for Veil UI interactions.
public enum VeilMotion {
  /// Quick press-down / release feedback (`0.16s`).
  public static let micro: Animation = .smooth(duration: 0.16, extraBounce: 0)
  /// Search clear button & inline icon enter/exit (`0.20s`).
  public static let clearButton: Animation = .smooth(duration: 0.20, extraBounce: 0)
  /// Asymmetric crisp dismissal (`0.20s`, zero overshoot) for popovers, toasts, and overlay cards.
  public static let dismiss: Animation = .smooth(duration: 0.20, extraBounce: 0)
  /// Control toggles, segmented switches, status transitions (`0.22s`).
  public static let control: Animation = .smooth(duration: 0.22, extraBounce: 0)
  /// Popovers, menu drill-in/out, control center subpages (`0.28s`).
  public static let panel: Animation = .smooth(duration: 0.28, extraBounce: 0)
  /// Overlay cards, list/grid layout transitions (`0.32s`).
  public static let emphasis: Animation = .smooth(duration: 0.32, extraBounce: 0)
}

/// Unified tactile press feedback for interactive cards, tiles, capsules, rows, and compact icon buttons.
public struct VeilPressButtonStyle: ButtonStyle {
  public let pressedScale: CGFloat
  public let pressedOpacity: Double

  public init(pressedScale: CGFloat = 0.965, pressedOpacity: Double = 0.90) {
    self.pressedScale = pressedScale
    self.pressedOpacity = pressedOpacity
  }

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
      .opacity(configuration.isPressed ? pressedOpacity : 1.0)
      .animation(VeilMotion.micro, value: configuration.isPressed)
  }
}

public extension ButtonStyle where Self == VeilPressButtonStyle {
  static var veilCard: VeilPressButtonStyle { VeilPressButtonStyle(pressedScale: 0.975, pressedOpacity: 0.96) }
  static var veilTile: VeilPressButtonStyle { VeilPressButtonStyle(pressedScale: 0.965, pressedOpacity: 0.92) }
  static var veilControl: VeilPressButtonStyle { VeilPressButtonStyle(pressedScale: 0.96, pressedOpacity: 0.88) }
  static var veilRow: VeilPressButtonStyle { VeilPressButtonStyle(pressedScale: 0.985, pressedOpacity: 0.84) }
  static var veilCompactIcon: VeilPressButtonStyle { VeilPressButtonStyle(pressedScale: 0.90, pressedOpacity: 0.78) }
}

// MARK: - Adaptive Outer Surface Palette (Pure Black Dark Mode + Clean Apple Light Mode)

public enum VeilSurface {
  /// Light: RGB(242, 243, 247) · Dark: Pure Black #000000 (eliminates color-temperature jump into dark session).
  public static let pageBackground = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.black
        : UIColor(red: 242 / 255, green: 243 / 255, blue: 247 / 255, alpha: 1)
    }
  )

  /// Light: #FFFFFF · Dark: Deep Charcoal RGB(28, 28, 32).
  public static let cardBackground = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 28 / 255, green: 28 / 255, blue: 32 / 255, alpha: 1)
        : UIColor.white
    }
  )

  /// Light: RGB(242, 242, 247) · Dark: RGB(40, 40, 46).
  public static let subcardBackground = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 40 / 255, green: 40 / 255, blue: 46 / 255, alpha: 1)
        : UIColor(red: 242 / 255, green: 242 / 255, blue: 247 / 255, alpha: 1)
    }
  )

  /// Adaptive translucent card surface for iOS 26+ floating Liquid Glass sheets (`cardBackground` fallback on `< iOS 26`).
  public static let sheetCardBackground: Color = {
    if #available(iOS 26.0, *) {
      return Color(
        uiColor: UIColor { traits in
          traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.09)
            : UIColor.white.withAlphaComponent(0.72)
        }
      )
    }
    return cardBackground
  }()

  /// Adaptive translucent nested subcard surface for iOS 26+ floating Liquid Glass sheets (`subcardBackground` fallback on `< iOS 26`).
  public static let sheetSubcardBackground: Color = {
    if #available(iOS 26.0, *) {
      return Color(
        uiColor: UIColor { traits in
          traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.07)
            : UIColor.black.withAlphaComponent(0.045)
        }
      )
    }
    return subcardBackground
  }()

  /// Subtle adaptive backdrop inside iOS 26+ floating Liquid Glass sheets so zoom morph transitions
  /// align sheet container surface and content reveal/dismiss smoothly without leaving a blank shell.
  public static let sheetCanvasBackdrop = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 22 / 255, green: 22 / 255, blue: 26 / 255, alpha: 0.24)
        : UIColor(white: 1.0, alpha: 0.12)
    }
  )

  /// Opaque grouped sheet canvas background (`alpha == 1`) with elevated dark support.
  public static let groupedSheetBackground = Color(
    uiColor: UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return traits.userInterfaceLevel == .elevated
          ? UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1)
          : UIColor.black
      }
      return UIColor(red: 242 / 255, green: 243 / 255, blue: 247 / 255, alpha: 1)
    }
  )

  /// Opaque grouped sheet card background (`alpha == 1`) with elevated dark support.
  public static let groupedSheetCardBackground = Color(
    uiColor: UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return traits.userInterfaceLevel == .elevated
          ? UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1)
          : UIColor(red: 28 / 255, green: 28 / 255, blue: 32 / 255, alpha: 1)
      }
      return UIColor.white
    }
  )

  /// Opaque grouped sheet nested subcard background (`alpha == 1`) with elevated dark support.
  public static let groupedSheetSubcardBackground = Color(
    uiColor: UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return traits.userInterfaceLevel == .elevated
          ? UIColor(red: 58 / 255, green: 58 / 255, blue: 60 / 255, alpha: 1)
          : UIColor(red: 40 / 255, green: 40 / 255, blue: 46 / 255, alpha: 1)
      }
      return UIColor(red: 242 / 255, green: 242 / 255, blue: 247 / 255, alpha: 1)
    }
  )

  /// Hairline separator/thumbnail frame adaptive contrast.
  public static let hairlineBorder = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.11)
        : UIColor.black.withAlphaComponent(0.08)
    }
  )

  /// Selection highlight tint for Settings gesture guide rows.
  public static let selectionTint = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 52 / 255, green: 132 / 255, blue: 245 / 255, alpha: 0.22)
        : UIColor(red: 229 / 255, green: 241 / 255, blue: 254 / 255, alpha: 1)
    }
  )

  public static let onlineGreen = Color(red: 101 / 255, green: 197 / 255, blue: 102 / 255)
  public static let errorRed = Color(red: 224 / 255, green: 79 / 255, blue: 51 / 255)
}

// MARK: - Native Two-Stage Sheet Detent & Continuous Backdrop Scale Controller

/// Logical detent stages for the App Library `.sheet` (`0.45 = peek`, `.large = full launcher`).
public enum DockSheetDetentStage: Equatable, Sendable {
  case collapsed
  case peek
  case large

  public static let peekFraction: CGFloat = 0.45
  public static let largeEffectiveFraction: CGFloat = 0.93

  public static let peekDetent: PresentationDetent = .fraction(peekFraction)
  public static let largeDetent: PresentationDetent = .large

  /// Backwards-compatible alias for the initial 0.45 peek detent.
  public static var medium: DockSheetDetentStage { .peek }

  public var presentationDetent: PresentationDetent {
    switch self {
    case .collapsed, .peek:
      Self.peekDetent
    case .large:
      Self.largeDetent
    }
  }

  /// Nominal visible height fraction for backdrop scale interpolation.
  public var nominalSheetFraction: CGFloat {
    switch self {
    case .collapsed: 0.0
    case .peek: Self.peekFraction
    case .large: 1.0
    }
  }

  /// Target background session scale (`1.0` collapsed, `0.94` at `0.45`, `0.88` at `.large`).
  public var backgroundSessionScale: CGFloat {
    switch self {
    case .collapsed: 1.00
    case .peek: 0.94
    case .large: 0.88
    }
  }

  /// Advances one detent stage upward (`collapsed -> peek -> large`).
  public var steppedUp: DockSheetDetentStage {
    switch self {
    case .collapsed: .peek
    case .peek, .large: .large
    }
  }

  /// Retreats one detent stage downward (`large -> peek -> collapsed`).
  public var steppedDown: DockSheetDetentStage {
    switch self {
    case .large: .peek
    case .peek, .collapsed: .collapsed
    }
  }

  public static func from(detent: PresentationDetent, isPresented: Bool = true) -> DockSheetDetentStage {
    guard isPresented else { return .collapsed }
    if detent == Self.largeDetent {
      return .large
    }
    return .peek
  }
}

/// Stepwise detent transition rules and continuous backdrop scale interpolation (`0.94 / 0.88 / 0.82`).
public enum DockSheetDetentController {
  public static let stepUpActivationPull: CGFloat = 28
  public static let stepDownDelta: CGFloat = 48

  public static func isVerticalDrag(translation: CGSize) -> Bool {
    abs(translation.height) > abs(translation.width) * 1.15 && abs(translation.height) >= 10
  }

  /// Evaluates live finger translation (`translationY < 0` is upward) relative to `initialStage`.
  /// Strictly advances or retreats at most ONE detent stage per drag gesture so a single swipe never jumps straight to full-screen.
  public static func stageDuringDrag(
    initialStage: DockSheetDetentStage,
    translationY: CGFloat
  ) -> DockSheetDetentStage {
    if translationY <= -stepUpActivationPull {
      return initialStage.steppedUp
    }
    if translationY >= stepDownDelta {
      return initialStage.steppedDown
    }
    return initialStage
  }

  /// Evaluates final resting stage on finger release, factoring in predicted end velocity/translation while preserving single-step progression.
  public static func stageOnDragEnd(
    initialStage: DockSheetDetentStage,
    translationY: CGFloat,
    predictedEndTranslationY: CGFloat
  ) -> DockSheetDetentStage {
    let effectiveY = translationY * 0.45 + predictedEndTranslationY * 0.55
    return stageDuringDrag(initialStage: initialStage, translationY: effectiveY)
  }

  /// Continuously interpolates background session scale (`1.00 -> 0.94 -> 0.88`), dimming opacity,
  /// and video container corner radius from the sheet's real-time visible height fraction.
  public static func interpolatedBackdropMetrics(
    sheetFraction rawFraction: CGFloat
  ) -> (scale: CGFloat, dimOpacity: CGFloat, cornerRadius: CGFloat) {
    let f = min(max(rawFraction, 0), 1)
    let peekF = DockSheetDetentStage.peekFraction
    let largeF = DockSheetDetentStage.largeEffectiveFraction

    if f <= 0.0001 {
      return (scale: 1.0, dimOpacity: 0.0, cornerRadius: 0.0)
    }

    if f <= peekF {
      let t = f / peekF
      return (
        scale: 1.0 - (1.0 - 0.94) * t,
        dimOpacity: 0.22 * t,
        cornerRadius: 20.0 * t
      )
    }

    let t = min(1.0, (f - peekF) / max(0.01, largeF - peekF))
    return (
      scale: 0.94 - (0.94 - 0.88) * t,
      dimOpacity: 0.22 + (0.42 - 0.22) * t,
      cornerRadius: 20.0 + (26.0 - 20.0) * t
    )
  }
}

// MARK: - Geometry & Layout Metrics Helpers

/// Physical edge of the screen occupied by the iPhone Dynamic Island / notch in landscape.
public enum LandscapeCutoutSide: Equatable, Sendable {
  case none
  case leading
  case trailing
  case both
}

/// Safe-area geometry metrics for session layout inspection and tests.
public struct SessionSafeAreaMetrics: Equatable, Sendable {
  public static let capsuleExtraBottomGap: CGFloat = 14
  public static let homeIndicatorTopFromBottom: CGFloat = 13

  public let topInset: CGFloat
  public let bottomInset: CGFloat
  public let leadingInset: CGFloat
  public let trailingInset: CGFloat
  public let interfaceOrientation: UIInterfaceOrientation

  public init(
    topInset: CGFloat,
    bottomInset: CGFloat,
    leadingInset: CGFloat = 0,
    trailingInset: CGFloat = 0,
    interfaceOrientation: UIInterfaceOrientation = .unknown
  ) {
    self.topInset = max(0, topInset)
    self.bottomInset = max(0, bottomInset)
    self.leadingInset = max(0, leadingInset)
    self.trailingInset = max(0, trailingInset)
    self.interfaceOrientation = interfaceOrientation
  }

  public init(
    edgeInsets: EdgeInsets,
    interfaceOrientation: UIInterfaceOrientation = .unknown
  ) {
    self.init(
      topInset: edgeInsets.top,
      bottomInset: edgeInsets.bottom,
      leadingInset: edgeInsets.leading,
      trailingInset: edgeInsets.trailing,
      interfaceOrientation: interfaceOrientation
    )
  }

  /// Resolves which horizontal edge physically houses the Dynamic Island / notch in landscape:
  /// - `UIInterfaceOrientation.landscapeRight` (`== UIDeviceOrientation.landscapeLeft`): Dynamic Island is on the physical **LEFT** (`.leading`).
  /// - `UIInterfaceOrientation.landscapeLeft` (`== UIDeviceOrientation.landscapeRight`): Dynamic Island is on the physical **RIGHT** (`.trailing`).
  /// - When `safeAreaLeading == 0 && safeAreaTrailing == 0` (e.g. iPad), returns `.none`.
  public static func landscapeCutoutSide(
    interfaceOrientation: UIInterfaceOrientation,
    safeAreaLeading: CGFloat,
    safeAreaTrailing: CGFloat
  ) -> LandscapeCutoutSide {
    let l = max(0, safeAreaLeading)
    let r = max(0, safeAreaTrailing)
    guard l > 0 || r > 0 else { return .none }
    switch interfaceOrientation {
    case .landscapeRight:
      if l > 0 { return .leading }
      if r > 0 { return .trailing }
      return .none
    case .landscapeLeft:
      if r > 0 { return .trailing }
      if l > 0 { return .leading }
      return .none
    default:
      if l > 0 && r > 0 { return .both }
      if l > 0 { return .leading }
      if r > 0 { return .trailing }
      return .none
    }
  }

  /// Effective horizontal cutout insets in landscape so interactive rails strictly clear the physical Dynamic Island
  /// without wasting 62pt on the smooth cutout-free opposite edge.
  public static func effectiveLandscapeCutoutInsets(
    interfaceOrientation: UIInterfaceOrientation,
    safeAreaLeading: CGFloat,
    safeAreaTrailing: CGFloat
  ) -> (leading: CGFloat, trailing: CGFloat) {
    let l = max(0, safeAreaLeading)
    let r = max(0, safeAreaTrailing)
    switch landscapeCutoutSide(
      interfaceOrientation: interfaceOrientation,
      safeAreaLeading: l,
      safeAreaTrailing: r
    ) {
    case .none:
      return (0, 0)
    case .leading:
      return (l, 0)
    case .trailing:
      return (0, r)
    case .both:
      return (l, r)
    }
  }

  public var effectiveLandscapeCutoutInsets: (leading: CGFloat, trailing: CGFloat) {
    Self.effectiveLandscapeCutoutInsets(
      interfaceOrientation: interfaceOrientation,
      safeAreaLeading: leadingInset,
      safeAreaTrailing: trailingInset
    )
  }

  @MainActor
  private static func primaryApplicationWindowScene() -> UIWindowScene? {
    let appScenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.session.role == .windowApplication }
    return appScenes.first(where: { $0.activationState == .foregroundActive })
      ?? appScenes.first
      ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
  }

  @MainActor
  public static func currentInterfaceOrientation() -> UIInterfaceOrientation {
    primaryApplicationWindowScene()?.effectiveGeometry.interfaceOrientation ?? .unknown
  }

  @MainActor
  public static func fromWindow(
    _ window: UIWindow?,
    fallbackScene: UIWindowScene? = nil
  ) -> SessionSafeAreaMetrics {
    let scene = window?.windowScene ?? fallbackScene ?? primaryApplicationWindowScene()
    let orientation = scene?.effectiveGeometry.interfaceOrientation ?? .unknown
    let insets = window?.safeAreaInsets ?? .zero
    return SessionSafeAreaMetrics(
      topInset: insets.top,
      bottomInset: insets.bottom,
      leadingInset: insets.left,
      trailingInset: insets.right,
      interfaceOrientation: orientation
    )
  }

  @MainActor
  public static func primaryApplicationWindows(in scene: UIWindowScene?) -> [UIWindow] {
    guard let scene else { return [] }
    let visibleNormal = scene.windows.filter {
      !($0 is PassthroughHUDWindow) && !$0.isHidden && $0.windowLevel == .normal
    }
    if !visibleNormal.isEmpty {
      return visibleNormal
    }
    return scene.windows.filter { !($0 is PassthroughHUDWindow) }
  }

  @MainActor
  public static func currentWindowFallback() -> SessionSafeAreaMetrics {
    let scene = primaryApplicationWindowScene()
    let mainWindows = primaryApplicationWindows(in: scene)
    let candidateWindow = mainWindows.first(where: \.isKeyWindow)
      ?? mainWindows.first
      ?? scene?.windows.first
    return fromWindow(candidateWindow, fallbackScene: scene)
  }

  public var capsuleBottomOffsetFromScreen: CGFloat {
    bottomInset + Self.capsuleExtraBottomGap
  }

  public var clearanceAboveHomeIndicator: CGFloat {
    max(0, capsuleBottomOffsetFromScreen - Self.homeIndicatorTopFromBottom)
  }

  public var drawerPreviewTopInset: CGFloat {
    topInset + 8
  }

  public var drawerOpenTopInset: CGFloat {
    topInset + 76
  }

  public var drawerBottomPadding: CGFloat {
    max(bottomInset, 16) + 8
  }

  public func maxPopoverHeight(screenHeight: CGFloat, reservedBottomHeight: CGFloat = 96) -> CGFloat {
    let available = screenHeight - topInset - 16 - capsuleBottomOffsetFromScreen - reservedBottomHeight
    return max(180, available)
  }
}

/// Pure vertical gesture math utilities retained for unit-test compatibility.
public enum DrawerGesturePhysics {
  public static let openSpring = Animation.spring(response: 0.36, dampingFraction: 0.82)

  public static func isVerticalDrawerIntent(translation: CGSize) -> Bool {
    abs(translation.height) > abs(translation.width) * 1.25 && abs(translation.height) >= 8
  }

  public static func progress(startProgress: CGFloat, translationY: CGFloat, travelDistance: CGFloat) -> CGFloat {
    let distance = max(1, travelDistance)
    let raw = startProgress + (-translationY / distance)
    if raw < 0 {
      return raw * 0.18
    }
    if raw > 1 {
      let excess = raw - 1
      return 1 + (excess / (1 + excess * 3.5)) * 0.08
    }
    return raw
  }

  public static func shouldSettleOpen(
    startProgress: CGFloat,
    currentProgress: CGFloat,
    predictedEndDeltaY: CGFloat,
    travelDistance: CGFloat
  ) -> Bool {
    _ = travelDistance
    if startProgress < 0.5 {
      return currentProgress >= 0.28 || (currentProgress >= 0.10 && predictedEndDeltaY <= -140)
    }
    let shouldClose = currentProgress <= 0.72 || (currentProgress <= 0.92 && predictedEndDeltaY >= 140)
    return !shouldClose
  }

  public static func videoDepthTransform(progress: CGFloat) -> (scale: CGFloat, cornerRadius: CGFloat, dimOpacity: CGFloat) {
    let p = min(max(progress, 0), 1)
    return (
      scale: 1.0 - 0.12 * p,
      cornerRadius: 26 * p,
      dimOpacity: 0.42 * p
    )
  }
}

/// Computes horizontal sticky leading offsets for window group headers.
public enum WindowGroupHeaderLayout {
  public static func stickyLeadingOffset(
    cardMinXInScroll: CGFloat,
    cardWidth: CGFloat,
    headerWidth: CGFloat,
    horizontalPadding: CGFloat = 12,
    leadingAnchorX: CGFloat = 0
  ) -> CGFloat {
    let maxOffset = max(0, cardWidth - headerWidth - horizontalPadding * 2)
    let rawShift = leadingAnchorX - cardMinXInScroll
    guard rawShift > 0 else { return 0 }
    return min(rawShift, maxOffset)
  }
}

/// Real-time height-driven row count calculator for the App Library `窗口` section (`1 row -> 2 rows -> 3+ rows`)
/// with detent-stage minimum floor (`peek`/`0.72` -> `>= 1`, `.large` -> `>= 2`) and `8pt` hysteresis deadband.
public enum DrawerWindowRowCalculator {
  /// Non-window vertical chrome budget on a reference `874pt` iPhone 17 / 17 Pro display
  /// (grabber + section title + Dock strip + Apps peek + bottom-pinned search bar).
  public static let defaultHeaderHeight: CGFloat = 490
  /// Single window tile height (`94pt` thumbnail + `6pt` spacing + `16pt` title line).
  public static let defaultCellHeight: CGFloat = 116
  /// Vertical spacing between stacked window rows.
  public static let defaultRowSpacing: CGFloat = 10
  /// Total deadband width (`±4pt` around each row threshold, `8pt` total) preventing boundary oscillation during live dragging.
  public static let defaultHysteresis: CGFloat = 8

  /// Minimum row count floor mandated by the active detent stage (`peek` -> `1`, `large` -> `2`).
  public static func minimumRows(for stage: DockSheetDetentStage) -> Int {
    switch stage {
    case .collapsed, .peek:
      1
    case .large:
      2
    }
  }

  /// Adapts `headerHeight` to the host window's height (`490pt` on `874pt` iPhone 17 / 17 Pro)
  /// so `0.72` always stays `1` row, `.large` rests at `2` rows, and pulling higher expands to `3+` rows across device sizes.
  public static func recommendedHeaderHeight(forWindowHeight windowHeight: CGFloat) -> CGFloat {
    guard windowHeight > 0 else { return defaultHeaderHeight }
    if abs(windowHeight - 874) <= 2 {
      return defaultHeaderHeight
    }
    return min(560, max(140, (windowHeight * 0.56).rounded()))
  }

  /// Exact mathematical boundary height where `floor((height - headerHeight) / (cellHeight + rowSpacing))` reaches `targetRows`.
  public static func thresholdHeight(
    forRows targetRows: Int,
    headerHeight: CGFloat = defaultHeaderHeight,
    cellHeight: CGFloat = defaultCellHeight,
    rowSpacing: CGFloat = defaultRowSpacing
  ) -> CGFloat {
    guard targetRows > 1 else { return 0 }
    let stride = max(1, cellHeight + rowSpacing)
    return headerHeight + CGFloat(targetRows) * stride
  }

  /// Computes target window row count from real-time drawer `contentHeight`:
  /// `rows = max(1, floor((contentHeight - headerHeight) / (cellHeight + rowSpacing)))`,
  /// stabilized by `hysteresis` (`8pt` deadband around thresholds when `previousRows` is provided)
  /// and floored by `minimumRows(for: stage)`.
  public static func rows(
    forHeight contentHeight: CGFloat,
    stage: DockSheetDetentStage = .peek,
    previousRows: Int? = nil,
    headerHeight: CGFloat = defaultHeaderHeight,
    cellHeight: CGFloat = defaultCellHeight,
    rowSpacing: CGFloat = defaultRowSpacing,
    hysteresis: CGFloat = defaultHysteresis
  ) -> Int {
    let stride = max(1, cellHeight + rowSpacing)
    let stageFloor = minimumRows(for: stage)
    let rawRows = max(1, Int(floor((contentHeight - headerHeight) / stride)))

    guard let prev = previousRows, prev >= 1, hysteresis > 0 else {
      return max(stageFloor, rawRows)
    }

    let halfBand = hysteresis * 0.5
    var stabilized = prev

    if rawRows >= prev {
      var candidate = max(rawRows, prev + 1)
      while candidate > prev {
        let stepUpThreshold = thresholdHeight(
          forRows: candidate,
          headerHeight: headerHeight,
          cellHeight: cellHeight,
          rowSpacing: rowSpacing
        ) + halfBand
        if contentHeight >= stepUpThreshold {
          stabilized = candidate
          break
        }
        candidate -= 1
      }
    } else {
      var candidate = rawRows
      while candidate < prev {
        let stepDownThreshold = thresholdHeight(
          forRows: candidate + 1,
          headerHeight: headerHeight,
          cellHeight: cellHeight,
          rowSpacing: rowSpacing
        ) - halfBand
        if contentHeight >= stepDownThreshold {
          candidate += 1
        } else {
          break
        }
      }
      stabilized = candidate
    }

    return max(stageFloor, stabilized)
  }
}
