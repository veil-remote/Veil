import Observation
import OSLog
import PinnaceProtocol
import SwiftUI
import UIKit

/// Renders a cached or asynchronously decoded Mac app icon with a clean rounded placeholder until ready.
public struct CachedAppIconView: View {
  public let path: String
  public let hostKey: String
  public let iconCache: LauncherIconCache
  public let size: CGFloat
  public let cornerRadius: CGFloat
  public var fallbackGlyph: String? = nil

  @State private var decodedImage: UIImage?

  public init(
    path: String,
    hostKey: String,
    iconCache: LauncherIconCache,
    size: CGFloat,
    cornerRadius: CGFloat,
    fallbackGlyph: String? = nil
  ) {
    self.path = path
    self.hostKey = hostKey
    self.iconCache = iconCache
    self.size = size
    self.cornerRadius = cornerRadius
    self.fallbackGlyph = fallbackGlyph
    self._decodedImage = State(initialValue: iconCache.cachedImage(forPath: path, hostKey: hostKey))
  }

  public var body: some View {
    let resolved = decodedImage ?? iconCache.cachedImage(forPath: path, hostKey: hostKey)
    ZStack {
      if let resolved {
        Image(uiImage: resolved)
          .resizable()
          .scaledToFit()
          .frame(width: size, height: size)
          .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
          .transition(.opacity)
      } else {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .fill(Color.white.opacity(0.11))
          .frame(width: size, height: size)
          .overlay {
            if let fallbackGlyph, !fallbackGlyph.isEmpty {
              Text(fallbackGlyph)
                .font(.system(size: max(11, size * 0.38), weight: .semibold))
                .foregroundStyle(.secondary)
            }
          }
          .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.18), value: resolved != nil)
    .task(id: "\(hostKey)|\(path)") {
      decodedImage = iconCache.cachedImage(forPath: path, hostKey: hostKey)
      guard !path.isEmpty else { return }
      if decodedImage == nil {
        decodedImage = await iconCache.loadOrAwaitImage(forPath: path, hostKey: hostKey)
      }
    }
  }
}

/// Canonical M5-11 / M5-14 window thumbnail card geometry, typography & white blank placeholder rules.
public enum AppLibraryWindowCardSpec {
  public static let aspectRatio: CGFloat = 16.0 / 10.0
  public static let cornerRadius: CGFloat = 8
  public static let borderPixelWidth: CGFloat = 1
  public static let titleFontSize: CGFloat = 11
  public static let cardToTitleSpacing: CGFloat = 6
  /// Official #E8E8EA / #EBEBEB solid light text (`UIColor(white: 0.92, alpha: 1)`, zero opacity attenuation).
  public static let primaryTitleWhiteLevel: CGFloat = 0.92
  public static var primaryTitleUIColor: UIColor {
    UIColor(white: primaryTitleWhiteLevel, alpha: 1.0)
  }
  public static var primaryTitleColor: Color {
    Color(uiColor: primaryTitleUIColor)
  }
  /// Official white blank card (`#F2F2F2` @ `92%` opacity, `8pt` corner radius, `8pt` inset, top-left `16pt` App icon).
  public static let placeholderWhiteChannel: Double = 242.0 / 255.0
  public static let placeholderCardOpacity: Double = 0.92
  public static let placeholderDarkRed: Double = 26.0 / 255.0
  public static let placeholderDarkGreen: Double = 28.0 / 255.0
  public static let placeholderDarkBlue: Double = 34.0 / 255.0
  public static let placeholderDarkSheenOpacity: Double = 0.05
  public static let thumbnailFadeInDuration: Double = 0.18
  public static let placeholderCardCornerRadius: CGFloat = 8
  public static let placeholderTopLeadingIconSize: CGFloat = 16
  public static let placeholderTopLeadingIconCornerRadius: CGFloat = 4
  public static let placeholderTopLeadingInset: CGFloat = 8
  public static let showsRunningBadge: Bool = false
  public static let showsNoLivePreviewLabel: Bool = false
}

/// Right-edge vertical circular glass buttons shown when the App Library drawer is open in landscape (M5-11).
public enum LandscapeDrawerRailItem: String, Equatable, Sendable {
  case touchBarOps = "ops"
  case close = "close"
  case search = "search"
  case more = "more"
}

/// Launches an app/window from App Library with its card thumbnail & global screen rect for smooth expanding transition.
public struct WindowLaunchTransitionIntent: Identifiable {
  public let id: UUID
  public let appName: String
  public let appPath: String?
  public let windowID: UInt32?
  public let thumbnailImage: UIImage?
  public let sourceRectInWindow: CGRect?
  public let appIconImage: UIImage?

  public init(
    id: UUID = UUID(),
    appName: String,
    appPath: String?,
    windowID: UInt32?,
    thumbnailImage: UIImage?,
    sourceRectInWindow: CGRect?,
    appIconImage: UIImage? = nil
  ) {
    self.id = id
    self.appName = appName
    self.appPath = appPath
    self.windowID = windowID
    self.thumbnailImage = thumbnailImage
    self.sourceRectInWindow = sourceRectInWindow
    self.appIconImage = appIconImage
  }
}

/// Live SwiftUI view-tree structural snapshot bubbled via `PreferenceKey` from actually mounted subviews.
public struct AppLibraryRenderedSnapshot: Equatable, Sendable {
  public var renderedGroupHeaders: [String] = []
  public var renderedWindowTitles: [String] = []
  public var renderedBadgeTexts: [String] = []
  public var renderedPlaceholderTexts: [String] = []
  public var hasBottomSearchBar: Bool = false
  public var hasDockPaginationDots: Bool = false
  public var isShowingSkeleton: Bool = false
  public var isShowingSkeletonFailure: Bool = false
  public var renderedLandscapeRailItems: [LandscapeDrawerRailItem] = []

  public init(
    renderedGroupHeaders: [String] = [],
    renderedWindowTitles: [String] = [],
    renderedBadgeTexts: [String] = [],
    renderedPlaceholderTexts: [String] = [],
    hasBottomSearchBar: Bool = false,
    hasDockPaginationDots: Bool = false,
    isShowingSkeleton: Bool = false,
    isShowingSkeletonFailure: Bool = false,
    renderedLandscapeRailItems: [LandscapeDrawerRailItem] = []
  ) {
    self.renderedGroupHeaders = renderedGroupHeaders
    self.renderedWindowTitles = renderedWindowTitles
    self.renderedBadgeTexts = renderedBadgeTexts
    self.renderedPlaceholderTexts = renderedPlaceholderTexts
    self.hasBottomSearchBar = hasBottomSearchBar
    self.hasDockPaginationDots = hasDockPaginationDots
    self.isShowingSkeleton = isShowingSkeleton
    self.isShowingSkeletonFailure = isShowingSkeletonFailure
    self.renderedLandscapeRailItems = renderedLandscapeRailItems
  }

  mutating func merge(_ other: AppLibraryRenderedSnapshot) {
    renderedGroupHeaders.append(contentsOf: other.renderedGroupHeaders)
    renderedWindowTitles.append(contentsOf: other.renderedWindowTitles)
    renderedBadgeTexts.append(contentsOf: other.renderedBadgeTexts)
    renderedPlaceholderTexts.append(contentsOf: other.renderedPlaceholderTexts)
    hasBottomSearchBar = hasBottomSearchBar || other.hasBottomSearchBar
    hasDockPaginationDots = hasDockPaginationDots || other.hasDockPaginationDots
    isShowingSkeleton = isShowingSkeleton || other.isShowingSkeleton
    isShowingSkeletonFailure = isShowingSkeletonFailure || other.isShowingSkeletonFailure
    if !other.renderedLandscapeRailItems.isEmpty {
      renderedLandscapeRailItems = other.renderedLandscapeRailItems
    }
  }
}

private struct AppLibraryRenderedSnapshotKey: PreferenceKey {
  static let defaultValue = AppLibraryRenderedSnapshot()
  static func reduce(value: inout AppLibraryRenderedSnapshot, nextValue: () -> AppLibraryRenderedSnapshot) {
    value.merge(nextValue())
  }
}

/// Axis along which the unified App Library drawer anchors, slides, gestures, masks corners, and transforms the session backdrop.
public enum DrawerAxis: String, Equatable, Sendable {
  case bottom
  case trailing

  public static let springResponse: CGFloat = 0.34
  public static let springDampingFraction: CGFloat = 0.98
  public static let swiftUISpring = Animation.smooth(duration: 0.32, extraBounce: 0)

  /// Continuous scroll/sheet projection deceleration rate calibrated for multi-stop drawers (`~0.20s` coast).
  public static let projectionDecelerationRate: CGFloat = 0.995

  /// Unified dismiss thresholds retained for backward-compatible tests (`> 30%` drag progress or `> 800 pt/s` flick).
  public static let dismissProgressThreshold: CGFloat = 0.30
  public static let dismissVelocityThresholdPtPerSec: CGFloat = 800.0

  /// Continuous velocity projection (`x + (v / 1000) * d / (1 - d)`).
  public static func projectedOffset(
    current: CGFloat,
    velocity: CGFloat,
    decelerationRate: CGFloat = projectionDecelerationRate
  ) -> CGFloat {
    let d = min(max(decelerationRate, 0.5), 0.999)
    return current + (velocity / 1000.0) * d / (1.0 - d)
  }

  /// Progressive Apple rubber-band curve (`(1 - 1 / (|x| * 0.55 / d + 1)) * d`), preserving offset sign.
  public static func rubberBand(
    offset: CGFloat,
    dimension: CGFloat,
    coefficient: CGFloat = 0.55
  ) -> CGFloat {
    let d = max(1.0, dimension)
    let x = abs(offset)
    let banded = (1.0 - 1.0 / (x * coefficient / d + 1.0)) * d
    return offset < 0 ? -banded : banded
  }

  /// Normalized unit velocity (`pt/s / remainingDistance`, clamped to `[-clampLimit, clampLimit]`) for `UISpringTimingParameters`.
  public static func normalizedSpringVelocity(
    velocityAlongAxis: CGFloat,
    current: CGFloat,
    target: CGFloat,
    clampLimit: CGFloat = 18.0
  ) -> CGFloat {
    let delta = target - current
    guard abs(delta) >= 1.0 else { return 0 }
    return min(max(velocityAlongAxis / delta, -clampLimit), clampLimit)
  }

  /// Trailing-axis right glass rail geometry sitting directly on the drawer's pure-black trailing zone
  /// (`46pt` circular buttons, `16pt` vertical gap, `16pt` content-to-rail gap, `16pt` screen trailing margin = `78pt` strip;
  /// expands cleanly left of the Dynamic Island when `trailingCutoutInset > 0`).
  public static let trailingRailButtonDiameter: CGFloat = 46
  public static let trailingRailButtonSpacing: CGFloat = 16
  public static let trailingPanelToRailGap: CGFloat = 16
  public static let trailingRailScreenMargin: CGFloat = 16
  public static let trailingRailCutoutGap: CGFloat = 4
  public static var trailingRailStripWidth: CGFloat {
    trailingPanelToRailGap + trailingRailButtonDiameter + trailingRailScreenMargin
  }
  public static let regularLandscapeWidthBreakpoint: CGFloat = 1000

  public static func trailingRailScreenMargin(forTrailingCutoutInset trailingCutoutInset: CGFloat) -> CGFloat {
    let clamped = max(0, trailingCutoutInset)
    guard clamped > 0 else { return trailingRailScreenMargin }
    return max(trailingRailScreenMargin, clamped + trailingRailCutoutGap)
  }

  public static func trailingRailStripWidth(forTrailingCutoutInset trailingCutoutInset: CGFloat) -> CGFloat {
    trailingPanelToRailGap + trailingRailButtonDiameter + trailingRailScreenMargin(forTrailingCutoutInset: trailingCutoutInset)
  }

  /// Resolves `.trailing` in landscape when `traitCollection.horizontalSizeClass == .regular` (iPad / Plus / Max)
  /// or `traitCollection.verticalSizeClass == .compact` (full-screen iPhone landscape such as iPhone 17 `874×402`),
  /// while keeping portrait and compact-width regular-height iPad Split View windows on `.bottom`.
  public static func resolve(
    containerSize: CGSize,
    traitCollection: UITraitCollection? = nil
  ) -> DrawerAxis {
    let isLandscape = containerSize.width > containerSize.height
    guard isLandscape else { return .bottom }
    guard let traits = traitCollection else { return .trailing }
    if traits.horizontalSizeClass == .regular || traits.verticalSizeClass == .compact {
      return .trailing
    }
    if traits.horizontalSizeClass == .unspecified && traits.verticalSizeClass == .unspecified {
      return .trailing
    }
    return .bottom
  }

  /// `.bottom` supports `0.45` peek + `.large`; `.trailing` has no middle detent (binary open / closed).
  public var supportsPeekDetent: Bool {
    switch self {
    case .bottom: true
    case .trailing: false
    }
  }

  /// Axis-derived panel corner mask: `.bottom` rounds ONLY top two corners; `.trailing` rounds ONLY leading (left) two corners.
  public var maskedCorners: CACornerMask {
    switch self {
    case .bottom:
      [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    case .trailing:
      [.layerMinXMinYCorner, .layerMinXMaxYCorner]
    }
  }

  public var uiRectCorners: UIRectCorner {
    switch self {
    case .bottom:
      [.topLeft, .topRight]
    case .trailing:
      [.topLeft, .bottomLeft]
    }
  }

  /// Narrow left strip of the underlying Mac session left visible when the trailing drawer is open:
  /// - iPhone landscape (`< 1000pt`, e.g. `874pt`): `~13.1%` (`115pt`, showing all three macOS traffic lights),
  ///   or `~11.0%` (`96pt`) when Dynamic Island is on the trailing edge (`trailingCutoutInset > 0`) so all 3 columns stay spacious.
  /// - iPad landscape (`>= 1000pt`, e.g. `1210pt`): thin `~3.2%` (`>= 36pt`) edge peek.
  public static func trailingLeftPeekWidth(
    screenWidth: CGFloat,
    trailingCutoutInset: CGFloat = 0
  ) -> CGFloat {
    guard screenWidth > 160 else { return 0 }
    if screenWidth < regularLandscapeWidthBreakpoint {
      if trailingCutoutInset > 0 {
        return min(96, max(84, floor(screenWidth * 0.11)))
      }
      return min(115, max(95, floor(screenWidth * 0.132)))
    }
    return max(36, floor(screenWidth * 0.032))
  }

  /// Full-bleed trailing drawer width extending seamlessly from the left peek boundary all the way to `screenWidth`
  /// (`maxX == containerBounds.width`, zero right-edge gap behind the circular button rail).
  public static func trailingPanelWidth(
    screenWidth: CGFloat,
    trailingCutoutInset: CGFloat = 0
  ) -> CGFloat {
    guard screenWidth > 160 else { return max(120, screenWidth) }
    return screenWidth - trailingLeftPeekWidth(screenWidth: screenWidth, trailingCutoutInset: trailingCutoutInset)
  }

  /// Resting assembly frame inside `containerBounds` at `translation == .zero` (fully open).
  public func restingAssemblyFrame(
    in containerBounds: CGRect,
    topSafeArea: CGFloat = 54,
    trailingCutoutInset: CGFloat = 0
  ) -> CGRect {
    let W = max(1, containerBounds.width)
    let H = max(1, containerBounds.height)
    switch self {
    case .bottom:
      _ = topSafeArea
      return CGRect(x: 0, y: 0, width: W, height: H)
    case .trailing:
      let assemblyW = min(W, Self.trailingPanelWidth(screenWidth: W, trailingCutoutInset: trailingCutoutInset))
      return CGRect(x: W - assemblyW, y: 0, width: assemblyW, height: H)
    }
  }

  /// Axis-projected slide translation (`bottom -> translationY`, `trailing -> translationX`) for `openProgress` in `[0, 1]`.
  public func translation(forOpenProgress rawProgress: CGFloat, travelDistance: CGFloat) -> CGPoint {
    let p = min(max(rawProgress, 0), 1)
    let delta = (1.0 - p) * max(1, travelDistance)
    switch self {
    case .bottom:
      return CGPoint(x: 0, y: delta)
    case .trailing:
      return CGPoint(x: delta, y: 0)
    }
  }

  /// Axis-derived search bar slide offset (`bottom` enters from below `+Y`; `trailing` enters from right `+X`).
  public func searchSlideOffset(revealProgress rawProgress: CGFloat, travelDistance: CGFloat) -> CGSize {
    let p = min(max(rawProgress, 0), 1)
    let delta = (1.0 - p) * max(0, travelDistance)
    switch self {
    case .bottom:
      return CGSize(width: 0, height: delta)
    case .trailing:
      return CGSize(width: delta, height: 0)
    }
  }

  /// Unified dismiss threshold check shared across `.bottom` and `.trailing` (`> 30%` travel or `> 800 pt/s`).
  public static func shouldDismissOnDragEnd(
    dismissFraction: CGFloat,
    velocityAlongDismissAxis: CGFloat
  ) -> Bool {
    if velocityAlongDismissAxis < -450 && dismissFraction <= dismissProgressThreshold {
      return false
    }
    return dismissFraction > dismissProgressThreshold || velocityAlongDismissAxis > dismissVelocityThresholdPtPerSec
  }

  /// Axis-derived session backdrop transform metrics (`bottom`: top-pinned `1 -> 0.94 -> 0.88` + dim;
  /// `trailing`: `scale 1 -> 0.94` + `-8pt` leftward shift + `0.18` darken).
  public func backdropTransformMetrics(progress rawProgress: CGFloat) -> (
    scale: CGFloat,
    translateX: CGFloat,
    topPinnedVerticalScale: Bool,
    cornerRadius: CGFloat,
    dimOpacity: CGFloat
  ) {
    let p = min(max(rawProgress, 0), 1)
    switch self {
    case .bottom:
      let m = DockSheetDetentController.interpolatedBackdropMetrics(sheetFraction: p)
      return (
        scale: m.scale,
        translateX: 0,
        topPinnedVerticalScale: true,
        cornerRadius: m.cornerRadius,
        dimOpacity: m.dimOpacity
      )
    case .trailing:
      return (
        scale: 1.0 - 0.06 * p,
        translateX: -8.0 * p,
        topPinnedVerticalScale: false,
        cornerRadius: 18.0 * p,
        dimOpacity: 0.18 * p
      )
    }
  }

  @MainActor
  public static func makeSpringTimingParameters(
    response: CGFloat = springResponse,
    dampingFraction: CGFloat = springDampingFraction,
    initialVelocity: CGVector = .zero
  ) -> UISpringTimingParameters {
    let omega = (2.0 * CGFloat.pi) / max(0.08, response)
    let stiffness = omega * omega
    let damping = 2.0 * dampingFraction * omega
    return UISpringTimingParameters(mass: 1.0, stiffness: stiffness, damping: damping, initialVelocity: initialVelocity)
  }
}

/// Shape rounding ONLY the corners specified by `DrawerAxis` (`.bottom`: top two corners; `.trailing`: leading two corners).
public struct AxisRoundedCornersShape: Shape {
  public let axis: DrawerAxis
  public let cornerRadius: CGFloat

  public init(axis: DrawerAxis, cornerRadius: CGFloat) {
    self.axis = axis
    self.cornerRadius = cornerRadius
  }

  public func path(in rect: CGRect) -> Path {
    let bezier = UIBezierPath(
      roundedRect: rect,
      byRoundingCorners: axis.uiRectCorners,
      cornerRadii: CGSize(width: cornerRadius, height: cornerRadius)
    )
    return Path(bezier.cgPath)
  }
}

/// Distinguishes initial Home -> Mac full-screen edge-to-edge pure-black launcher entry
/// from subsequent in-session manual drawer pulls (`.bottom` 0.45/.large peek + `.trailing` left-peek).
public enum LauncherPresentationMode: String, Equatable, Sendable {
  case fullScreenEntry
  case sessionDrawer
}

/// Pure geometry and surface policy resolved from `LauncherPresentationMode` + `DrawerAxis`.
public struct LauncherPresentationGeometryPolicy: Equatable, Sendable {
  public let mode: LauncherPresentationMode
  public let axis: DrawerAxis
  public let isPureBlackFullBleed: Bool
  public let containerCornerRadius: CGFloat
  public let showsContainerBorder: Bool
  public let supportsPeekDetent: Bool
  public let showsGrabber: Bool
  public let trailingLeftPeekWidth: CGFloat

  public static func resolve(
    mode: LauncherPresentationMode,
    axis: DrawerAxis,
    screenWidth: CGFloat,
    trailingCutoutInset: CGFloat = 0
  ) -> LauncherPresentationGeometryPolicy {
    switch mode {
    case .fullScreenEntry:
      return LauncherPresentationGeometryPolicy(
        mode: .fullScreenEntry,
        axis: axis,
        isPureBlackFullBleed: true,
        containerCornerRadius: 0,
        showsContainerBorder: false,
        supportsPeekDetent: false,
        showsGrabber: false,
        trailingLeftPeekWidth: 0
      )
    case .sessionDrawer:
      return LauncherPresentationGeometryPolicy(
        mode: .sessionDrawer,
        axis: axis,
        isPureBlackFullBleed: false,
        containerCornerRadius: axis == .trailing ? 24 : AppLibrarySheetView.cardCornerRadius,
        showsContainerBorder: axis == .bottom,
        supportsPeekDetent: axis.supportsPeekDetent,
        showsGrabber: axis == .bottom,
        trailingLeftPeekWidth: axis == .trailing
          ? DrawerAxis.trailingLeftPeekWidth(screenWidth: screenWidth, trailingCutoutInset: trailingCutoutInset)
          : 0
      )
    }
  }
}

/// Observable bridge passing live presentation metrics from `DrawerPresentationController` into `AppLibrarySheetView`.
@MainActor
public final class DrawerPresentationMetricsBridge {
  public var onBottomMetrics: ((CGFloat, CGFloat, CGFloat, DockSheetDetentStage, Bool) -> Void)?
  public init() {}
}

/// Continuous chrome interpolation spec for the `.bottom` session drawer transitioning between
/// `.peek` (`fraction == 0.45`, `progress == 0`: rounded 28pt glass card, `0.16` white border, flush grabber)
/// and full-screen `.large` (`fraction == 1.0`, `progress == 1`: 0pt corners, pure `#000000` black, zero border, safe-area top grabber).
public enum DrawerBottomFullScreenChromeSpec {
  public static let grabberHeight: CGFloat = 20
  public static let peekHorizontalInset: CGFloat = 8

  public static func progress(forSheetFraction fraction: CGFloat) -> CGFloat {
    let low = DockSheetDetentStage.peekFraction
    let span = max(0.01, 1.0 - low)
    if fraction <= low { return 0 }
    if fraction >= 0.996 { return 1 }
    let raw = (fraction - low) / span
    return min(max(raw, 0), 1)
  }

  public static func horizontalInset(forProgress rawProgress: CGFloat) -> CGFloat {
    let p = min(max(rawProgress, 0), 1)
    if p >= 0.992 { return 0 }
    return peekHorizontalInset * (1.0 - p)
  }

  public static func cornerRadius(forProgress rawProgress: CGFloat) -> CGFloat {
    let p = min(max(rawProgress, 0), 1)
    if p >= 0.992 { return 0 }
    return AppLibrarySheetView.cardCornerRadius * (1.0 - p)
  }

  public static func borderOpacity(forProgress rawProgress: CGFloat) -> CGFloat {
    let p = min(max(rawProgress, 0), 1)
    return 0.16 * max(0, 1.0 - p * 1.15)
  }

  public static func glassBlurAlpha(forProgress rawProgress: CGFloat) -> CGFloat {
    let p = min(max(rawProgress, 0), 1)
    return max(0, 1.0 - p * 1.25)
  }

  public static func darkTintColor(forProgress rawProgress: CGFloat) -> UIColor {
    let p = min(max(rawProgress, 0), 1)
    let white = 0.04 * (1.0 - p)
    let alpha = 0.72 + 0.28 * p
    return UIColor(white: white, alpha: alpha)
  }

  public static func topSafeSpacerHeight(forProgress rawProgress: CGFloat, resolvedTopSafe: CGFloat) -> CGFloat {
    let p = min(max(rawProgress, 0), 1)
    let maxSpacer = max(resolvedTopSafe - 6, 14)
    return maxSpacer * p
  }
}

/// True dark `#0B0B0C` UIKit blur + dark overlay panel (`UIVisualEffectView(.systemChromeMaterialDark)` + `UIColor(white: 0.04, alpha: 0.72)`),
/// enforcing `overrideUserInterfaceStyle = .dark` and rounding ONLY the axis-facing corners (or pure edge-to-edge `#000000` in `.fullScreenEntry`).
@MainActor
public final class NearBlackDrawerGlassUIView: UIView {
  public let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
  public let darkTintOverlay = UIView()

  public init(axis: DrawerAxis, cornerRadius: CGFloat) {
    super.init(frame: .zero)
    overrideUserInterfaceStyle = .dark
    isUserInteractionEnabled = false
    clipsToBounds = true
    backgroundColor = .clear

    blurView.overrideUserInterfaceStyle = .dark
    blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(blurView)

    darkTintOverlay.backgroundColor = UIColor(white: 0.04, alpha: 0.72)
    darkTintOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(darkTintOverlay)

    applyCornerConfiguration(axis: axis, cornerRadius: cornerRadius)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    blurView.frame = bounds
    darkTintOverlay.frame = bounds
  }

  public func applyCornerConfiguration(axis: DrawerAxis, cornerRadius: CGFloat) {
    layer.cornerCurve = .continuous
    layer.cornerRadius = cornerRadius
    layer.maskedCorners = axis.maskedCorners
    switch axis {
    case .trailing:
      // Pure ultra-deep black `#000000` (zero washed-out grey blur bleed from bright Mac windows underneath).
      blurView.alpha = 0
      blurView.isHidden = true
      darkTintOverlay.backgroundColor = UIColor.black
    case .bottom:
      blurView.alpha = 1.0
      blurView.isHidden = false
      darkTintOverlay.backgroundColor = UIColor(white: 0.04, alpha: 0.72)
    }
  }

  public func applyPresentationConfiguration(
    axis: DrawerAxis,
    cornerRadius: CGFloat,
    isFullScreenPureBlack: Bool
  ) {
    if isFullScreenPureBlack {
      layer.cornerCurve = .continuous
      layer.cornerRadius = 0
      layer.maskedCorners = []
      blurView.alpha = 0
      blurView.isHidden = true
      darkTintOverlay.backgroundColor = UIColor.black
    } else {
      applyCornerConfiguration(axis: axis, cornerRadius: cornerRadius)
    }
  }

  public func applyBottomProgressConfiguration(fullScreenProgress rawProgress: CGFloat) {
    let p = min(max(rawProgress, 0), 1)
    let radius = DrawerBottomFullScreenChromeSpec.cornerRadius(forProgress: p)
    let blurAlpha = DrawerBottomFullScreenChromeSpec.glassBlurAlpha(forProgress: p)
    layer.cornerCurve = .continuous
    layer.cornerRadius = radius
    layer.maskedCorners = DrawerAxis.bottom.maskedCorners
    blurView.alpha = blurAlpha
    blurView.isHidden = blurAlpha <= 0.005
    darkTintOverlay.backgroundColor = DrawerBottomFullScreenChromeSpec.darkTintColor(forProgress: p)
  }
}

private struct NearBlackDrawerGlassRepresentable: UIViewRepresentable {
  let axis: DrawerAxis
  let cornerRadius: CGFloat
  var isFullScreenPureBlack: Bool = false
  var bottomFullScreenProgress: CGFloat? = nil

  func makeUIView(context: Context) -> NearBlackDrawerGlassUIView {
    let view = NearBlackDrawerGlassUIView(axis: axis, cornerRadius: cornerRadius)
    apply(to: view)
    return view
  }

  func updateUIView(_ uiView: NearBlackDrawerGlassUIView, context: Context) {
    apply(to: uiView)
  }

  private func apply(to view: NearBlackDrawerGlassUIView) {
    if isFullScreenPureBlack {
      view.applyPresentationConfiguration(
        axis: axis,
        cornerRadius: cornerRadius,
        isFullScreenPureBlack: true
      )
    } else if axis == .bottom, let bottomFullScreenProgress {
      view.applyBottomProgressConfiguration(fullScreenProgress: bottomFullScreenProgress)
    } else {
      view.applyPresentationConfiguration(
        axis: axis,
        cornerRadius: cornerRadius,
        isFullScreenPureBlack: false
      )
    }
  }
}

/// Pure axis-, width-tier-, and detent-dependent structural descriptor for official App Library alignment (M5-11 / M5-14).
public struct AppLibraryLayoutSpec: Equatable, Sendable {
  public static let regularLandscapeWidthBreakpoint: CGFloat = DrawerAxis.regularLandscapeWidthBreakpoint

  public static let portraitWindowGroupSpacing: CGFloat = 12
  public static let portraitWindowCardSpacing: CGFloat = 8
  public static let portraitWindowThumbHeight: CGFloat = 94

  public static let portraitDockPageSize: Int = 6
  public static let portraitDockContainerHeight: CGFloat = 77
  public static let portraitDockCornerRadius: CGFloat = 20
  public static let portraitDockHorizontalPadding: CGFloat = 14
  public static let portraitDockIconSpacing: CGFloat = 11
  public static let portraitDockBadgeClipAllowance: CGFloat = 5
  public static let portraitDockMaxIconSize: CGFloat = 56
  public static let showsDockPaginationDots: Bool = false

  public static let portraitAllAppsColumnCount: Int = 4
  public static let portraitAllAppsIconSize: CGFloat = 60
  public static let portraitAllAppsIconCornerRadius: CGFloat = 14
  public static let portraitAllAppsTitleFontSize: CGFloat = 11

  public static let landscapeHorizontalPadding: CGFloat = 20
  public static let landscapeCompactLeadingPadding: CGFloat = 16
  public static let landscapeWindowGridColumnCount: Int = 2
  public static let landscapeWindowCardWidth: CGFloat = 150
  public static let landscapeWindowCardHeight: CGFloat = 94
  public static let landscapeWindowGridSpacing: CGFloat = 8
  public static let landscapeCompactWindowGridSpacing: CGFloat = 10
  public static let landscapeCompactWindowAspectRatio: CGFloat = 1.10
  public static let landscapeCompactWindowCornerRadius: CGFloat = 10
  public static let landscapeColumnSpacing: CGFloat = 20
  public static let landscapeCompactColumnSpacing: CGFloat = 16
  public static let landscapeWindowsWeight: CGFloat = 0.40
  public static let landscapeDockWeight: CGFloat = 0.15
  public static let landscapeAllAppsWeight: CGFloat = 0.45
  public static let landscapeCompactWindowsWeight: CGFloat = 0.35
  public static let landscapeCompactDockWeight: CGFloat = 0.21
  public static let landscapeCompactAllAppsWeight: CGFloat = 0.44
  public static let landscapeDockColumnTargetWidth: CGFloat = 132
  public static let landscapeDockIconSize: CGFloat = 48
  public static let landscapeCompactDockIconSize: CGFloat = 52
  public static let landscapeDockIconCornerRadius: CGFloat = 10
  public static let landscapeCompactDockIconCornerRadius: CGFloat = 12
  public static let landscapeDockIconSpacing: CGFloat = 8
  public static let landscapeRegularAllAppsColumnCount: Int = 8
  public static let landscapeCompactAllAppsColumnCount: Int = 3
  public static let landscapeAllAppsIconSize: CGFloat = 44
  public static let landscapeCompactAllAppsIconSize: CGFloat = 54
  public static let landscapeAllAppsIconCornerRadius: CGFloat = 10
  public static let landscapeCompactAllAppsIconCornerRadius: CGFloat = 12.5
  public static let landscapeAllAppsTitleFontSize: CGFloat = 9.5
  public static let landscapeCompactAllAppsTitleFontSize: CGFloat = 11
  public static let landscapeAllAppsSpacing: CGFloat = 10
  public static let landscapeCompactAllAppsSpacing: CGFloat = 12
  public static let landscapeSectionHeaderFontSize: CGFloat = 12.5

  // iPad-only compact 3-column landscape density constants (`UIDevice.current.userInterfaceIdiom == .pad`)
  public static let padLandscapeDockColumns: Int = 2
  public static let padLandscapeDockIconSize: CGFloat = 56
  public static let padLandscapeDockIconCornerRadius: CGFloat = 13
  public static let padLandscapeDockHorizontalSpacing: CGFloat = 12
  public static let padLandscapeDockVerticalSpacing: CGFloat = 10
  public static let padLandscapeDockHorizontalPadding: CGFloat = 16
  public static let padLandscapeDockCapsuleCornerRadius: CGFloat = 22
  public static var padLandscapeDockColumnWidth: CGFloat {
    padLandscapeDockHorizontalPadding * 2
      + padLandscapeDockIconSize * CGFloat(padLandscapeDockColumns)
      + padLandscapeDockHorizontalSpacing * CGFloat(padLandscapeDockColumns - 1)
  }
  public static let padLandscapeWindowsShare: CGFloat = 0.47
  public static let padLandscapeAllAppsShare: CGFloat = 0.53
  public static let padLandscapeWindowGridSpacing: CGFloat = 10
  public static let padLandscapeWindowRowSpacing: CGFloat = 12
  public static let padLandscapeThreeColumnWindowsMinWidth: CGFloat = 560
  public static let padLandscapeAllAppsIconSize: CGFloat = 56
  public static let padLandscapeAllAppsIconCornerRadius: CGFloat = 13
  public static let padLandscapeAllAppsTitleFontSize: CGFloat = 11
  public static let padLandscapeAllAppsColumnSpacing: CGFloat = 12
  public static let padLandscapeAllAppsRowSpacing: CGFloat = 14
  public static let padLandscapeAllAppsMinCellWidth: CGFloat = 72
  public static let padLandscapeAllAppsMaxCellWidth: CGFloat = 86

  // iPad-only portrait density constants
  public static let padPortraitDockMinWidthForMultiIcon: CGFloat = 520
  public static let padPortraitDockMinSpacing: CGFloat = 12
  public static let padPortraitAllAppsMinWidthForAdaptiveColumns: CGFloat = 460
  public static let padPortraitAllAppsSpacing: CGFloat = 14
  public static let padPortraitAllAppsMinStride: CGFloat = 102
  public static let padPortraitAllAppsMaxColumns: Int = 9
  public static let padPortraitAllAppsMaxCellWidth: CGFloat = 104

  public static let searchChromeSpring = Animation.smooth(duration: 0.30, extraBounce: 0)
  public static let searchChromeBarHeight: CGFloat = 54
  public static let searchChromeOpacityRampSpan: CGFloat = 0.30
  public static let searchChromeLargeRestingFraction: CGFloat = 0.85

  public let axis: DrawerAxis
  public var isLandscape: Bool { axis == .trailing }
  public let isCompactLandscapeWidth: Bool
  public let isCompactTrailingSingleColumn: Bool
  public let stage: DockSheetDetentStage
  public let showsWindowGroupHeaders: Bool
  public let showsWindowRunningBadge: Bool
  public let showsNoLivePreviewLabel: Bool
  public let showsBottomSearchBar: Bool
  public let showsDockPaginationDots: Bool
  public let allAppsColumns: Int
  public let landscapeWindowsColumnWidth: CGFloat
  public let landscapeDockColumnWidth: CGFloat
  public let landscapeAllAppsColumnWidth: CGFloat
  public let landscapeColumnSpacingResolved: CGFloat
  public let landscapeLeadingPaddingResolved: CGFloat
  public let landscapeWindowAspectRatio: CGFloat
  public let landscapeWindowCornerRadius: CGFloat
  public let landscapeWindowGridGap: CGFloat
  public let landscapeDockTargetIconSize: CGFloat
  public let landscapeDockResolvedIconCornerRadius: CGFloat
  public let landscapeDockCapsuleCornerRadius: CGFloat
  public let landscapeAllAppsTargetIconSize: CGFloat
  public let landscapeAllAppsResolvedIconCornerRadius: CGFloat
  public let landscapeAllAppsResolvedTitleFontSize: CGFloat
  public let landscapeAllAppsResolvedSpacing: CGFloat
  public let landscapeDockGridColumns: Int
  public let landscapeRailItems: [LandscapeDrawerRailItem]
  public let isPadLayout: Bool
  public let landscapeWindowGridColumns: Int
  public let landscapeDockHorizontalSpacing: CGFloat
  public let landscapeDockVerticalSpacing: CGFloat
  public let landscapeDockHorizontalPadding: CGFloat
  public let landscapeAllAppsCellWidth: CGFloat
  public let landscapeAllAppsRowSpacing: CGFloat
  public let portraitDockIconCount: Int
  public let portraitAllAppsCellWidth: CGFloat

  /// Computes `[0, 1]` follow-finger progress `(currentHeight - peek) / (large - peek)`:
  /// `0.0` at `peek / 0.45`, `0.5` halfway between `peek` and `large`, and `1.0` at resting `.large` (`>= 0.915`).
  public static func searchChromeProgress(forSheetFraction fraction: CGFloat) -> CGFloat {
    let low = DockSheetDetentStage.peekFraction
    let high = searchChromeLargeRestingFraction
    if fraction <= low { return 0 }
    if fraction >= high { return 1 }
    return (fraction - low) / (high - low)
  }

  /// Downward translation hiding the search bar completely below the drawer's bottom edge at `progress == 0`
  /// (`translationY = (1 - progress) * (barHeight + bottomSafeArea)`), emerging halfway at `progress == 0.5`, and `0pt` at `.large`.
  public static func searchChromeTranslationY(
    forProgress rawProgress: CGFloat,
    barHeight: CGFloat = searchChromeBarHeight,
    bottomSafeArea: CGFloat
  ) -> CGFloat {
    let totalTravel = max(barHeight, barHeight + max(0, bottomSafeArea))
    return DrawerAxis.bottom.searchSlideOffset(revealProgress: rawProgress, travelDistance: totalTravel).height
  }

  /// Ramps opacity `0 -> 1` strictly within the first `30%` of upward travel (`progress` in `0.0 ... 0.30`),
  /// staying `1.0` solid from `30% .. 100%` so the bar never hovers semi-transparently mid-way.
  public static func searchChromeOpacity(forProgress rawProgress: CGFloat) -> CGFloat {
    let clamped = min(max(rawProgress, 0), 1)
    guard searchChromeOpacityRampSpan > 0 else { return clamped > 0 ? 1 : 0 }
    return min(1.0, clamped / searchChromeOpacityRampSpan)
  }

  /// Inner horizontal viewport width inside the portrait Dock container (`containerWidth - 14pt * 2`).
  public static func portraitDockInnerViewportWidth(containerWidth: CGFloat) -> CGFloat {
    max(180, containerWidth - portraitDockHorizontalPadding * 2)
  }

  /// Computes portrait Dock icon frame size fitting exact 6 icons inside `containerWidth` with `14pt` side padding and `11pt` spacing,
  /// capped at `56pt` and never rounding upward past exact 6-icon fit so a 7th icon never peeks in on the right edge.
  public static func portraitDockIconSize(containerWidth: CGFloat) -> CGFloat {
    let innerViewport = portraitDockInnerViewportWidth(containerWidth: containerWidth)
    let availableForIcons = innerViewport - portraitDockIconSpacing * CGFloat(portraitDockPageSize - 1)
    let raw = availableForIcons / CGFloat(portraitDockPageSize)
    return min(portraitDockMaxIconSize, max(24, raw))
  }

  /// Resolves inter-icon spacing so 6 icons span `portraitDockInnerViewportWidth(containerWidth:)` cleanly (`11pt` on iPhone portrait,
  /// expanding proportionally only if `containerWidth` hits the `56pt` max icon size cap) to keep the 7th icon strictly outside the viewport.
  public static func portraitDockResolvedSpacing(containerWidth: CGFloat) -> CGFloat {
    let innerViewport = portraitDockInnerViewportWidth(containerWidth: containerWidth)
    let iconSize = portraitDockIconSize(containerWidth: containerWidth)
    let exactGap = (innerViewport - iconSize * CGFloat(portraitDockPageSize)) / CGFloat(portraitDockPageSize - 1)
    return max(portraitDockIconSpacing, exactGap)
  }

  /// Resolves portrait Dock visible page icon count (6 on iPhone/Slide Over; adaptive compact fit on wider iPad portrait).
  public static func portraitDockResolvedPageSize(containerWidth: CGFloat, isPad: Bool) -> Int {
    guard isPad, containerWidth >= padPortraitDockMinWidthForMultiIcon else {
      return portraitDockPageSize
    }
    let innerViewport = portraitDockInnerViewportWidth(containerWidth: containerWidth)
    let stride = portraitDockMaxIconSize + padPortraitDockMinSpacing
    return max(portraitDockPageSize, Int(floor((innerViewport + padPortraitDockMinSpacing) / stride)))
  }

  /// Resolves inter-icon spacing for portrait Dock, keeping icons compact on wide iPad portrait widths while preserving iPhone geometry.
  public static func portraitDockResolvedSpacing(containerWidth: CGFloat, isPad: Bool) -> CGFloat {
    guard isPad, containerWidth >= padPortraitDockMinWidthForMultiIcon else {
      return portraitDockResolvedSpacing(containerWidth: containerWidth)
    }
    let innerViewport = portraitDockInnerViewportWidth(containerWidth: containerWidth)
    let pageSize = portraitDockResolvedPageSize(containerWidth: containerWidth, isPad: true)
    let iconSize = portraitDockIconSize(containerWidth: containerWidth)
    let exactGap = (innerViewport - iconSize * CGFloat(pageSize)) / CGFloat(max(1, pageSize - 1))
    return max(padPortraitDockMinSpacing, exactGap)
  }

  /// Computes compact adaptive column count and fixed cell width for iPad landscape All Apps grid.
  public static func padLandscapeAllAppsGridMetrics(availableWidth: CGFloat) -> (columns: Int, cellWidth: CGFloat) {
    let spacing = padLandscapeAllAppsColumnSpacing
    let minStride = padLandscapeAllAppsMinCellWidth + spacing
    let fittedCols = Int(floor((availableWidth + spacing) / minStride))
    let cols = max(4, min(8, fittedCols))
    let rawCellWidth = floor((availableWidth - spacing * CGFloat(cols - 1)) / CGFloat(cols))
    let cellWidth = min(padLandscapeAllAppsMaxCellWidth, max(padLandscapeAllAppsIconSize + 8, rawCellWidth))
    return (cols, cellWidth)
  }

  public static func resolve(
    isLandscape: Bool,
    availableContentWidth: CGFloat,
    hasActiveTouchBar: Bool,
    stage: DockSheetDetentStage = .large,
    screenWidth: CGFloat? = nil,
    isPad: Bool = false
  ) -> AppLibraryLayoutSpec {
    let inferredScreenWidth = screenWidth
      ?? (isLandscape ? availableContentWidth + landscapeHorizontalPadding * 2 + 88 : availableContentWidth + 32)
    return resolve(
      axis: isLandscape ? .trailing : .bottom,
      availableContentWidth: availableContentWidth,
      hasActiveTouchBar: hasActiveTouchBar,
      stage: stage,
      screenWidth: inferredScreenWidth,
      isPad: isPad
    )
  }

  public static func resolve(
    axis: DrawerAxis,
    availableContentWidth: CGFloat,
    hasActiveTouchBar: Bool,
    stage: DockSheetDetentStage = .large,
    screenWidth: CGFloat = 1210,
    isPad: Bool = false
  ) -> AppLibraryLayoutSpec {
    if axis == .bottom {
      let isLargeStage = (stage == .large)
      let dockCount = isPad
        ? portraitDockResolvedPageSize(containerWidth: availableContentWidth, isPad: true)
        : portraitDockPageSize
      let resolvedPortraitAllAppsColumns: Int
      let resolvedPortraitAllAppsCellWidth: CGFloat
      if isPad, availableContentWidth >= padPortraitAllAppsMinWidthForAdaptiveColumns {
        let fitted = Int(floor((availableContentWidth + padPortraitAllAppsSpacing) / padPortraitAllAppsMinStride))
        let cols = max(portraitAllAppsColumnCount, min(padPortraitAllAppsMaxColumns, fitted))
        let rawCell = floor((availableContentWidth - padPortraitAllAppsSpacing * CGFloat(cols - 1)) / CGFloat(cols))
        resolvedPortraitAllAppsColumns = cols
        resolvedPortraitAllAppsCellWidth = min(padPortraitAllAppsMaxCellWidth, max(portraitAllAppsIconSize + 12, rawCell))
      } else {
        resolvedPortraitAllAppsColumns = portraitAllAppsColumnCount
        resolvedPortraitAllAppsCellWidth = 0
      }

      return AppLibraryLayoutSpec(
        axis: .bottom,
        isCompactLandscapeWidth: false,
        isCompactTrailingSingleColumn: false,
        stage: stage,
        showsWindowGroupHeaders: true,
        showsWindowRunningBadge: AppLibraryWindowCardSpec.showsRunningBadge,
        showsNoLivePreviewLabel: AppLibraryWindowCardSpec.showsNoLivePreviewLabel,
        showsBottomSearchBar: isLargeStage,
        showsDockPaginationDots: Self.showsDockPaginationDots,
        allAppsColumns: resolvedPortraitAllAppsColumns,
        landscapeWindowsColumnWidth: 0,
        landscapeDockColumnWidth: 0,
        landscapeAllAppsColumnWidth: 0,
        landscapeColumnSpacingResolved: 0,
        landscapeLeadingPaddingResolved: 16,
        landscapeWindowAspectRatio: AppLibraryWindowCardSpec.aspectRatio,
        landscapeWindowCornerRadius: AppLibraryWindowCardSpec.cornerRadius,
        landscapeWindowGridGap: portraitWindowCardSpacing,
        landscapeDockTargetIconSize: portraitDockMaxIconSize,
        landscapeDockResolvedIconCornerRadius: 12,
        landscapeDockCapsuleCornerRadius: portraitDockCornerRadius,
        landscapeAllAppsTargetIconSize: portraitAllAppsIconSize,
        landscapeAllAppsResolvedIconCornerRadius: portraitAllAppsIconCornerRadius,
        landscapeAllAppsResolvedTitleFontSize: portraitAllAppsTitleFontSize,
        landscapeAllAppsResolvedSpacing: 14,
        landscapeDockGridColumns: 1,
        landscapeRailItems: [],
        isPadLayout: isPad,
        landscapeWindowGridColumns: 2,
        landscapeDockHorizontalSpacing: landscapeDockIconSpacing,
        landscapeDockVerticalSpacing: 12,
        landscapeDockHorizontalPadding: 14,
        landscapeAllAppsCellWidth: 0,
        landscapeAllAppsRowSpacing: 13,
        portraitDockIconCount: dockCount,
        portraitAllAppsCellWidth: resolvedPortraitAllAppsCellWidth
      )
    }

    // Official landscape App Library right rail strictly shows the 3 circular buttons (`×`, `🔍`, `•••`) — NEVER `操作`.
    _ = hasActiveTouchBar
    let rail: [LandscapeDrawerRailItem] = [.close, .search, .more]

    // Unified 3-column horizontal layout across ALL landscape devices (both iPhone `< 1000pt` and iPad `>= 1000pt`):
    // - iPhone landscape (`< 1000pt`, e.g. `874×402pt`): 35% / 21% / 44%, 2-col near-square (`1.1:1`) Windows | 2-col Dock (`52pt` icons) | 3-col All Apps (`54pt` icons).
    // - iPad landscape (`>= 1000pt`, e.g. `1210×834pt`): compact fixed-width 2-col Dock (`156pt`, `56pt` icons, `12pt` gap) + 47%/53% Windows & All Apps split.
    let isCompact = screenWidth < regularLandscapeWidthBreakpoint
    if isCompact {
      let colSpacing = landscapeCompactColumnSpacing
      let netColumnsWidth = max(360, availableContentWidth - colSpacing * 2)
      let weightSum = landscapeCompactWindowsWeight + landscapeCompactDockWeight + landscapeCompactAllAppsWeight
      let windowsW = floor(netColumnsWidth * (landscapeCompactWindowsWeight / weightSum))
      let dockW = floor(netColumnsWidth * (landscapeCompactDockWeight / weightSum))
      let allAppsW = max(140, netColumnsWidth - windowsW - dockW)

      return AppLibraryLayoutSpec(
        axis: .trailing,
        isCompactLandscapeWidth: true,
        isCompactTrailingSingleColumn: false,
        stage: .large,
        showsWindowGroupHeaders: false,
        showsWindowRunningBadge: AppLibraryWindowCardSpec.showsRunningBadge,
        showsNoLivePreviewLabel: AppLibraryWindowCardSpec.showsNoLivePreviewLabel,
        showsBottomSearchBar: false,
        showsDockPaginationDots: Self.showsDockPaginationDots,
        allAppsColumns: landscapeCompactAllAppsColumnCount,
        landscapeWindowsColumnWidth: windowsW,
        landscapeDockColumnWidth: dockW,
        landscapeAllAppsColumnWidth: allAppsW,
        landscapeColumnSpacingResolved: colSpacing,
        landscapeLeadingPaddingResolved: landscapeCompactLeadingPadding,
        landscapeWindowAspectRatio: landscapeCompactWindowAspectRatio,
        landscapeWindowCornerRadius: landscapeCompactWindowCornerRadius,
        landscapeWindowGridGap: landscapeCompactWindowGridSpacing,
        landscapeDockTargetIconSize: landscapeCompactDockIconSize,
        landscapeDockResolvedIconCornerRadius: landscapeCompactDockIconCornerRadius,
        landscapeDockCapsuleCornerRadius: 20,
        landscapeAllAppsTargetIconSize: landscapeCompactAllAppsIconSize,
        landscapeAllAppsResolvedIconCornerRadius: landscapeCompactAllAppsIconCornerRadius,
        landscapeAllAppsResolvedTitleFontSize: landscapeCompactAllAppsTitleFontSize,
        landscapeAllAppsResolvedSpacing: landscapeCompactAllAppsSpacing,
        landscapeDockGridColumns: 2,
        landscapeRailItems: rail,
        isPadLayout: false,
        landscapeWindowGridColumns: 2,
        landscapeDockHorizontalSpacing: landscapeDockIconSpacing,
        landscapeDockVerticalSpacing: 12,
        landscapeDockHorizontalPadding: 10,
        landscapeAllAppsCellWidth: 0,
        landscapeAllAppsRowSpacing: 14,
        portraitDockIconCount: portraitDockPageSize,
        portraitAllAppsCellWidth: 0
      )
    }

    let colSpacing = landscapeColumnSpacing
    let netColumnsWidth = max(600, availableContentWidth - colSpacing * 2)

    if isPad {
      let dockW = padLandscapeDockColumnWidth
      let remainingWidth = max(440, netColumnsWidth - dockW)
      let minWindowsW = landscapeWindowCardWidth * 2 + padLandscapeWindowGridSpacing
      let windowsW = max(minWindowsW, floor(remainingWidth * padLandscapeWindowsShare))
      let allAppsW = max(240, remainingWidth - windowsW)
      let windowCols = windowsW >= padLandscapeThreeColumnWindowsMinWidth ? 3 : 2
      let allAppsMetrics = padLandscapeAllAppsGridMetrics(availableWidth: allAppsW)

      return AppLibraryLayoutSpec(
        axis: .trailing,
        isCompactLandscapeWidth: false,
        isCompactTrailingSingleColumn: false,
        stage: .large,
        showsWindowGroupHeaders: false,
        showsWindowRunningBadge: AppLibraryWindowCardSpec.showsRunningBadge,
        showsNoLivePreviewLabel: AppLibraryWindowCardSpec.showsNoLivePreviewLabel,
        showsBottomSearchBar: false,
        showsDockPaginationDots: Self.showsDockPaginationDots,
        allAppsColumns: allAppsMetrics.columns,
        landscapeWindowsColumnWidth: windowsW,
        landscapeDockColumnWidth: dockW,
        landscapeAllAppsColumnWidth: allAppsW,
        landscapeColumnSpacingResolved: colSpacing,
        landscapeLeadingPaddingResolved: landscapeHorizontalPadding,
        landscapeWindowAspectRatio: AppLibraryWindowCardSpec.aspectRatio,
        landscapeWindowCornerRadius: AppLibraryWindowCardSpec.cornerRadius,
        landscapeWindowGridGap: padLandscapeWindowGridSpacing,
        landscapeDockTargetIconSize: padLandscapeDockIconSize,
        landscapeDockResolvedIconCornerRadius: padLandscapeDockIconCornerRadius,
        landscapeDockCapsuleCornerRadius: padLandscapeDockCapsuleCornerRadius,
        landscapeAllAppsTargetIconSize: padLandscapeAllAppsIconSize,
        landscapeAllAppsResolvedIconCornerRadius: padLandscapeAllAppsIconCornerRadius,
        landscapeAllAppsResolvedTitleFontSize: padLandscapeAllAppsTitleFontSize,
        landscapeAllAppsResolvedSpacing: padLandscapeAllAppsColumnSpacing,
        landscapeDockGridColumns: padLandscapeDockColumns,
        landscapeRailItems: rail,
        isPadLayout: true,
        landscapeWindowGridColumns: windowCols,
        landscapeDockHorizontalSpacing: padLandscapeDockHorizontalSpacing,
        landscapeDockVerticalSpacing: padLandscapeDockVerticalSpacing,
        landscapeDockHorizontalPadding: padLandscapeDockHorizontalPadding,
        landscapeAllAppsCellWidth: allAppsMetrics.cellWidth,
        landscapeAllAppsRowSpacing: padLandscapeAllAppsRowSpacing,
        portraitDockIconCount: portraitDockPageSize,
        portraitAllAppsCellWidth: 0
      )
    }

    let weightSum = landscapeWindowsWeight + landscapeDockWeight + landscapeAllAppsWeight
    let minWindowsTwoBy150 = landscapeWindowCardWidth * 2 + landscapeWindowGridSpacing // 308pt exact fit for 2x150 + 8pt
    let minDockTwoBy48 = landscapeDockIconSize * 2 + landscapeDockIconSpacing + 16 // 120pt minimum for 2x48 + 8pt + side padding

    let windowsW = max(minWindowsTwoBy150, floor(netColumnsWidth * (landscapeWindowsWeight / weightSum)))
    let dockW = max(minDockTwoBy48, floor(netColumnsWidth * (landscapeDockWeight / weightSum)))
    let allAppsW = max(240, netColumnsWidth - windowsW - dockW)
    let resolvedRegularColumns: Int = if allAppsW >= 422 {
      landscapeRegularAllAppsColumnCount // 8 cols
    } else if allAppsW >= 364 {
      7
    } else {
      6
    }

    return AppLibraryLayoutSpec(
      axis: .trailing,
      isCompactLandscapeWidth: false,
      isCompactTrailingSingleColumn: false,
      stage: .large,
      showsWindowGroupHeaders: false,
      showsWindowRunningBadge: AppLibraryWindowCardSpec.showsRunningBadge,
      showsNoLivePreviewLabel: AppLibraryWindowCardSpec.showsNoLivePreviewLabel,
      showsBottomSearchBar: false,
      showsDockPaginationDots: Self.showsDockPaginationDots,
      allAppsColumns: resolvedRegularColumns,
      landscapeWindowsColumnWidth: windowsW,
      landscapeDockColumnWidth: dockW,
      landscapeAllAppsColumnWidth: allAppsW,
      landscapeColumnSpacingResolved: colSpacing,
      landscapeLeadingPaddingResolved: landscapeHorizontalPadding,
      landscapeWindowAspectRatio: AppLibraryWindowCardSpec.aspectRatio,
      landscapeWindowCornerRadius: AppLibraryWindowCardSpec.cornerRadius,
      landscapeWindowGridGap: landscapeWindowGridSpacing,
      landscapeDockTargetIconSize: landscapeDockIconSize,
      landscapeDockResolvedIconCornerRadius: landscapeDockIconCornerRadius,
      landscapeDockCapsuleCornerRadius: 22,
      landscapeAllAppsTargetIconSize: landscapeAllAppsIconSize,
      landscapeAllAppsResolvedIconCornerRadius: landscapeAllAppsIconCornerRadius,
      landscapeAllAppsResolvedTitleFontSize: landscapeAllAppsTitleFontSize,
      landscapeAllAppsResolvedSpacing: landscapeAllAppsSpacing,
      landscapeDockGridColumns: 2,
      landscapeRailItems: rail,
      isPadLayout: false,
      landscapeWindowGridColumns: 2,
      landscapeDockHorizontalSpacing: landscapeDockIconSpacing,
      landscapeDockVerticalSpacing: landscapeDockIconSpacing + 4,
      landscapeDockHorizontalPadding: 14,
      landscapeAllAppsCellWidth: 0,
      landscapeAllAppsRowSpacing: landscapeAllAppsSpacing,
      portraitDockIconCount: portraitDockPageSize,
      portraitAllAppsCellWidth: 0
    )
  }
}

/// Isolated `@Observable` model read ONLY inside search-bar / landscape-rail leaf views
/// so live 60–120fps drag opacity interpolation never invalidates `AppLibrarySheetView.body` or rebuilds `AppLibraryCatalog`.
@MainActor
@Observable
final class DrawerSearchChromeState {
  var revealProgress: CGFloat
  var viewportBottomCompensationY: CGFloat = 0

  init(initialProgress: CGFloat) {
    self.revealProgress = initialProgress
  }
}

/// Isolated `@Observable` model read ONLY inside `.bottom` drawer header / background / border leaf views
/// so live 60–120fps drag chrome interpolation never invalidates `AppLibrarySheetView.body`.
@MainActor
@Observable
final class DrawerBottomChromeState {
  var fullScreenProgress: CGFloat

  init(initialProgress: CGFloat) {
    self.fullScreenProgress = initialProgress
  }
}

/// Renders an asynchronously decoded window thumbnail card with a dark charcoal placeholder
/// (`#1A1C22`) + top-leading `16pt` App icon at `8pt` inset, instant display on cache hits, and `0.18s` pure opacity fade-in.
struct CachedWindowThumbnailView: View {
  let windowID: UInt32
  let appPath: String?
  let appName: String
  let hostKey: String
  let iconCache: LauncherIconCache
  let refreshToken: Int

  @State private var thumbnail: UIImage?
  @State private var thumbnailOpacity: Double

  init(
    windowID: UInt32,
    appPath: String?,
    appName: String,
    hostKey: String,
    iconCache: LauncherIconCache,
    refreshToken: Int
  ) {
    self.windowID = windowID
    self.appPath = appPath
    self.appName = appName
    self.hostKey = hostKey
    self.iconCache = iconCache
    self.refreshToken = refreshToken
    let cachedHit = iconCache.cachedWindowThumbnail(for: windowID)
    self._thumbnail = State(initialValue: cachedHit)
    self._thumbnailOpacity = State(initialValue: cachedHit != nil ? 1.0 : 0.0)
  }

  var body: some View {
    let resolved = thumbnail ?? iconCache.cachedWindowThumbnail(for: windowID)
    ZStack {
      darkCharcoalPlaceholderCard

      if let resolved {
        Image(uiImage: resolved)
          .resizable()
          .scaledToFill()
          .opacity(thumbnailOpacity)
      }
    }
    .onAppear {
      if resolved != nil && thumbnailOpacity < 1.0 {
        thumbnailOpacity = 1.0
      }
    }
    .task(id: "\(windowID)-\(refreshToken)") {
      if let cached = iconCache.cachedWindowThumbnail(for: windowID) {
        if thumbnail !== cached {
          let wasNil = thumbnail == nil
          thumbnail = cached
          if wasNil {
            withAnimation(.easeOut(duration: AppLibraryWindowCardSpec.thumbnailFadeInDuration)) {
              thumbnailOpacity = 1.0
            }
          } else {
            thumbnailOpacity = 1.0
          }
        } else if thumbnailOpacity < 1.0 {
          thumbnailOpacity = 1.0
        }
        return
      }
      if let loaded = await iconCache.loadOrAwaitWindowThumbnail(for: windowID, hostKey: hostKey) {
        thumbnail = loaded
        withAnimation(.easeOut(duration: AppLibraryWindowCardSpec.thumbnailFadeInDuration)) {
          thumbnailOpacity = 1.0
        }
      }
    }
  }

  private var darkCharcoalPlaceholderCard: some View {
    ZStack(alignment: .topLeading) {
      Color(
        red: AppLibraryWindowCardSpec.placeholderDarkRed,
        green: AppLibraryWindowCardSpec.placeholderDarkGreen,
        blue: AppLibraryWindowCardSpec.placeholderDarkBlue
      )
      .overlay(
        LinearGradient(
          colors: [
            Color.white.opacity(
              AppLibraryWindowCardSpec.placeholderDarkSheenOpacity * max(0.0, 1.0 - thumbnailOpacity)
            ),
            Color.clear,
          ],
          startPoint: .top,
          endPoint: .bottom
        )
      )

      CachedAppIconView(
        path: appPath ?? "",
        hostKey: hostKey,
        iconCache: iconCache,
        size: AppLibraryWindowCardSpec.placeholderTopLeadingIconSize,
        cornerRadius: AppLibraryWindowCardSpec.placeholderTopLeadingIconCornerRadius,
        fallbackGlyph: String(appName.prefix(1))
      )
      .padding(AppLibraryWindowCardSpec.placeholderTopLeadingInset)
    }
    .accessibilityIdentifier("windowPlaceholder_\(windowID)")
  }
}

/// Visual styling constants for window cards awaiting host `.closeWindow` confirmation (M5-9).
public enum WindowClosePendingStyle {
  public static let pendingScale: CGFloat = 0.98
  public static let pendingOpacity: Double = 0.70
  public static let longPressMinimumDuration: Double = 0.4
}

/// Interaction & layout constants for Dock icon long-press menus (M5-10).
public enum DockIconMenuInteractionStyle {
  public static let longPressMinimumDuration: Double = 0.4
  public static let waitingIconScale: CGFloat = 1.04
  public static let portraitVerticalGap: CGFloat = 8
  public static let landscapeHorizontalGap: CGFloat = 10
}

/// Single window or overflow-stack tile placement inside a `PlacedWindowGroup` for animated cross-row reflow.
public struct PlacedWindowTile: Identifiable, Equatable, Sendable {
  public let item: RunningWindowItem
  public let overflowWindows: [RunningWindowItem]
  public let groupID: String
  public let matchedGeometryID: String
  public let localFrame: CGRect
  public let globalRowIndex: Int

  public var id: UInt32 { item.id }
  public var isStackCard: Bool { !overflowWindows.isEmpty }
  public var stableTileID: String {
    isStackCard ? "stack_\(groupID)" : "win_\(item.id)"
  }

  public init(
    item: RunningWindowItem,
    overflowWindows: [RunningWindowItem] = [],
    groupID: String,
    matchedGeometryID: String,
    localFrame: CGRect,
    globalRowIndex: Int
  ) {
    self.item = item
    self.overflowWindows = overflowWindows
    self.groupID = groupID
    self.matchedGeometryID = matchedGeometryID
    self.localFrame = localFrame
    self.globalRowIndex = globalRowIndex
  }
}

/// Group card placement inside `DrawerWindowReflowPlan`, supporting both multi-lane card packing and multi-row internal grids.
public struct PlacedWindowGroup: Identifiable, Equatable, Sendable {
  public let group: AppWindowGroup
  public let frame: CGRect
  public let tilesCanvasSize: CGSize
  public let laneIndex: Int
  public let internalRows: Int
  public let firstGlobalRowIndex: Int
  public let windows: [PlacedWindowTile]
  public let isStackCollapsed: Bool
  public let canCollapseStack: Bool

  public var id: String { group.id }

  public init(
    group: AppWindowGroup,
    frame: CGRect,
    tilesCanvasSize: CGSize,
    laneIndex: Int,
    internalRows: Int,
    firstGlobalRowIndex: Int,
    windows: [PlacedWindowTile],
    isStackCollapsed: Bool = false,
    canCollapseStack: Bool = false
  ) {
    self.group = group
    self.frame = frame
    self.tilesCanvasSize = tilesCanvasSize
    self.laneIndex = laneIndex
    self.internalRows = internalRows
    self.firstGlobalRowIndex = firstGlobalRowIndex
    self.windows = windows
    self.isStackCollapsed = isStackCollapsed
    self.canCollapseStack = canCollapseStack
  }
}

/// Deterministic multi-row window layout plan with guaranteed unique `matchedGeometryEffect` identities.
public struct DrawerWindowReflowPlan: Equatable, Sendable {
  public let targetRows: Int
  public let effectiveRows: Int
  public let canvasSize: CGSize
  public let groups: [PlacedWindowGroup]

  public var allMatchedGeometryIDs: [String] {
    groups.flatMap { $0.windows.map(\.matchedGeometryID) }
  }
}

/// Pure multi-row window reflow planner supporting `1 row <-> 2 rows <-> 3+ rows` across arbitrary app window groupings,
/// using column-major alternating placement (`0` top, `1` bottom, `2` top-right, `3` bottom-right...) on expansion,
/// preserving fixed `94pt` card height, true aspect-ratio widths rounded to `0.5pt` (`16:10 -> 150.5pt`, `16:9 -> 167.0pt`),
/// `8pt` intra-group card spacing, and `12pt` inter-group spacing per Official Plan A.
public enum DrawerWindowReflowPlanner {
  public static let cardThumbHeight: CGFloat = AppLibraryLayoutSpec.portraitWindowThumbHeight
  public static let tileTitleBlockHeight: CGFloat = 20
  public static let singleTileHeight: CGFloat = 114
  public static let tileHorizontalSpacing: CGFloat = AppLibraryLayoutSpec.portraitWindowCardSpacing
  public static let internalRowSpacing: CGFloat = 12
  public static let groupHeaderHeight: CGFloat = 20
  public static let headerToTilesSpacing: CGFloat = 6
  public static let cardPadding: CGFloat = 0
  public static let groupHorizontalSpacing: CGFloat = AppLibraryLayoutSpec.portraitWindowGroupSpacing
  public static let laneVerticalSpacing: CGFloat = 14
  public static let defaultStackThreshold: Int = 3

  private enum TileSlot {
    case window(RunningWindowItem)
    case stack(overflow: [RunningWindowItem])

    var representativeItem: RunningWindowItem {
      switch self {
      case .window(let item):
        return item
      case .stack(let overflow):
        return overflow[0]
      }
    }

    var overflowWindows: [RunningWindowItem] {
      switch self {
      case .window:
        return []
      case .stack(let overflow):
        return overflow
      }
    }
  }

  private struct GroupEntry {
    let group: AppWindowGroup
    let slots: [TileSlot]
    let isStackCollapsed: Bool
    let canCollapseStack: Bool
  }

  /// Converts a window's true aspect ratio into a `0.5pt`-rounded width at fixed `cardHeight` (`94pt` by default).
  public static func tileWidth(for win: LauncherWindow, cardHeight: CGFloat = cardThumbHeight) -> CGFloat {
    let rawRatio: CGFloat = (win.width > 0 && win.height > 0)
      ? CGFloat(win.width) / CGFloat(win.height)
      : AppLibraryWindowCardSpec.aspectRatio
    let clampedRatio = min(max(rawRatio, 0.58), 2.35)
    let rawWidth = cardHeight * clampedRatio
    return (rawWidth * 2.0).rounded() / 2.0
  }

  public static func matchedGeometryID(forWindowID windowID: UInt32) -> String {
    "drawerWindowTile_\(windowID)"
  }

  public static func stackMatchedGeometryID(forGroupID groupID: String) -> String {
    "drawerWindowStack_\(groupID)"
  }

  public static func estimatedHeaderWidth(for group: AppWindowGroup, showsCollapseButton: Bool = false) -> CGFloat {
    let countExtra: CGFloat = group.windowCount > 1 ? 26 : 0
    let collapseExtra: CGFloat = showsCollapseButton ? 66 : 0
    let glyphAdvance: CGFloat = group.appName.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) ? 14.5 : 8.4
    let textWidth = CGFloat(max(2, group.appName.count)) * glyphAdvance
    return min(260, max(76, 30 + textWidth + countExtra + collapseExtra))
  }

  public static func plan(
    groups rawGroups: [AppWindowGroup],
    targetRows: Int,
    cardThumbHeight: CGFloat = Self.cardThumbHeight,
    stackThreshold: Int? = nil,
    expandedGroupIDs: Set<String> = []
  ) -> DrawerWindowReflowPlan {
    var seenWindowIDs = Set<UInt32>()
    var seenGroupIDs = Set<String>()
    var entries: [GroupEntry] = []
    entries.reserveCapacity(rawGroups.count)

    for group in rawGroups {
      let uniqueWindows = group.windows.filter { seenWindowIDs.insert($0.id).inserted }
      guard !uniqueWindows.isEmpty else { continue }
      var resolvedGroupID = group.id
      if !seenGroupIDs.insert(resolvedGroupID).inserted {
        resolvedGroupID = "\(group.id)#\(uniqueWindows[0].id)"
        _ = seenGroupIDs.insert(resolvedGroupID)
      }
      let dedupGroup = AppWindowGroup(
        id: resolvedGroupID,
        appName: group.appName,
        appPath: group.appPath,
        windows: uniqueWindows
      )

      let slots: [TileSlot]
      let isStackCollapsed: Bool
      let canCollapseStack: Bool
      if let threshold = stackThreshold, threshold >= 1, uniqueWindows.count > threshold {
        let isExpanded = expandedGroupIDs.contains(group.id) || expandedGroupIDs.contains(resolvedGroupID)
        if isExpanded {
          slots = uniqueWindows.map { .window($0) }
          isStackCollapsed = false
          canCollapseStack = true
        } else {
          slots = [.stack(overflow: uniqueWindows)]
          isStackCollapsed = true
          canCollapseStack = false
        }
      } else {
        slots = uniqueWindows.map { .window($0) }
        isStackCollapsed = false
        canCollapseStack = false
      }

      entries.append(
        GroupEntry(
          group: dedupGroup,
          slots: slots,
          isStackCollapsed: isStackCollapsed,
          canCollapseStack: canCollapseStack
        )
      )
    }

    let totalVisibleTiles = entries.reduce(0) { $0 + $1.slots.count }
    let clampedTarget = max(1, targetRows)
    guard totalVisibleTiles > 0 else {
      return DrawerWindowReflowPlan(
        targetRows: clampedTarget,
        effectiveRows: 0,
        canvasSize: .zero,
        groups: []
      )
    }

    let effectiveRows = min(clampedTarget, totalVisibleTiles)
    let tileCellH = cardThumbHeight + tileTitleBlockHeight
    let chromeVert = cardPadding * 2 + groupHeaderHeight + headerToTilesSpacing

    func buildInternalTiles(
      for entry: GroupEntry,
      internalRows: Int,
      firstGlobalRow: Int
    ) -> (tiles: [PlacedWindowTile], tilesSize: CGSize, cardSize: CGSize) {
      let group = entry.group
      let n = entry.slots.count
      let rows = min(max(1, internalRows), n)
      let colCount = (n + rows - 1) / rows

      var placedTiles: [PlacedWindowTile] = []
      placedTiles.reserveCapacity(n)
      var rowCursors = Array(repeating: CGFloat(0), count: rows)
      var maxTileRightEdge: CGFloat = 0

      for col in 0..<colCount {
        let startIndex = col * rows
        let endIndex = min(startIndex + rows, n)
        let itemsInCol = endIndex - startIndex

        for r in 0..<itemsInCol {
          let slot = entry.slots[startIndex + r]
          let item = slot.representativeItem
          let overflow = slot.overflowWindows
          let w = tileWidth(for: item.window, cardHeight: cardThumbHeight)
          let x = rowCursors[r]
          let y = CGFloat(r) * (tileCellH + internalRowSpacing)
          let geoID = overflow.isEmpty
            ? matchedGeometryID(forWindowID: item.id)
            : stackMatchedGeometryID(forGroupID: group.id)
          placedTiles.append(
            PlacedWindowTile(
              item: item,
              overflowWindows: overflow,
              groupID: group.id,
              matchedGeometryID: geoID,
              localFrame: CGRect(x: x, y: y, width: w, height: tileCellH),
              globalRowIndex: firstGlobalRow + r
            )
          )
          rowCursors[r] = x + w + tileHorizontalSpacing
          maxTileRightEdge = max(maxTileRightEdge, x + w)
        }
      }

      let tilesHeight = CGFloat(rows) * tileCellH + CGFloat(max(0, rows - 1)) * internalRowSpacing
      let contentWidth = max(
        maxTileRightEdge,
        estimatedHeaderWidth(for: group, showsCollapseButton: entry.canCollapseStack)
      )
      let tilesSize = CGSize(width: contentWidth, height: tilesHeight)
      let cardSize = CGSize(width: contentWidth + cardPadding * 2, height: chromeVert + tilesHeight)
      return (placedTiles, tilesSize, cardSize)
    }

    var placedGroups: [PlacedWindowGroup] = []
    placedGroups.reserveCapacity(entries.count)

    if entries.count >= effectiveRows {
      let laneCount = effectiveRows
      let singleCardHeight = chromeVert + tileCellH
      let colCount = (entries.count + laneCount - 1) / laneCount
      var laneCursors = Array(repeating: CGFloat(0), count: laneCount)
      var maxRightEdge: CGFloat = 0

      for col in 0..<colCount {
        let startIndex = col * laneCount
        let endIndex = min(startIndex + laneCount, entries.count)
        let itemsInCol = endIndex - startIndex

        for lane in 0..<itemsInCol {
          let entry = entries[startIndex + lane]
          let built = buildInternalTiles(for: entry, internalRows: 1, firstGlobalRow: lane)
          let x = laneCursors[lane]
          let y = CGFloat(lane) * (singleCardHeight + laneVerticalSpacing)
          placedGroups.append(
            PlacedWindowGroup(
              group: entry.group,
              frame: CGRect(origin: CGPoint(x: x, y: y), size: built.cardSize),
              tilesCanvasSize: built.tilesSize,
              laneIndex: lane,
              internalRows: 1,
              firstGlobalRowIndex: lane,
              windows: built.tiles,
              isStackCollapsed: entry.isStackCollapsed,
              canCollapseStack: entry.canCollapseStack
            )
          )
          laneCursors[lane] = x + built.cardSize.width + groupHorizontalSpacing
          maxRightEdge = max(maxRightEdge, x + built.cardSize.width)
        }
      }

      let totalHeight = CGFloat(laneCount) * singleCardHeight + CGFloat(max(0, laneCount - 1)) * laneVerticalSpacing
      return DrawerWindowReflowPlan(
        targetRows: clampedTarget,
        effectiveRows: effectiveRows,
        canvasSize: CGSize(width: maxRightEdge, height: totalHeight),
        groups: placedGroups
      )
    } else {
      let laneCount = entries.count
      var internalRowsPerGroup = Array(repeating: 1, count: laneCount)
      var remainingExtraRows = effectiveRows - laneCount

      while remainingExtraRows > 0 {
        var bestIndex: Int?
        var bestSpare = 0
        for idx in 0..<laneCount {
          let spare = entries[idx].slots.count - internalRowsPerGroup[idx]
          if spare > bestSpare {
            bestSpare = spare
            bestIndex = idx
          }
        }
        guard let chosen = bestIndex else { break }
        internalRowsPerGroup[chosen] += 1
        remainingExtraRows -= 1
      }

      var currentY: CGFloat = 0
      var currentGlobalRow = 0
      var maxCardWidth: CGFloat = 0

      for idx in 0..<laneCount {
        let entry = entries[idx]
        let rows = internalRowsPerGroup[idx]
        let built = buildInternalTiles(for: entry, internalRows: rows, firstGlobalRow: currentGlobalRow)
        placedGroups.append(
          PlacedWindowGroup(
            group: entry.group,
            frame: CGRect(origin: CGPoint(x: 0, y: currentY), size: built.cardSize),
            tilesCanvasSize: built.tilesSize,
            laneIndex: idx,
            internalRows: rows,
            firstGlobalRowIndex: currentGlobalRow,
            windows: built.tiles,
            isStackCollapsed: entry.isStackCollapsed,
            canCollapseStack: entry.canCollapseStack
          )
        )
        maxCardWidth = max(maxCardWidth, built.cardSize.width)
        currentY += built.cardSize.height + laneVerticalSpacing
        currentGlobalRow += rows
      }

      let totalHeight = max(0, currentY - laneVerticalSpacing)
      return DrawerWindowReflowPlan(
        targetRows: clampedTarget,
        effectiveRows: currentGlobalRow,
        canvasSize: CGSize(width: maxCardWidth, height: totalHeight),
        groups: placedGroups
      )
    }
  }
}

private struct PlacedRectLayoutKey: LayoutValueKey {
  static let defaultValue: CGRect = .zero
}

/// Custom SwiftUI `Layout` placing precomputed `CGRect` frames so cross-row reflow animates smoothly in-place.
private struct PlacedFramesLayout: Layout {
  var canvasSize: CGSize

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    canvasSize
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      let rect = subview[PlacedRectLayoutKey.self]
      subview.place(
        at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
        anchor: .topLeading,
        proposal: ProposedViewSize(width: rect.width, height: rect.height)
      )
    }
  }
}

/// Non-`@Observable`, non-`@State` reference box tracking 60–120fps `CADisplayLink` drawer drag metrics
/// without invalidating `AppLibrarySheetView.body` or triggering `AppLibraryCatalog.build` on intra-row frames.
@MainActor
public final class DrawerLiveMetricsBox {
  public private(set) var liveSheetFraction: CGFloat = DockSheetDetentStage.peekFraction
  public private(set) var liveVisibleHeight: CGFloat = 393
  public private(set) var liveWindowHeight: CGFloat = 874
  public private(set) var sheetOvershootBoost: CGFloat = 0
  public private(set) var scrollPullBoost: CGFloat = 0
  public var debugExtraPullHeight: CGFloat = 0
  public private(set) var fractionVelocity: CGFloat = 0
  public private(set) var catalogBuildCount: Int = 0

  private var previousSample: (fraction: CGFloat, instant: ContinuousClock.Instant)?
  private var largeArrivedAt: ContinuousClock.Instant?

  public init() {}

  public var overLargePull: CGFloat {
    max(sheetOvershootBoost, scrollPullBoost)
  }

  public var effectiveDrawerHeight: CGFloat {
    liveVisibleHeight + overLargePull + debugExtraPullHeight
  }

  public func recordCatalogBuild() {
    catalogBuildCount &+= 1
  }

  public func resolveFloorStage(for fraction: CGFloat) -> DockSheetDetentStage {
    fraction >= 0.88 ? .large : .peek
  }

  public func resetForDetentChange(stage: DockSheetDetentStage, now: ContinuousClock.Instant = .now) {
    sheetOvershootBoost = 0
    scrollPullBoost = 0
    previousSample = nil
    fractionVelocity = 0
    if stage == .large {
      largeArrivedAt = now
    } else {
      largeArrivedAt = nil
      debugExtraPullHeight = 0
    }
  }

  public func toggleGrabberOverLargePull() -> Bool {
    if overLargePull < 120 {
      scrollPullBoost = 150
      return true
    } else {
      sheetOvershootBoost = 0
      scrollPullBoost = 0
      return false
    }
  }

  public func ingestSheetSample(
    fraction: CGFloat,
    visibleHeight: CGFloat,
    windowHeight: CGFloat,
    currentActiveRows: Int,
    now: ContinuousClock.Instant = .now
  ) -> Int {
    if let prev = previousSample {
      let delta = now - prev.instant
      let dtSec = max(0.004, Double(delta.components.seconds) + Double(delta.components.attoseconds) * 1e-18)
      fractionVelocity = abs(fraction - prev.fraction) / CGFloat(dtSec)
    } else {
      fractionVelocity = 0
    }
    previousSample = (fraction, now)

    if windowHeight > 100 {
      liveWindowHeight = windowHeight
    }
    liveSheetFraction = fraction
    liveVisibleHeight = visibleHeight

    if fraction < 0.88 {
      largeArrivedAt = nil
      sheetOvershootBoost = 0
      scrollPullBoost = 0
    } else if fraction >= 0.90 {
      if largeArrivedAt == nil {
        largeArrivedAt = now
      }
      let settledPastArrival = largeArrivedAt.map { now - $0 >= .milliseconds(450) } ?? false
      let largeRestingHeight = max(320, liveWindowHeight - 48)
      let overhang = visibleHeight - largeRestingHeight
      if settledPastArrival && overhang > 5.0 {
        sheetOvershootBoost = min(145, overhang * 12.0)
      } else if fractionVelocity < 0.12 {
        let decayed = sheetOvershootBoost * 0.25
        sheetOvershootBoost = decayed > 1.5 ? decayed : 0
      }
    }

    let stage = resolveFloorStage(for: fraction)
    return computeTargetRows(baseHeight: visibleHeight, stage: stage, previousRows: currentActiveRows)
  }

  public func ingestVerticalScroll(
    scrolledUp: CGFloat,
    currentStage: DockSheetDetentStage,
    currentActiveRows: Int,
    now: ContinuousClock.Instant = .now
  ) -> Int? {
    if scrolledUp < -18, overLargePull > 0 {
      sheetOvershootBoost = 0
      scrollPullBoost = 0
      let stage = resolveFloorStage(for: liveSheetFraction)
      return computeTargetRows(baseHeight: liveVisibleHeight, stage: stage, previousRows: currentActiveRows)
    }
    guard currentStage == .large || liveSheetFraction >= 0.89 else { return nil }
    if let arrived = largeArrivedAt, now - arrived < .milliseconds(450) {
      return nil
    }
    guard scrolledUp > 24 else { return nil }
    let capped = min(145, scrolledUp)
    guard abs(capped - scrollPullBoost) > 1.0 else { return nil }
    scrollPullBoost = capped
    return computeTargetRows(baseHeight: liveVisibleHeight, stage: .large, previousRows: currentActiveRows)
  }

  public func computeTargetRows(
    baseHeight: CGFloat,
    stage: DockSheetDetentStage,
    previousRows: Int
  ) -> Int {
    let totalHeight = baseHeight + overLargePull + debugExtraPullHeight
    let adaptiveHeader = DrawerWindowRowCalculator.recommendedHeaderHeight(forWindowHeight: liveWindowHeight)
    return DrawerWindowRowCalculator.rows(
      forHeight: totalHeight,
      stage: stage,
      previousRows: previousRows,
      headerHeight: adaptiveHeader
    )
  }
}

/// Responsive row controller for the portrait `窗口` section (`1 row <-> 2 rows` ONLY).
/// Drives reflow at the moment a detent commits (finger release / programmatic detent change)
/// or as soon as a continuous drag crosses the hysteresis threshold (`>= 0.72` to expand,
/// `<= 0.56` to collapse), eliminating post-settle pause and two-stage animation feel.
public struct DrawerSettledRowController: Equatable, Sendable {
  public static let positionTolerancePt: CGFloat = 2.0
  public static let velocityThresholdPtPerSec: CGFloat = 25.0
  public static let expandFractionThreshold: CGFloat = 0.72
  public static let collapseFractionThreshold: CGFloat = 0.56
  public static let settleDwellDuration: Duration = .zero
  public static let secondRowFadeInDuration: Double = 0.18
  public static let reflowSpring = Animation.smooth(duration: 0.30, extraBounce: 0)
  public static let stackExpandSpring = Animation.smooth(duration: 0.35, extraBounce: 0)

  public static func targetRows(for stage: DockSheetDetentStage) -> Int {
    switch stage {
    case .collapsed, .peek:
      return 1
    case .large:
      return 2
    }
  }

  public static func isInRestingZone(fraction: CGFloat, for stage: DockSheetDetentStage) -> Bool {
    switch stage {
    case .collapsed:
      return fraction <= 0.08
    case .peek:
      return abs(fraction - DockSheetDetentStage.peekFraction) <= 0.07
    case .large:
      return fraction >= 0.88
    }
  }

  private struct Sample: Equatable, Sendable {
    let height: CGFloat
    let instant: ContinuousClock.Instant
  }

  private var previousSample: Sample?
  public private(set) var lastVelocityPtPerSec: CGFloat = 0

  public init() {}

  public mutating func reset() {
    previousSample = nil
    lastVelocityPtPerSec = 0
  }

  /// Ingests a live sheet frame sample and returns the target row count (`1` or `2`)
  /// ONCE when crossing drag hysteresis thresholds or immediately upon detent commit (`!isGestureActive`),
  /// returning `nil` when `currentRows` already matches the target or during `.collapsed` dismissal.
  public mutating func ingestSample(
    fraction: CGFloat,
    visibleHeight: CGFloat,
    committedStage: DockSheetDetentStage,
    isGestureActive: Bool,
    currentRows: Int,
    now: ContinuousClock.Instant = .now
  ) -> Int? {
    let clampedCurrent = min(max(currentRows, 1), 2)

    let velocity: CGFloat
    if let prev = previousSample {
      let delta = now - prev.instant
      let dtSec = Double(delta.components.seconds) + Double(delta.components.attoseconds) * 1e-18
      if dtSec > 0.0005 {
        velocity = abs(visibleHeight - prev.height) / CGFloat(dtSec)
      } else {
        velocity = lastVelocityPtPerSec
      }
    } else {
      velocity = 0
    }
    previousSample = Sample(height: visibleHeight, instant: now)
    lastVelocityPtPerSec = velocity

    if isGestureActive {
      if clampedCurrent < 2, fraction >= Self.expandFractionThreshold {
        return 2
      }
      if clampedCurrent > 1, fraction <= Self.collapseFractionThreshold {
        return 1
      }
      return nil
    }

    guard committedStage == .peek || committedStage == .large else {
      return nil
    }

    let desiredRows = Self.targetRows(for: committedStage)
    guard desiredRows != clampedCurrent else {
      return nil
    }

    return desiredRows
  }
}

/// Non-`@Observable`, non-`@State` reference box holding `DrawerSettledRowController`
/// so 60–120fps display-link ticks never dirty SwiftUI `@State` storage.
@MainActor
private final class DrawerReflowControllerBox {
  var controller = DrawerSettledRowController()
}

#if DEBUG
private struct DrawerMetricsSnapshot: Codable {
  let stage: String
  let liveSheetFraction: CGFloat
  let liveVisibleHeight: CGFloat
  let effectiveDrawerHeight: CGFloat
  let overLargePull: CGFloat
  let activeWindowRows: Int
  let effectivePlanRows: Int
  let catalogBuildCount: Int
  let uniqueTileIDsCount: Int
  let totalTileIDsCount: Int
}
#endif

private enum DrawerInternalPopover: Equatable {
  case none
  case touchBar
  case controlCenter
}

// MARK: - Isomorphic Drawer Loading Skeleton Spec, State Machine & CAGradientLayer / Reduce-Motion Bone

/// Canonical visual, shimmer, Reduce-Motion pulse, and timing constants for the App Library loading skeleton.
public enum DrawerSkeletonVisualSpec {
  public static let baseWhiteOpacity: CGFloat = 0.06
  public static let shimmerHighlightDelta: CGFloat = 0.12
  public static let shimmerPeakWhiteOpacity: CGFloat = baseWhiteOpacity + shimmerHighlightDelta
  public static let shimmerPeriodSeconds: Double = 1.2
  public static let shimmerStartCenterLocation: CGFloat = -0.3
  public static let shimmerEndCenterLocation: CGFloat = 1.3

  public static let reduceMotionMinOpacity: Float = 0.06
  public static let reduceMotionMaxOpacity: Float = 0.10
  public static let reduceMotionPulsePeriodSeconds: Double = 0.6

  public static let minimumDisplayDuration: Duration = .milliseconds(300)
  public static let timeoutDuration: Duration = .seconds(3)
  public static let crossFadeDuration: Double = 0.30
  public static let failureRetryText: String = "加载失败，点此重试"

  public static let windowCardCornerRadius: CGFloat = 12
  public static let dockSquareCornerRadius: CGFloat = 12
  public static let appIconCornerRadius: CGFloat = 14
  public static let windowGroupSkeletonCount: Int = 3
  public static let windowCardsPerSkeletonGroup: Int = 3
  public static let dockSkeletonSquareCount: Int = 6
  public static let allAppsSkeletonColumns: Int = 4
  public static let allAppsSkeletonRows: Int = 2
}

/// Pure deterministic state machine governing skeleton minimum display (`300ms`), `3s` failure fallback, and `0.18s` cross-fade.
public struct DrawerSkeletonStateMachine: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case skeleton
    case content
    case failed
  }

  public private(set) var phase: Phase
  public private(set) var loadingStartedAt: ContinuousClock.Instant?

  public init(hasInitialData: Bool, now: ContinuousClock.Instant = .now) {
    if hasInitialData {
      self.phase = .content
      self.loadingStartedAt = nil
    } else {
      self.phase = .skeleton
      self.loadingStartedAt = now
    }
  }

  public mutating func beginLoading(now: ContinuousClock.Instant = .now) {
    phase = .skeleton
    loadingStartedAt = now
  }

  /// Returns `.zero` when `>= 300ms` has elapsed and real content can reveal immediately,
  /// a positive remaining `Duration` when data arrived early (`< 300ms`), or `nil` if data is not yet available.
  public func remainingHoldBeforeReveal(
    hasData: Bool,
    now: ContinuousClock.Instant = .now,
    minimumDuration: Duration = DrawerSkeletonVisualSpec.minimumDisplayDuration
  ) -> Duration? {
    guard hasData else { return nil }
    guard phase == .skeleton, let started = loadingStartedAt else { return .zero }
    let elapsed = now - started
    if elapsed >= minimumDuration {
      return .zero
    }
    return minimumDuration - elapsed
  }

  public mutating func revealContent() {
    phase = .content
    loadingStartedAt = nil
  }

  /// Transitions `.skeleton -> .failed` once `3s` elapses without launcher data; returns `true` when transitioned.
  @discardableResult
  public mutating func evaluateTimeout(
    hasData: Bool,
    now: ContinuousClock.Instant = .now,
    timeout: Duration = DrawerSkeletonVisualSpec.timeoutDuration
  ) -> Bool {
    guard phase == .skeleton, !hasData, let started = loadingStartedAt else { return false }
    guard now - started >= timeout else { return false }
    phase = .failed
    return true
  }
}

/// GPU-driven `CAGradientLayer` skeleton bone supporting diagonal (`topLeading -> bottomTrailing`) `1.2s` shimmer
/// (`locations: -0.3 -> 1.3`) and automatic `UIAccessibility.isReduceMotionEnabled` degradation (`0.6s` static pulse `0.06 -> 0.10 -> 0.06`).
@MainActor
public final class SkeletonBoneUIView: UIView {
  public override class var layerClass: AnyClass { CAGradientLayer.self }

  public static let shimmerAnimationKey = "veil.skeleton.shimmer"
  public static let pulseAnimationKey = "veil.skeleton.reduceMotionPulse"

  public var reduceMotionOverride: Bool? {
    didSet {
      if oldValue != reduceMotionOverride {
        applyMotionConfiguration()
      }
    }
  }

  public private(set) var isUsingReduceMotionPulse: Bool = false

  public var gradientLayer: CAGradientLayer {
    layer as! CAGradientLayer
  }

  public init(cornerRadius: CGFloat, reduceMotionOverride: Bool? = nil) {
    self.reduceMotionOverride = reduceMotionOverride
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    clipsToBounds = true
    layer.cornerCurve = .continuous
    layer.cornerRadius = cornerRadius
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceMotionChanged),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification,
      object: nil
    )
    applyMotionConfiguration()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  public override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      applyMotionConfiguration()
    }
  }

  public func configure(cornerRadius: CGFloat, reduceMotionOverride: Bool? = nil) {
    if layer.cornerRadius != cornerRadius {
      layer.cornerRadius = cornerRadius
    }
    if self.reduceMotionOverride != reduceMotionOverride {
      self.reduceMotionOverride = reduceMotionOverride
    } else if gradientLayer.animation(forKey: Self.shimmerAnimationKey) == nil
      && gradientLayer.animation(forKey: Self.pulseAnimationKey) == nil
    {
      applyMotionConfiguration()
    }
  }

  @objc private func handleReduceMotionChanged() {
    applyMotionConfiguration()
  }

  public func applyMotionConfiguration() {
    let reduceMotion = reduceMotionOverride ?? UIAccessibility.isReduceMotionEnabled
    isUsingReduceMotionPulse = reduceMotion
    gradientLayer.removeAnimation(forKey: Self.shimmerAnimationKey)
    gradientLayer.removeAnimation(forKey: Self.pulseAnimationKey)

    if reduceMotion {
      let solidWhite = UIColor.white.cgColor
      gradientLayer.colors = [solidWhite, solidWhite, solidWhite]
      gradientLayer.startPoint = CGPoint(x: 0, y: 0)
      gradientLayer.endPoint = CGPoint(x: 1, y: 1)
      gradientLayer.locations = [0.0, 0.5, 1.0]
      gradientLayer.opacity = DrawerSkeletonVisualSpec.reduceMotionMinOpacity

      let pulse = CABasicAnimation(keyPath: "opacity")
      pulse.fromValue = DrawerSkeletonVisualSpec.reduceMotionMinOpacity
      pulse.toValue = DrawerSkeletonVisualSpec.reduceMotionMaxOpacity
      pulse.duration = DrawerSkeletonVisualSpec.reduceMotionPulsePeriodSeconds * 0.5
      pulse.autoreverses = true
      pulse.repeatCount = .infinity
      pulse.isRemovedOnCompletion = false
      pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      gradientLayer.add(pulse, forKey: Self.pulseAnimationKey)
    } else {
      let base = UIColor(white: 1.0, alpha: DrawerSkeletonVisualSpec.baseWhiteOpacity).cgColor
      let peak = UIColor(white: 1.0, alpha: DrawerSkeletonVisualSpec.shimmerPeakWhiteOpacity).cgColor
      gradientLayer.opacity = 1.0
      gradientLayer.colors = [base, peak, base]
      gradientLayer.startPoint = CGPoint(x: 0, y: 0)
      gradientLayer.endPoint = CGPoint(x: 1, y: 1)
      let startMid = Double(DrawerSkeletonVisualSpec.shimmerStartCenterLocation)
      let endMid = Double(DrawerSkeletonVisualSpec.shimmerEndCenterLocation)
      let fromLocations: [NSNumber] = [
        NSNumber(value: startMid - 0.25),
        NSNumber(value: startMid),
        NSNumber(value: startMid + 0.25),
      ]
      let toLocations: [NSNumber] = [
        NSNumber(value: endMid - 0.25),
        NSNumber(value: endMid),
        NSNumber(value: endMid + 0.25),
      ]
      gradientLayer.locations = fromLocations

      let shimmer = CABasicAnimation(keyPath: "locations")
      shimmer.fromValue = fromLocations
      shimmer.toValue = toLocations
      shimmer.duration = DrawerSkeletonVisualSpec.shimmerPeriodSeconds
      shimmer.repeatCount = .infinity
      shimmer.isRemovedOnCompletion = false
      shimmer.timingFunction = CAMediaTimingFunction(name: .linear)
      gradientLayer.add(shimmer, forKey: Self.shimmerAnimationKey)
    }
  }
}

private struct SkeletonBoneView: UIViewRepresentable {
  let cornerRadius: CGFloat

  func makeUIView(context: Context) -> SkeletonBoneUIView {
    SkeletonBoneUIView(cornerRadius: cornerRadius)
  }

  func updateUIView(_ uiView: SkeletonBoneUIView, context: Context) {
    uiView.configure(cornerRadius: cornerRadius)
  }
}

/// Official-aligned Liquid Glass App Library drawer (Plan A + Half-Screen Search Chrome Rule):
/// - **Portrait**: `窗口` (App-grouped single-row true-aspect-ratio `94pt` horizontal scroll cards, `8pt` card gap, `16pt` group gap, multi-window groups first) → `程序坞` (`77pt` tall, `20pt` corner radius, `16pt` side padding, `12pt` icon gap, running-app dots ONLY, zero pagination dots) → `全部应用` (`4` columns, `60pt` icon, `14pt` corner radius, `11pt` 1-line title); bottom `🔍 搜索应用和窗口` + `•••` appears ONLY at `.large` (hidden at `0.45` peek, `.smooth(0.22)` fade + `8pt` slide & live drag progress interpolation).
/// - **Landscape**: 3-column layout (`窗口` 2-col flat grid without group headers | `程序坞` 2-col vertical scroll container without extra pagination dots | `全部应用` 3-col grid, `42% / 16% / 33%`, `24pt` column spacing) + right vertical glass rail (`[操作?]`, `×`, `🔍` [at `.large` only], `•••`).
public struct AppLibrarySheetView: View {
  private static let drawerSignposter = OSSignposter(subsystem: "com.veil.client", category: "AppLibraryDrawer")

  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  public let session: PinnaceSessionClient
  @Binding public var isPresented: Bool
  @Binding public var selectedDetent: PresentationDetent
  public var containerSize: CGSize = .zero
  public var safeAreaMetrics: SessionSafeAreaMetrics? = nil
  public var settings: AppSettings? = nil
  @Binding public var isKeyboardVisible: Bool
  public var videoDimensions: CGSize = .zero
  public var toastMessage: String? = nil
  public var toastSymbol: String = "info.circle"
  public var presentationMode: LauncherPresentationMode = .sessionDrawer
  public var onSwitchInteractionMode: ((InteractionMode) -> Void)? = nil
  public var onOpenClipboard: (() -> Void)? = nil
  public var onOpenSettings: (() -> Void)? = nil
  public var onRequestScreenSize: ((DisplayPreset) -> Void)? = nil
  public var isExternalDisplayOutputting: Bool = false
  public var onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)? = nil
  public var onWillDisconnect: (() -> Void)? = nil
  public var onLaunchTransitionIntent: ((WindowLaunchTransitionIntent) -> Void)? = nil
  public var onLiveSheetFractionChanged: ((CGFloat) -> Void)? = nil
  public var onRenderedSnapshotChanged: ((AppLibraryRenderedSnapshot) -> Void)? = nil
  public var onMoreButtonRectChanged: ((CGRect) -> Void)? = nil
  public var presentationMetricsBridge: DrawerPresentationMetricsBridge? = nil
  public var externalSearchText: Binding<String>? = nil
  public var externalIsLandscapeSearchActive: Binding<Bool>? = nil

  @State private var internalSearchText = ""
  @State private var runningOnly = false
  @State private var lastPrefetchedPage = -1
  @State private var prefetchTask: Task<Void, Never>?
  @State private var pendingScrollIndex: Int?
  @State private var pendingPrimaryScrollIndex: Int?
  @State private var pendingGroupScrollIndex: Int?
  @State private var pendingDockScrollPath: String?
  @State private var thumbnailRefreshToken: Int = 0
  @State private var activeWindowRows: Int
  @State private var revealedRowFadeThreshold: Int = 99
  @State private var windowWaveVisible: Bool = true
  @State private var suppressNextEntranceWave: Bool = false
  @State private var windowWaveTask: Task<Void, Never>?
  @State private var expandedStackGroupIDs: Set<String> = []
  @State private var liveMetricsBox = DrawerLiveMetricsBox()
  @State private var settledRowControllerBox = DrawerReflowControllerBox()
  @State private var searchChromeState: DrawerSearchChromeState
  @State private var bottomChromeState: DrawerBottomChromeState
  @State private var skeletonMachine: DrawerSkeletonStateMachine
  @State private var skeletonCycleID = UUID()
  @State private var dockMenuNavState = DockMenuNavigationState()
  @State private var internalIsLandscapeSearchActive = false
  @State private var drawerPopover: DrawerInternalPopover = .none
  @State private var drawerControlCenterSubpage: ControlCenterSubpage = .root
  @State private var drawerKeyboardObserver = KeyboardHeightObserver()
  @FocusState private var isLandscapeSearchFocused: Bool
  @Namespace private var windowReflowNamespace

  private let sectionHeaderColor = Color.white.opacity(0.66)
  private var reflowSpring: Animation { DrawerSettledRowController.reflowSpring }
  private let activeAccentColor = Color(red: 0.40, green: 0.72, blue: 1.0)

  private var searchTextBinding: Binding<String> {
    externalSearchText ?? $internalSearchText
  }

  private var searchText: String {
    get { searchTextBinding.wrappedValue }
    nonmutating set { searchTextBinding.wrappedValue = newValue }
  }

  private var isLandscapeSearchActiveBinding: Binding<Bool> {
    externalIsLandscapeSearchActive ?? $internalIsLandscapeSearchActive
  }

  private var isLandscapeSearchActive: Bool {
    get { isLandscapeSearchActiveBinding.wrappedValue }
    nonmutating set { isLandscapeSearchActiveBinding.wrappedValue = newValue }
  }

  nonisolated public static let horizontalOuterMargin: CGFloat = 12
  nonisolated public static let cardCornerRadius: CGFloat = 28

  /// Resolves drawer orientation from actual hosting container / `GeometryReader` `proxy.size` (never `UIScreen.bounds`).
  nonisolated public static func isLandscapeContainer(containerSize: CGSize, sheetProxySize: CGSize) -> Bool {
    if containerSize.width > 0, containerSize.height > 0 {
      return containerSize.width > containerSize.height
    }
    return sheetProxySize.width > sheetProxySize.height
  }

  /// Stable group card scroll anchor ID keyed by group identity rather than positional index.
  nonisolated public static func windowGroupScrollID(for groupID: String) -> String {
    "secondaryGroup_\(groupID)"
  }

  /// Computes bottom outer margin so the glass drawer card sits cleanly right above the Home Indicator.
  nonisolated public static func bottomOuterMargin(safeAreaBottom: CGFloat) -> CGFloat {
    guard safeAreaBottom > 0 else { return 12 }
    return max(SessionSafeAreaMetrics.homeIndicatorTopFromBottom + 5, safeAreaBottom - 16)
  }

  /// Chunks an array into fixed-size pages (`pageSize >= 1`).
  nonisolated public static func chunkPages<T>(_ items: [T], pageSize: Int) -> [[T]] {
    let clamped = max(1, pageSize)
    guard !items.isEmpty else { return [] }
    var pages: [[T]] = []
    pages.reserveCapacity((items.count + clamped - 1) / clamped)
    var index = 0
    while index < items.count {
      let end = min(index + clamped, items.count)
      pages.append(Array(items[index..<end]))
      index = end
    }
    return pages
  }

  public init(
    session: PinnaceSessionClient,
    isPresented: Binding<Bool>,
    selectedDetent: Binding<PresentationDetent> = .constant(DockSheetDetentStage.peekDetent),
    containerSize: CGSize = .zero,
    safeAreaMetrics: SessionSafeAreaMetrics? = nil,
    settings: AppSettings? = nil,
    isKeyboardVisible: Binding<Bool> = .constant(false),
    videoDimensions: CGSize = .zero,
    toastMessage: String? = nil,
    toastSymbol: String = "info.circle",
    presentationMode: LauncherPresentationMode = .sessionDrawer,
    onSwitchInteractionMode: ((InteractionMode) -> Void)? = nil,
    onOpenClipboard: (() -> Void)? = nil,
    onOpenSettings: (() -> Void)? = nil,
    onRequestScreenSize: ((DisplayPreset) -> Void)? = nil,
    isExternalDisplayOutputting: Bool = false,
    onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)? = nil,
    onWillDisconnect: (() -> Void)? = nil,
    onLaunchTransitionIntent: ((WindowLaunchTransitionIntent) -> Void)? = nil,
    onLiveSheetFractionChanged: ((CGFloat) -> Void)? = nil,
    onRenderedSnapshotChanged: ((AppLibraryRenderedSnapshot) -> Void)? = nil,
    onMoreButtonRectChanged: ((CGRect) -> Void)? = nil,
    presentationMetricsBridge: DrawerPresentationMetricsBridge? = nil,
    externalSearchText: Binding<String>? = nil,
    externalIsLandscapeSearchActive: Binding<Bool>? = nil
  ) {
    self.session = session
    self._isPresented = isPresented
    self._selectedDetent = selectedDetent
    self.containerSize = containerSize
    self.safeAreaMetrics = safeAreaMetrics
    self.settings = settings
    self._isKeyboardVisible = isKeyboardVisible
    self.videoDimensions = videoDimensions
    self.toastMessage = toastMessage
    self.toastSymbol = toastSymbol
    self.presentationMode = presentationMode
    self.onSwitchInteractionMode = onSwitchInteractionMode
    self.onOpenClipboard = onOpenClipboard
    self.onOpenSettings = onOpenSettings
    self.onRequestScreenSize = onRequestScreenSize
    self.isExternalDisplayOutputting = isExternalDisplayOutputting
    self.onSwitchBuiltInDesktopMode = onSwitchBuiltInDesktopMode
    self.onWillDisconnect = onWillDisconnect
    self.onLaunchTransitionIntent = onLaunchTransitionIntent
    self.onLiveSheetFractionChanged = onLiveSheetFractionChanged
    self.onRenderedSnapshotChanged = onRenderedSnapshotChanged
    self.onMoreButtonRectChanged = onMoreButtonRectChanged
    self.presentationMetricsBridge = presentationMetricsBridge
    self.externalSearchText = externalSearchText
    self.externalIsLandscapeSearchActive = externalIsLandscapeSearchActive
    let initialStage = DockSheetDetentStage.from(detent: selectedDetent.wrappedValue, isPresented: isPresented.wrappedValue)
    let initialRows = DrawerSettledRowController.targetRows(for: initialStage)
    let initialBottomProgress: CGFloat = (presentationMode == .fullScreenEntry || initialStage == .large) ? 1.0 : 0.0
    self._activeWindowRows = State(initialValue: initialRows)
    self._searchChromeState = State(initialValue: DrawerSearchChromeState(initialProgress: initialStage == .large ? 1.0 : 0.0))
    self._bottomChromeState = State(initialValue: DrawerBottomChromeState(initialProgress: initialBottomProgress))
    self._skeletonMachine = State(initialValue: DrawerSkeletonStateMachine(hasInitialData: session.launcher != nil))
  }

  private var effectiveThumbnailRefreshToken: Int {
    thumbnailRefreshToken &+ session.thumbnailRevision
  }

  public var currentStage: DockSheetDetentStage {
    DockSheetDetentStage.from(detent: selectedDetent, isPresented: isPresented)
  }

  public var body: some View {
    let hostKey = session.activeHostKey ?? ""
    let stage = currentStage
    let normalizedLauncher = session.launcher.map {
      PinnaceSessionClient.deduplicateLauncherContents($0, iconCache: session.iconCache, hostKey: hostKey)
    }
    let catalog: AppLibraryCatalog = {
      let signpostID = Self.drawerSignposter.makeSignpostID()
      let signpostState = Self.drawerSignposter.beginInterval("AppLibraryCatalogBuild", id: signpostID)
      defer {
        Self.drawerSignposter.endInterval("AppLibraryCatalogBuild", signpostState)
        liveMetricsBox.recordCatalogBuild()
      }
      return AppLibraryCatalog.build(
        from: normalizedLauncher,
        activeWindowID: session.activeWindow?.id,
        activeAppPath: session.activeAppPath,
        showsWindow: session.showsWindow
      )
    }()
    let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let windowGroups = catalog.filteredWindowGroups(query: searchText)
    let windowCountsByGroupID: [String: Int] = {
      var counts: [String: Int] = [:]
      for item in catalog.runningWindows {
        let path = item.window.appPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = (path?.isEmpty == false) ? path! : "app:\(item.window.appName)"
        counts[key, default: 0] += 1
      }
      return counts
    }()
    let dockApps = catalog.filteredDockApps(query: searchText)
    let filteredApps = catalog.filteredAllApps(query: searchText, runningOnly: runningOnly)

    let baseContent = GeometryReader { proxy in
      let fallbackMetrics = SessionSafeAreaMetrics.currentWindowFallback()
      let resolvedBottomSafe = max(proxy.safeAreaInsets.bottom, fallbackMetrics.bottomInset)
      let resolvedTopSafe = max(proxy.safeAreaInsets.top, safeAreaMetrics?.topInset ?? 0, fallbackMetrics.topInset)
      let isLandscapeDrawer = Self.isLandscapeContainer(
        containerSize: containerSize,
        sheetProxySize: proxy.size
      )
      let axis: DrawerAxis = isLandscapeDrawer ? .trailing : .bottom
      let effectiveScreenWidth = containerSize.width > 0 ? containerSize.width : proxy.size.width
      let trailingCutoutInset: CGFloat = (axis == .trailing)
        ? (safeAreaMetrics?.effectiveLandscapeCutoutInsets.trailing ?? 0)
        : 0
      let leadingCutoutInset: CGFloat = (axis == .trailing && presentationMode == .fullScreenEntry)
        ? (safeAreaMetrics?.effectiveLandscapeCutoutInsets.leading ?? 0)
        : 0
      let geometryPolicy = LauncherPresentationGeometryPolicy.resolve(
        mode: presentationMode,
        axis: axis,
        screenWidth: effectiveScreenWidth,
        trailingCutoutInset: trailingCutoutInset
      )
      let trailingDrawerWidth: CGFloat = if geometryPolicy.isPureBlackFullBleed {
        effectiveScreenWidth
      } else if abs(proxy.size.width - effectiveScreenWidth) <= 2 {
        DrawerAxis.trailingPanelWidth(screenWidth: effectiveScreenWidth, trailingCutoutInset: trailingCutoutInset)
      } else {
        max(320, proxy.size.width)
      }
      let effectiveScreenHeight = proxy.size.height > 0 ? proxy.size.height : containerSize.height
      let outerRightRail = SessionBottomBarLayout.rightRailGeometry(
        screenHeight: effectiveScreenHeight,
        showsTouchBar: false,
        trailingCutoutInset: trailingCutoutInset
      )
      let landscapeRailReservedTrailing: CGFloat = max(
        outerRightRail.edgeMargin + outerRightRail.buttonDiameter + 16,
        trailingCutoutInset > 0 ? trailingCutoutInset + 10 : 0
      )
      let baseLandscapeLeadingPadding: CGFloat = (effectiveScreenWidth < DrawerAxis.regularLandscapeWidthBreakpoint)
        ? AppLibraryLayoutSpec.landscapeCompactLeadingPadding
        : AppLibraryLayoutSpec.landscapeHorizontalPadding
      let landscapeLeadingPadding: CGFloat = max(baseLandscapeLeadingPadding, leadingCutoutInset + 8)
      let availableContentWidth: CGFloat = (axis == .trailing)
        ? max(240, trailingDrawerWidth - landscapeLeadingPadding - landscapeRailReservedTrailing)
        : max(240, proxy.size.width - 32)

      let isPadDevice = UIDevice.current.userInterfaceIdiom == .pad
      let spec = AppLibraryLayoutSpec.resolve(
        axis: axis,
        availableContentWidth: availableContentWidth,
        hasActiveTouchBar: session.hasActiveTouchBar,
        stage: stage,
        screenWidth: effectiveScreenWidth,
        isPad: isPadDevice
      )

      ZStack(alignment: .trailing) {
        if spec.axis == .trailing {
          let trailingCornerRadius: CGFloat = geometryPolicy.containerCornerRadius
          appLibraryContent(
            spec: spec,
            proxySize: CGSize(
              width: max(240, trailingDrawerWidth - landscapeRailReservedTrailing),
              height: proxy.size.height
            ),
            resolvedTopSafe: resolvedTopSafe,
            resolvedBottomSafe: resolvedBottomSafe,
            landscapeLeadingPadding: landscapeLeadingPadding,
            catalog: catalog,
            isSearching: isSearching,
            windowGroups: windowGroups,
            dockApps: dockApps,
            filteredApps: filteredApps,
            hostKey: hostKey
          )
          .padding(.trailing, landscapeRailReservedTrailing)
          .frame(width: trailingDrawerWidth, height: proxy.size.height, alignment: .topLeading)
          .preference(
            key: AppLibraryRenderedSnapshotKey.self,
            value: AppLibraryRenderedSnapshot(renderedLandscapeRailItems: spec.landscapeRailItems)
          )
          .background {
            NearBlackDrawerGlassRepresentable(
              axis: .trailing,
              cornerRadius: trailingCornerRadius,
              isFullScreenPureBlack: geometryPolicy.isPureBlackFullBleed
            )
          }
          .clipShape(AxisRoundedCornersShape(axis: .trailing, cornerRadius: trailingCornerRadius))
          .environment(\.layoutDirection, .leftToRight)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        } else {
          let bottomCornerRadius = geometryPolicy.containerCornerRadius
          appLibraryContent(
            spec: spec,
            proxySize: proxy.size,
            resolvedTopSafe: resolvedTopSafe,
            resolvedBottomSafe: resolvedBottomSafe,
            landscapeLeadingPadding: landscapeLeadingPadding,
            catalog: catalog,
            isSearching: isSearching,
            windowGroups: windowGroups,
            dockApps: dockApps,
            filteredApps: filteredApps,
            hostKey: hostKey
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background {
            PortraitBottomGlassBackgroundView(
              isFullScreenPureBlack: geometryPolicy.isPureBlackFullBleed,
              fallbackCornerRadius: bottomCornerRadius,
              chromeState: bottomChromeState
            )
          }
          .modifier(
            PortraitBottomClipModifier(
              isActive: presentationMetricsBridge == nil && !geometryPolicy.isPureBlackFullBleed,
              chromeState: bottomChromeState
            )
          )
          .overlay {
            PortraitBottomBorderOverlayView(
              showsBorder: geometryPolicy.showsContainerBorder && presentationMetricsBridge == nil,
              chromeState: bottomChromeState
            )
          }
        }

        drawerPopoverAndToastOverlay(
          isLandscape: spec.isLandscape,
          proxySize: proxy.size,
          resolvedTopSafe: resolvedTopSafe,
          resolvedBottomSafe: resolvedBottomSafe,
          isFullScreenToast: geometryPolicy.isPureBlackFullBleed || stage == .large
        )
      }
      .onChange(of: isLandscapeDrawer) { _, nowLandscape in
        if nowLandscape {
          if drawerPopover != .none {
            drawerPopover = .none
          }
        } else {
          if isLandscapeSearchActive {
            isLandscapeSearchActive = false
          }
        }
      }
      .coordinateSpace(name: "drawerCoordinateSpace")
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background {
        if presentationMetricsBridge == nil {
          SheetLiveFractionBridge(
            targetStage: stage,
            onMetricsChanged: { fraction, visibleHeight, windowHeight, committedStage, isGestureActive in
              handleLiveSheetMetrics(
                fraction: fraction,
                visibleHeight: visibleHeight,
                windowHeight: windowHeight,
                committedStage: committedStage,
                isGestureActive: isGestureActive
              )
            }
          )
        }
      }
      .onPreferenceChange(AppLibraryRenderedSnapshotKey.self) { snapshot in
        onRenderedSnapshotChanged?(snapshot)
      }
    }
    let withLifecycle = applyLifecycleModifiers(to: baseContent)
    return applySheetStateModifiers(to: withLifecycle, windowCountsByGroupID: windowCountsByGroupID)
  }

  private func runSkeletonTimeoutTask() async {
    guard skeletonMachine.phase == .skeleton else { return }
    if session.launcher != nil {
      scheduleSkeletonRevealIfReady()
      return
    }
    try? await Task.sleep(for: DrawerSkeletonVisualSpec.timeoutDuration)
    guard !Task.isCancelled else { return }
    if session.launcher == nil {
      let duration = DrawerSkeletonVisualSpec.crossFadeDuration
      withAnimation(.easeInOut(duration: duration)) {
        _ = skeletonMachine.evaluateTimeout(hasData: false, now: ContinuousClock.now)
      }
    }
  }

  private func applyLifecycleModifiers<Content: View>(to content: Content) -> some View {
    content
      .ignoresSafeArea(.container, edges: .all)
      .environment(\.colorScheme, .dark)
      .preferredColorScheme(.dark)
      .accessibilityIdentifier("appLibrarySheet")
      .onAppear {
        HapticFeedback.shared.prepare()
        wirePresentationMetricsBridgeIfNeeded()
        handlePresentationVisibilityChanged(isNowPresented: isPresented)
      }
      .onChange(of: skeletonMachine.phase) { oldPhase, newPhase in
        if oldPhase != .content && newPhase == .content && isPresented {
          triggerWindowEntranceWave()
        }
      }
      .onChange(of: isPresented) { _, nowPresented in
        wirePresentationMetricsBridgeIfNeeded()
        handlePresentationVisibilityChanged(isNowPresented: nowPresented)
      }
      .onChange(of: scenePhase) { _, newPhase in
        session.setAppForegroundActive(newPhase == .active)
      }
      .onChange(of: session.launcher == nil) { _, isNil in
        if isNil {
          startSkeletonLoadingCycle(triggerFetch: false)
        } else {
          scheduleSkeletonRevealIfReady()
        }
      }
      .onChange(of: session.launcherUpdatedAt) { _, updatedAt in
        if updatedAt != nil, session.launcher != nil {
          scheduleSkeletonRevealIfReady()
        }
      }
      .task(id: skeletonCycleID) {
        await runSkeletonTimeoutTask()
      }
      .onDisappear {
        prefetchTask?.cancel()
        prefetchTask = nil
        session.setAppLibraryVisible(false)
        session.dismissDockMenu()
        drawerPopover = .none
      }
      .onChange(of: session.activeDockMenuPath) { _, newPath in
        if newPath != nil {
          dockMenuNavState.reset()
        }
      }
      .onChange(of: session.launchSuccessCount) { oldValue, newValue in
        if newValue > oldValue {
          closeSheet(clearLaunchError: false)
        }
      }
  }

  private func applySheetStateModifiers<Content: View>(
    to content: Content,
    windowCountsByGroupID: [String: Int]
  ) -> some View {
    content
      .onChange(of: selectedDetent) { _, newDetent in
        let nextStage = DockSheetDetentStage.from(detent: newDetent, isPresented: isPresented)
        liveMetricsBox.resetForDetentChange(stage: nextStage)
        if nextStage == .collapsed, !expandedStackGroupIDs.isEmpty {
          expandedStackGroupIDs.removeAll()
        }
        withAnimation(AppLibraryLayoutSpec.searchChromeSpring) {
          searchChromeState.revealProgress = (nextStage == .large) ? 1.0 : 0.0
          if nextStage == .large || presentationMetricsBridge == nil {
            searchChromeState.viewportBottomCompensationY = 0
          }
          if presentationMetricsBridge == nil {
            bottomChromeState.fullScreenProgress = (presentationMode == .fullScreenEntry || nextStage == .large) ? 1.0 : 0.0
          }
          if nextStage != .large {
            if isLandscapeSearchActive {
              isLandscapeSearchActive = false
              isLandscapeSearchFocused = false
            }
            if drawerPopover != .none {
              drawerPopover = .none
            }
          }
        }
        if isPresented, (nextStage == .peek || nextStage == .large) {
          applyTargetWindowRows(DrawerSettledRowController.targetRows(for: nextStage))
        }
      }
      .onChange(of: presentationMode) { _, newMode in
        if newMode == .fullScreenEntry {
          bottomChromeState.fullScreenProgress = 1.0
        } else if presentationMetricsBridge == nil {
          bottomChromeState.fullScreenProgress = (currentStage == .large) ? 1.0 : 0.0
        }
      }
      .onChange(of: isLandscapeSearchActive) { _, active in
        if active {
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard isLandscapeSearchActive else { return }
            isLandscapeSearchFocused = true
          }
        } else {
          isLandscapeSearchFocused = false
        }
      }
      .onChange(of: searchText) { oldValue, newValue in
        resetPrefetch()
        let wasSearching = !oldValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isNowSearching = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if wasSearching && !isNowSearching && !expandedStackGroupIDs.isEmpty {
          withAnimation(reflowSpring) {
            expandedStackGroupIDs.removeAll()
          }
        }
      }
      .onChange(of: windowCountsByGroupID) { _, newCounts in
        let staleIDs = expandedStackGroupIDs.filter {
          (newCounts[$0] ?? 0) <= DrawerWindowReflowPlanner.defaultStackThreshold
        }
        if !staleIDs.isEmpty {
          withAnimation(reflowSpring) {
            expandedStackGroupIDs.subtract(staleIDs)
          }
        }
      }
      .onChange(of: runningOnly) { _, _ in
        resetPrefetch()
      }
      .onChange(of: session.hasActiveTouchBar) { _, hasTB in
        if !hasTB, drawerPopover == .touchBar {
          withAnimation(VeilMotion.control) {
            drawerPopover = .none
          }
        }
      }
      #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: .veilDebugCommand)) { note in
        guard ProcessInfo.processInfo.arguments.contains("-ui-test-hooks"),
              let cmd = note.object as? String
        else { return }
        let liveCatalog = AppLibraryCatalog.build(
          from: session.launcher,
          activeWindowID: session.activeWindow?.id,
          activeAppPath: session.activeAppPath,
          showsWindow: session.showsWindow
        )
        handleDebugCommand(cmd, catalog: liveCatalog)
      }
      #endif
  }

  private func wirePresentationMetricsBridgeIfNeeded() {
    presentationMetricsBridge?.onBottomMetrics = { fraction, visibleHeight, windowHeight, committedStage, isGestureActive in
      handleLiveSheetMetrics(
        fraction: fraction,
        visibleHeight: visibleHeight,
        windowHeight: windowHeight,
        committedStage: committedStage,
        isGestureActive: isGestureActive
      )
    }
  }

  private func handlePresentationVisibilityChanged(isNowPresented: Bool) {
    if isNowPresented {
      session.setAppForegroundActive(scenePhase == .active)
      session.setAppLibraryVisible(true)
      let stage = currentStage
      settledRowControllerBox.controller.reset()
      let targetInitialRows = DrawerSettledRowController.targetRows(for: stage)
      if suppressNextEntranceWave {
        suppressNextEntranceWave = false
        windowWaveTask?.cancel()
        windowWaveTask = nil
        windowWaveVisible = true
        applyTargetWindowRows(targetInitialRows)
      } else {
        activeWindowRows = targetInitialRows
        revealedRowFadeThreshold = targetInitialRows
        triggerWindowEntranceWave()
      }
      if presentationMetricsBridge == nil {
        searchChromeState.revealProgress = (stage == .large) ? 1.0 : 0.0
        searchChromeState.viewportBottomCompensationY = 0
        bottomChromeState.fullScreenProgress = (presentationMode == .fullScreenEntry || stage == .large) ? 1.0 : 0.0
      } else if presentationMode == .fullScreenEntry {
        searchChromeState.viewportBottomCompensationY = 0
        bottomChromeState.fullScreenProgress = 1.0
      }
      if session.launcher == nil {
        startSkeletonLoadingCycle(triggerFetch: !session.isFetchingLauncher)
      } else {
        if skeletonMachine.phase != .content {
          skeletonMachine.revealContent()
        }
        session.refreshLauncherIfNeeded(maxAge: 1.0)
      }
    } else {
      session.setAppLibraryVisible(false)
      prefetchTask?.cancel()
      prefetchTask = nil
      drawerKeyboardObserver.reset()
      session.dismissDockMenu()
      drawerPopover = .none
      isLandscapeSearchActive = false
      isLandscapeSearchFocused = false
      if !searchText.isEmpty {
        searchText = ""
      }
      if !expandedStackGroupIDs.isEmpty {
        expandedStackGroupIDs.removeAll()
      }
    }
  }

  // MARK: - Unified Axis-Parameterized `AppLibraryContent` (`.bottom` Vertical Stack vs `.trailing` 3-Column Container)

  @ViewBuilder
  private func appLibraryContent(
    spec: AppLibraryLayoutSpec,
    proxySize: CGSize,
    resolvedTopSafe: CGFloat,
    resolvedBottomSafe: CGFloat,
    landscapeLeadingPadding: CGFloat,
    catalog: AppLibraryCatalog,
    isSearching: Bool,
    windowGroups: [AppWindowGroup],
    dockApps: [DockApp],
    filteredApps: [AppLibraryItem],
    hostKey: String
  ) -> some View {
    switch spec.axis {
    case .bottom:
      portraitThreeSectionBody(
        spec: spec,
        proxySize: proxySize,
        resolvedTopSafe: resolvedTopSafe,
        resolvedBottomSafe: resolvedBottomSafe,
        catalog: catalog,
        isSearching: isSearching,
        windowGroups: windowGroups,
        dockApps: dockApps,
        filteredApps: filteredApps,
        hostKey: hostKey
      )
    case .trailing:
      trailingThreeColumnPanelBody(
        spec: spec,
        proxySize: proxySize,
        resolvedBottomSafe: resolvedBottomSafe,
        landscapeLeadingPadding: landscapeLeadingPadding,
        catalog: catalog,
        isSearching: isSearching,
        windowGroups: windowGroups,
        dockApps: dockApps,
        filteredApps: filteredApps,
        hostKey: hostKey
      )
    }
  }

  private func triggerWindowEntranceWave() {
    windowWaveTask?.cancel()
    windowWaveTask = nil
    var snap = Transaction()
    snap.disablesAnimations = true
    withTransaction(snap) {
      windowWaveVisible = false
    }
    windowWaveTask = Task { @MainActor in
      await Task.yield()
      guard !Task.isCancelled, isPresented else { return }
      windowWaveVisible = true
    }
  }

  // MARK: - `.bottom` Axis Layout (`窗口 → 程序坞 → 全部应用` + `.large`-only Bottom Search Bar)

  private func portraitThreeSectionBody(
    spec: AppLibraryLayoutSpec,
    proxySize: CGSize,
    resolvedTopSafe: CGFloat,
    resolvedBottomSafe: CGFloat,
    catalog: AppLibraryCatalog,
    isSearching: Bool,
    windowGroups: [AppWindowGroup],
    dockApps: [DockApp],
    filteredApps: [AppLibraryItem],
    hostKey: String
  ) -> some View {
    let horizontalPadding: CGFloat = 16
    let drawerKeyboardHeight = drawerKeyboardObserver.keyboardHeight
    let searchBottomPadding: CGFloat = resolvedBottomSafe > 0
      ? max(14, resolvedBottomSafe - 8)
      : 14
    let activeSearchBottomPadding: CGFloat = drawerKeyboardHeight > 0
      ? (drawerKeyboardHeight + 10)
      : searchBottomPadding
    let topSafeOffsetReserve: CGFloat = (presentationMode == .sessionDrawer && spec.stage == .large)
      ? max(resolvedTopSafe - 6, 14)
      : 0
    let searchChromeScrollReserve: CGFloat = (spec.showsBottomSearchBar || drawerKeyboardHeight > 0)
      ? (activeSearchBottomPadding + 44 + 20)
      : max(12, resolvedBottomSafe + 4)
    let scrollBottomClearance: CGFloat = searchChromeScrollReserve + topSafeOffsetReserve
    let peekBottomSafePadding: CGFloat = (presentationMetricsBridge != nil && spec.stage == .peek)
      ? max(0, proxySize.height - round(proxySize.height * DockSheetDetentStage.peekFraction))
      : 0
    let innerWidth = max(240, proxySize.width - horizontalPadding * 2)
    let columnsCount = spec.allAppsColumns
    let usePadFixedPortraitGrid = spec.isPadLayout && spec.portraitAllAppsCellWidth > 0
    let gridColumns = Array(
      repeating: GridItem(
        usePadFixedPortraitGrid ? .fixed(spec.portraitAllAppsCellWidth) : .flexible(),
        spacing: AppLibraryLayoutSpec.padPortraitAllAppsSpacing,
        alignment: .top
      ),
      count: columnsCount
    )
    let portraitGridAlignment: HorizontalAlignment = usePadFixedPortraitGrid ? .leading : .center
    let pageSize = columnsCount * 4
    let showsWindowsSection = !windowGroups.isEmpty
    let showsDockSection = !dockApps.isEmpty && !runningOnly
    let showsAllAppsSection = (session.launcher == nil) || !filteredApps.isEmpty || !isSearching
    let isSearchCompletelyEmpty = isSearching && !showsWindowsSection && !showsDockSection && filteredApps.isEmpty && session.launcher != nil
    let searchLayoutSignature = "\(searchText)|\(runningOnly)|\(windowGroups.map { "\($0.id):\($0.windows.count)" }.joined(separator: ","))|\(dockApps.map(\.id).joined(separator: ","))|\(filteredApps.map(\.id).joined(separator: ","))"

    return ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        PortraitTopDrawerHeaderView(
          presentationMode: presentationMode,
          resolvedTopSafe: resolvedTopSafe,
          currentStage: spec.stage,
          onSelectStage: { nextStage in
            withAnimation(DrawerAxis.swiftUISpring) {
              selectedDetent = nextStage.presentationDetent
            }
          }
        )

        ScrollViewReader { scrollProxy in
          ZStack(alignment: .top) {
            switch skeletonMachine.phase {
            case .skeleton:
              portraitIsomorphicSkeletonView(
                spec: spec,
                innerWidth: innerWidth,
                horizontalPadding: horizontalPadding,
                bottomClearance: scrollBottomClearance
              )
              .transition(.opacity)
              .preference(
                key: AppLibraryRenderedSnapshotKey.self,
                value: AppLibraryRenderedSnapshot(isShowingSkeleton: true)
              )

            case .failed:
              skeletonFailureRetryView
                .transition(.opacity)
                .preference(
                  key: AppLibraryRenderedSnapshotKey.self,
                  value: AppLibraryRenderedSnapshot(isShowingSkeletonFailure: true)
                )

            case .content:
              ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                  if case .failed(_, _, let message) = session.launchState {
                    errorBanner(message: message)
                      .padding(.horizontal, horizontalPadding)
                  }

                  if let notice = catalog.notice, !notice.isEmpty {
                    hostNoticeCard(notice)
                      .padding(.horizontal, horizontalPadding)
                  }

                  if showsWindowsSection {
                    portraitGroupedWindowsSection(
                      groups: windowGroups,
                      isSearching: isSearching,
                      horizontalInset: horizontalPadding,
                      hostKey: hostKey,
                      thumbnailRefreshToken: effectiveThumbnailRefreshToken
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                  }

                  if showsDockSection {
                    portraitDockSection(
                      dockApps: dockApps,
                      containerWidth: innerWidth,
                      isPadLayout: spec.isPadLayout,
                      hostKey: hostKey
                    )
                    .padding(.horizontal, horizontalPadding)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                  }

                  if showsAllAppsSection {
                    allAppsSection(
                      apps: filteredApps,
                      columns: gridColumns,
                      columnsCount: columnsCount,
                      pageSize: pageSize,
                      iconSize: AppLibraryLayoutSpec.portraitAllAppsIconSize,
                      iconCornerRadius: AppLibraryLayoutSpec.portraitAllAppsIconCornerRadius,
                      titleFontSize: AppLibraryLayoutSpec.portraitAllAppsTitleFontSize,
                      rowSpacing: 13,
                      gridAlignment: portraitGridAlignment,
                      hostKey: hostKey
                    )
                    .padding(.horizontal, horizontalPadding)
                    .transition(.opacity)
                  }

                  if isSearchCompletelyEmpty {
                    VStack(spacing: 8) {
                      Image(systemName: "magnifyingglass")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.white.opacity(0.45))
                      Text(emptyStateText)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.64))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .padding(.horizontal, horizontalPadding)
                    .transition(.opacity)
                  }
                }
                .animation(isPresented ? VeilMotion.panel : nil, value: searchLayoutSignature)
                .padding(.top, 2)
                .padding(.bottom, scrollBottomClearance)
              }
              .safeAreaPadding(.bottom, peekBottomSafePadding)
              .transition(.opacity)
              .scrollDismissesKeyboard(.interactively)
              .onChange(of: pendingScrollIndex) { _, target in
                guard let target, target >= 0, target < filteredApps.count else { return }
                let targetID = filteredApps[target].id
                withAnimation(VeilMotion.panel) {
                  scrollProxy.scrollTo(targetID, anchor: .top)
                }
                pendingScrollIndex = nil
              }
            }
          }
          .animation(.easeInOut(duration: DrawerSkeletonVisualSpec.crossFadeDuration), value: skeletonMachine.phase)
        }
      }
      .modifier(
        PortraitTopSafeOffsetModifier(
          presentationMode: presentationMode,
          resolvedTopSafe: resolvedTopSafe,
          chromeState: bottomChromeState
        )
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      PortraitBottomSearchChromeOverlay(
        session: session,
        settings: settings,
        drawerPopover: $drawerPopover,
        drawerControlCenterSubpage: $drawerControlCenterSubpage,
        isKeyboardVisible: $isKeyboardVisible,
        videoDimensions: videoDimensions,
        proxySize: proxySize,
        chromeState: searchChromeState,
        isStageLarge: spec.showsBottomSearchBar,
        searchText: searchTextBinding,
        bottomPadding: searchBottomPadding,
        keyboardHeight: drawerKeyboardHeight,
        horizontalPadding: horizontalPadding,
        activeAccentColor: activeAccentColor,
        onPromoteToLarge: {
          if currentStage != .large {
            withAnimation(DrawerAxis.swiftUISpring) {
              selectedDetent = DockSheetDetentStage.large.presentationDetent
            }
          }
        },
        onSwitchInteractionMode: onSwitchInteractionMode,
        onOpenClipboard: onOpenClipboard,
        onOpenSettings: onOpenSettings,
        onRequestScreenSize: onRequestScreenSize,
        isExternalDisplayOutputting: isExternalDisplayOutputting,
        onSwitchBuiltInDesktopMode: onSwitchBuiltInDesktopMode,
        onWillDisconnect: onWillDisconnect,
        onMoreButtonRectChanged: onMoreButtonRectChanged,
        onRefreshLauncher: {
          if session.launcher != nil {
            session.fetchLauncher()
          } else {
            startSkeletonLoadingCycle(triggerFetch: true)
          }
        },
        onToggleRunningOnly: {
          withAnimation(VeilMotion.control) {
            runningOnly.toggle()
          }
        },
        runningOnly: runningOnly,
        onCloseSheet: { closeSheet() }
      )
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Unified `.trailing` 3-Column Layout (iPhone `< 1000pt`: 35%/21%/44%, 2-col 1.1:1 Windows | 2-col Dock | 3-col All Apps; iPad `>= 1000pt`: 40%/15%/45%, 2-col 16:10 Windows | 2-col Dock | 6-8 col All Apps)

  private func trailingThreeColumnPanelBody(
    spec: AppLibraryLayoutSpec,
    proxySize: CGSize,
    resolvedBottomSafe: CGFloat,
    landscapeLeadingPadding: CGFloat,
    catalog: AppLibraryCatalog,
    isSearching: Bool,
    windowGroups: [AppWindowGroup],
    dockApps: [DockApp],
    filteredApps: [AppLibraryItem],
    hostKey: String
  ) -> some View {
    let leadingPad = max(spec.landscapeLeadingPaddingResolved, landscapeLeadingPadding)
    let topPad: CGFloat = spec.isCompactLandscapeWidth
      ? 12
      : max(28, SessionSafeAreaMetrics.currentWindowFallback().topInset + 8)
    let drawerKeyboardHeight = drawerKeyboardObserver.keyboardHeight
    let baseBottomPad: CGFloat = spec.isCompactLandscapeWidth
      ? 10
      : max(12, resolvedBottomSafe > 0 ? resolvedBottomSafe - 4 : 12)
    let bottomContentPad: CGFloat = drawerKeyboardHeight > 0
      ? max(baseBottomPad, drawerKeyboardHeight + 10)
      : baseBottomPad
    let showsWindowsCol = !isSearching || !windowGroups.isEmpty
    let showsDockCol = !dockApps.isEmpty && !runningOnly
    let showsAllAppsCol = (session.launcher == nil) || !filteredApps.isEmpty || !isSearching
    let isSearchCompletelyEmpty = isSearching && !showsWindowsCol && !showsDockCol && filteredApps.isEmpty && session.launcher != nil
    let searchLayoutSignature = "\(searchText)|\(runningOnly)|\(windowGroups.map { "\($0.id):\($0.windows.count)" }.joined(separator: ","))|\(dockApps.map(\.id).joined(separator: ","))|\(filteredApps.map(\.id).joined(separator: ","))"
    let colSpacing = spec.landscapeColumnSpacingResolved
    let appSpacing = spec.landscapeAllAppsResolvedSpacing
    let effectiveAllAppsCols: Int
    let appIconSize: CGFloat
    let allAppsColumns: [GridItem]
    let allAppsRowSpacing: CGFloat
    let allAppsGridAlignment: HorizontalAlignment
    if spec.isPadLayout {
      let effectiveAllAppsWidth = spec.landscapeAllAppsColumnWidth
        + (showsDockCol ? 0 : spec.landscapeDockColumnWidth + colSpacing)
        + (showsWindowsCol ? 0 : spec.landscapeWindowsColumnWidth + colSpacing)
      let baseCellWidth = max(spec.landscapeAllAppsTargetIconSize + 8, spec.landscapeAllAppsCellWidth)
      effectiveAllAppsCols = (showsWindowsCol && showsDockCol)
        ? spec.allAppsColumns
        : max(spec.allAppsColumns, Int(floor((effectiveAllAppsWidth + appSpacing) / (baseCellWidth + appSpacing))))
      appIconSize = min(spec.landscapeAllAppsTargetIconSize, max(36, baseCellWidth - 8))
      allAppsColumns = Array(
        repeating: GridItem(.fixed(baseCellWidth), spacing: appSpacing, alignment: .top),
        count: effectiveAllAppsCols
      )
      allAppsRowSpacing = spec.landscapeAllAppsRowSpacing
      allAppsGridAlignment = .leading
    } else {
      let rawIconFit = floor(
        (spec.landscapeAllAppsColumnWidth - appSpacing * CGFloat(max(1, spec.allAppsColumns - 1)))
          / CGFloat(max(1, spec.allAppsColumns))
      )
      effectiveAllAppsCols = spec.allAppsColumns
      appIconSize = min(spec.landscapeAllAppsTargetIconSize, max(36, rawIconFit))
      allAppsColumns = Array(
        repeating: GridItem(.flexible(), spacing: appSpacing, alignment: .top),
        count: spec.allAppsColumns
      )
      allAppsRowSpacing = spec.isCompactLandscapeWidth ? 14 : AppLibraryLayoutSpec.landscapeAllAppsSpacing
      allAppsGridAlignment = .center
    }
    let appIconCorner = spec.landscapeAllAppsResolvedIconCornerRadius
    let pageSize = effectiveAllAppsCols * 4

    return VStack(alignment: .leading, spacing: 8) {
      if isLandscapeSearchActive {
        landscapeTopPushInSearchBar
          .padding(.leading, leadingPad)
          .transition(
            .asymmetric(
              insertion: .scale(scale: 0.92, anchor: .trailing)
                .combined(with: .move(edge: .trailing))
                .combined(with: .opacity),
              removal: .scale(scale: 0.92, anchor: .trailing)
                .combined(with: .move(edge: .trailing))
                .combined(with: .opacity)
            )
          )
      }

      if case .failed(_, _, let message) = session.launchState {
        errorBanner(message: message)
          .padding(.leading, leadingPad)
      } else if let notice = catalog.notice, !notice.isEmpty {
        hostNoticeCard(notice)
          .padding(.leading, leadingPad)
      }

      GeometryReader { columnsGeo in
        let headerAndGapHeight: CGFloat = 22
        let columnBodyHeight = max(120, columnsGeo.size.height - headerAndGapHeight)
        let dockCapsuleHeight = max(110, columnBodyHeight - (spec.isCompactLandscapeWidth ? 0 : bottomContentPad))

        ZStack(alignment: .topLeading) {
          switch skeletonMachine.phase {
          case .skeleton:
            landscapeIsomorphicSkeletonView(
              spec: spec,
              availableDockHeight: dockCapsuleHeight,
              appIconSize: appIconSize
            )
            .padding(.leading, leadingPad)
            .transition(.opacity)
            .preference(
              key: AppLibraryRenderedSnapshotKey.self,
              value: AppLibraryRenderedSnapshot(isShowingSkeleton: true)
            )

          case .failed:
            skeletonFailureRetryView
              .padding(.leading, leadingPad)
              .transition(.opacity)
              .preference(
                key: AppLibraryRenderedSnapshotKey.self,
                value: AppLibraryRenderedSnapshot(isShowingSkeletonFailure: true)
              )

          case .content:
            Group {
              if isSearchCompletelyEmpty {
                VStack(spacing: 8) {
                  Image(systemName: "magnifyingglass")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.white.opacity(0.45))
                  Text(emptyStateText)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.64))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, bottomContentPad)
                .transition(.opacity)
              } else {
                HStack(alignment: .top, spacing: colSpacing) {
                  if showsWindowsCol {
                    // Column 1: Flat 2-Column Windows Grid (NO Group Shell / NO Group Header)
                    trailingFlatWindowsColumn(
                      spec: spec,
                      groups: windowGroups,
                      isSearching: isSearching,
                      columnWidth: spec.landscapeWindowsColumnWidth,
                      bottomPad: bottomContentPad,
                      hostKey: hostKey,
                      thumbnailRefreshToken: effectiveThumbnailRefreshToken
                    )
                    .frame(width: spec.landscapeWindowsColumnWidth)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
                  }

                  if showsDockCol {
                    // Column 2: Borderless Dark-Grey Vertical 2-Column Dock Capsule (Running Dots ONLY)
                    landscapeVerticalDockColumn(
                      spec: spec,
                      dockApps: dockApps,
                      columnWidth: spec.landscapeDockColumnWidth,
                      dockGridColumns: spec.landscapeDockGridColumns,
                      availableBodyHeight: dockCapsuleHeight,
                      hostKey: hostKey
                    )
                    .frame(width: spec.landscapeDockColumnWidth)
                    .transition(.opacity)
                  }

                  if showsAllAppsCol {
                    // Column 3: All Apps Grid (3 cols on iPhone landscape, 4-8 compact cols on iPad landscape)
                    landscapeAllAppsColumn(
                      apps: filteredApps,
                      columns: allAppsColumns,
                      columnsCount: effectiveAllAppsCols,
                      pageSize: pageSize,
                      iconSize: appIconSize,
                      iconCornerRadius: appIconCorner,
                      titleFontSize: spec.landscapeAllAppsResolvedTitleFontSize,
                      rowSpacing: allAppsRowSpacing,
                      gridAlignment: allAppsGridAlignment,
                      bottomPad: bottomContentPad,
                      hostKey: hostKey
                    )
                    .frame(
                      minWidth: spec.landscapeAllAppsColumnWidth,
                      maxWidth: (showsWindowsCol && showsDockCol) ? spec.landscapeAllAppsColumnWidth : .infinity,
                      alignment: .topLeading
                    )
                    .transition(.opacity)
                  }
                }
                .padding(.leading, leadingPad)
              }
            }
            .animation(isPresented ? VeilMotion.panel : nil, value: searchLayoutSignature)
            .transition(.opacity)
          }
        }
        .animation(.easeInOut(duration: DrawerSkeletonVisualSpec.crossFadeDuration), value: skeletonMachine.phase)
      }
    }
    .padding(.top, topPad)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  // MARK: - Settled-Detent `1 <-> 2` Window Reflow & Drag-Interpolated Chrome

  private func handleLiveSheetMetrics(
    fraction: CGFloat,
    visibleHeight: CGFloat,
    windowHeight: CGFloat,
    committedStage: DockSheetDetentStage,
    isGestureActive: Bool
  ) {
    onLiveSheetFractionChanged?(fraction)
    if !isPresented && isGestureActive && visibleHeight > 2 {
      suppressNextEntranceWave = true
    }
    if !isPresented && visibleHeight <= 1 && activeWindowRows != 1 {
      var snap = Transaction()
      snap.disablesAnimations = true
      withTransaction(snap) {
        activeWindowRows = 1
        revealedRowFadeThreshold = 1
      }
    }
    let progress = AppLibraryLayoutSpec.searchChromeProgress(forSheetFraction: fraction)
    if abs(progress - searchChromeState.revealProgress) > 0.004 {
      searchChromeState.revealProgress = progress
    }
    let nextCompensationY: CGFloat = (presentationMode == .fullScreenEntry)
      ? 0
      : -max(0, windowHeight - visibleHeight)
    if abs(nextCompensationY - searchChromeState.viewportBottomCompensationY) > 0.5 {
      searchChromeState.viewportBottomCompensationY = nextCompensationY
    }
    let bottomProgress: CGFloat = (presentationMode == .fullScreenEntry)
      ? 1.0
      : DrawerBottomFullScreenChromeSpec.progress(forSheetFraction: fraction)
    if abs(bottomProgress - bottomChromeState.fullScreenProgress) > 0.002 {
      bottomChromeState.fullScreenProgress = bottomProgress
    }
    _ = liveMetricsBox.ingestSheetSample(
      fraction: fraction,
      visibleHeight: visibleHeight,
      windowHeight: windowHeight,
      currentActiveRows: activeWindowRows
    )
    if let settledRows = settledRowControllerBox.controller.ingestSample(
      fraction: fraction,
      visibleHeight: visibleHeight,
      committedStage: committedStage,
      isGestureActive: isGestureActive,
      currentRows: activeWindowRows
    ) {
      applyTargetWindowRows(settledRows)
    }
  }

  private func applyTargetWindowRows(_ targetRows: Int) {
    let clampedTarget = min(max(targetRows, 1), 2)
    guard clampedTarget != activeWindowRows else { return }

    withAnimation(DrawerSettledRowController.reflowSpring) {
      activeWindowRows = clampedTarget
      revealedRowFadeThreshold = clampedTarget
    }
  }

  // MARK: - Portrait Section 1: App-Grouped Windows (Single-Row True-Aspect `94pt` Horizontal Scroll, Full Right Bleed)

  private func portraitGroupedWindowsSection(
    groups: [AppWindowGroup],
    isSearching: Bool,
    horizontalInset: CGFloat,
    hostKey: String,
    thumbnailRefreshToken: Int
  ) -> some View {
    let plan = DrawerWindowReflowPlanner.plan(
      groups: groups,
      targetRows: activeWindowRows,
      stackThreshold: isSearching ? nil : DrawerWindowReflowPlanner.defaultStackThreshold,
      expandedGroupIDs: expandedStackGroupIDs
    )

    return VStack(alignment: .leading, spacing: 8) {
      Text("窗口")
        .font(.system(size: 14.5, weight: .semibold))
        .foregroundStyle(sectionHeaderColor)
        .padding(.horizontal, horizontalInset)
        .accessibilityIdentifier("libraryWindowsSectionHeader")

      if !plan.groups.isEmpty {
        let groupStaggerOffsets: [Int] = {
          var offsets: [Int] = []
          offsets.reserveCapacity(plan.groups.count)
          var running = 0
          for g in plan.groups {
            offsets.append(running)
            running += g.windows.count
          }
          return offsets
        }()
        ScrollViewReader { groupScrollProxy in
          ScrollView(.horizontal, showsIndicators: false) {
            PlacedFramesLayout(canvasSize: plan.canvasSize) {
              ForEach(Array(plan.groups.enumerated()), id: \.element.id) { groupIdx, placedGroup in
                let isCardHidden = placedGroup.firstGlobalRowIndex >= revealedRowFadeThreshold
                let waveBaseIndex = groupStaggerOffsets[groupIdx]
                ReflowableStickyWindowGroupCard(
                  placedGroup: placedGroup,
                  hostKey: hostKey,
                  iconCache: session.iconCache,
                  thumbnailRefreshToken: thumbnailRefreshToken,
                  pendingClosingWindowIDs: session.pendingClosingWindowIDs,
                  revealedRowFadeThreshold: revealedRowFadeThreshold,
                  cardAlreadyFadingAsWhole: isCardHidden,
                  windowWaveVisible: windowWaveVisible,
                  waveBaseIndex: waveBaseIndex,
                  horizontalInset: horizontalInset,
                  activeAccentColor: activeAccentColor,
                  namespace: windowReflowNamespace,
                  onSelectWindow: { win in
                    HapticFeedback.shared.impact(.light)
                    emitWindowSelectionTransition(window: win, cardRectInGlobal: nil)
                  },
                  onSelectWindowWithRect: { win, rect in
                    HapticFeedback.shared.impact(.light)
                    emitWindowSelectionTransition(window: win, cardRectInGlobal: rect)
                  },
                  onCloseWindow: { winItem in
                    session.closeWindow(winItem)
                  },
                  onExpandStack: { groupID in
                    HapticFeedback.shared.impact(.light)
                    withAnimation(DrawerSettledRowController.stackExpandSpring) {
                      _ = expandedStackGroupIDs.insert(groupID)
                    }
                  },
                  onCollapseStack: { groupID in
                    HapticFeedback.shared.impact(.light)
                    withAnimation(DrawerSettledRowController.stackExpandSpring) {
                      _ = expandedStackGroupIDs.remove(groupID)
                    }
                  }
                )
                .zIndex(Double(max(1, plan.groups.count - groupIdx)))
                .opacity(isCardHidden ? 0.0 : 1.0)
                .id(Self.windowGroupScrollID(for: placedGroup.id))
                .layoutValue(key: PlacedRectLayoutKey.self, value: placedGroup.frame)
              }
            }
            .animation(DrawerSettledRowController.stackExpandSpring, value: expandedStackGroupIDs)
            .animation(
              isPresented ? VeilMotion.panel : nil,
              value: groups.map { "\($0.id):\($0.windowCount)" }
            )
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, 1)
          }
          .coordinateSpace(name: "windowReflowScroll")
          .animation(isPresented ? reflowSpring : nil, value: plan.effectiveRows)
          .onChange(of: pendingGroupScrollIndex) { _, target in
            guard let target, !plan.groups.isEmpty else { return }
            let clamped = min(max(0, target), plan.groups.count - 1)
            let targetScrollID = Self.windowGroupScrollID(for: plan.groups[clamped].id)
            withAnimation(VeilMotion.panel) {
              groupScrollProxy.scrollTo(targetScrollID, anchor: .leading)
            }
            pendingGroupScrollIndex = nil
          }
          .onChange(of: pendingPrimaryScrollIndex) { _, target in
            guard let target, let firstGroup = plan.groups.first, !firstGroup.windows.isEmpty else { return }
            let clamped = min(max(0, target), firstGroup.windows.count - 1)
            let targetTile = firstGroup.windows[clamped]
            let targetScrollID = targetTile.isStackCard
              ? "runningWindowStack_\(targetTile.groupID)"
              : "runningWindowTile_\(targetTile.id)"
            withAnimation(VeilMotion.panel) {
              groupScrollProxy.scrollTo(targetScrollID, anchor: .leading)
            }
            pendingPrimaryScrollIndex = nil
          }
        }
      }
    }
  }

  // MARK: - `.trailing` Column 1: Flat 2-Column Windows Grid Directly on Pure-Black Panel (NO Group Shell)

  private func trailingFlatWindowsColumn(
    spec: AppLibraryLayoutSpec,
    groups: [AppWindowGroup],
    isSearching: Bool,
    columnWidth: CGFloat,
    bottomPad: CGFloat,
    hostKey: String,
    thumbnailRefreshToken: Int
  ) -> some View {
    let colCount = max(1, spec.landscapeWindowGridColumns)
    let gridGap = spec.landscapeWindowGridGap
    let rowSpacing: CGFloat = spec.isCompactLandscapeWidth
      ? 10
      : (spec.isPadLayout ? AppLibraryLayoutSpec.padLandscapeWindowRowSpacing : gridGap)
    let rawTileWidth = floor((columnWidth - gridGap * CGFloat(colCount - 1)) / CGFloat(colCount))
    let tileWidth: CGFloat = if spec.isCompactLandscapeWidth {
      max(72, rawTileWidth)
    } else if spec.isPadLayout {
      max(120, rawTileWidth)
    } else {
      max(AppLibraryLayoutSpec.landscapeWindowCardWidth, rawTileWidth)
    }
    let tileHeight = (tileWidth / spec.landscapeWindowAspectRatio).rounded()
    let cardCornerRadius = spec.landscapeWindowCornerRadius
    let titleGap: CGFloat = spec.isCompactLandscapeWidth ? 4 : AppLibraryWindowCardSpec.cardToTitleSpacing
    let windowColumns = Array(
      repeating: GridItem(.fixed(tileWidth), spacing: gridGap, alignment: .top),
      count: colCount
    )

    let threshold = DrawerWindowReflowPlanner.defaultStackThreshold
    let segments: [LandscapeWindowGridSegment] = {
      var result: [LandscapeWindowGridSegment] = []
      var pendingFlat: [LandscapeWindowGridItem] = []

      func flushPendingFlat() {
        guard !pendingFlat.isEmpty else { return }
        let segmentID = "flat_\(result.count)_\(pendingFlat.first?.id ?? "")"
        result.append(.flat(id: segmentID, items: pendingFlat))
        pendingFlat.removeAll(keepingCapacity: true)
      }

      for group in groups {
        if !isSearching, group.windows.count > threshold, expandedStackGroupIDs.contains(group.id) {
          flushPendingFlat()
          result.append(.expandedGroup(group))
        } else if !isSearching, group.windows.count > threshold {
          pendingFlat.append(.stack(group: group, overflow: group.windows))
        } else {
          for item in group.windows {
            pendingFlat.append(.window(item))
          }
        }
      }
      flushPendingFlat()
      return result
    }()

    return VStack(alignment: .leading, spacing: 6) {
      Text("窗口")
        .font(.system(size: AppLibraryLayoutSpec.landscapeSectionHeaderFontSize, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.65))
        .accessibilityIdentifier("libraryWindowsSectionHeader")

      if segments.isEmpty {
        VStack(spacing: 6) {
          Image(systemName: "macwindow")
            .font(.system(size: 20))
            .foregroundStyle(Color.white.opacity(0.38))
          Text(searchText.isEmpty ? "暂无打开窗口" : "无匹配窗口")
            .font(.system(size: 12.5))
            .foregroundStyle(Color.white.opacity(0.54))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView(.vertical, showsIndicators: false) {
          let segmentStaggerBases: [Int] = {
            var bases: [Int] = []
            bases.reserveCapacity(segments.count)
            var running = 0
            for seg in segments {
              bases.append(running)
              switch seg {
              case .flat(_, let items): running += items.count
              case .expandedGroup(let group): running += group.windows.count
              }
            }
            return bases
          }()

          LazyVStack(alignment: .leading, spacing: rowSpacing + 2) {
            ForEach(Array(segments.enumerated()), id: \.element.id) { segIdx, segment in
              let segmentBaseIndex = segmentStaggerBases[segIdx]
              switch segment {
              case .flat(_, let items):
                LazyVGrid(columns: windowColumns, alignment: .leading, spacing: rowSpacing) {
                  ForEach(Array(items.enumerated()), id: \.element.id) { itemIdx, entry in
                    switch entry {
                    case .window(let winItem):
                      WindowThumbnailTileView(
                        winItem: winItem,
                        hostKey: hostKey,
                        iconCache: session.iconCache,
                        thumbnailRefreshToken: thumbnailRefreshToken,
                        isPendingClose: session.pendingClosingWindowIDs.contains(winItem.id),
                        tileWidth: tileWidth,
                        cardHeight: tileHeight,
                        cornerRadius: cardCornerRadius,
                        titleSpacing: titleGap,
                        namespace: windowReflowNamespace,
                        onSelect: { win in
                          HapticFeedback.shared.impact(.light)
                          emitWindowSelectionTransition(window: win, cardRectInGlobal: nil)
                        },
                        onSelectWithRect: { win, rect in
                          HapticFeedback.shared.impact(.light)
                          emitWindowSelectionTransition(window: win, cardRectInGlobal: rect)
                        },
                        onClose: { item in
                          session.closeWindow(item)
                        }
                      )
                      .modifier(StaggeredWindowCardModifier(isVisible: windowWaveVisible, index: segmentBaseIndex + itemIdx))
                      .id("landscapeFlatWindow_\(winItem.id)")

                    case .stack(let group, let overflow):
                      WindowStackTileView(
                        group: group,
                        overflow: overflow,
                        hostKey: hostKey,
                        iconCache: session.iconCache,
                        thumbnailRefreshToken: thumbnailRefreshToken,
                        tileWidth: tileWidth,
                        cardHeight: tileHeight,
                        cornerRadius: cardCornerRadius,
                        titleSpacing: titleGap,
                        titleText: group.appName,
                        activeAccentColor: activeAccentColor,
                        namespace: windowReflowNamespace,
                        onExpand: {
                          HapticFeedback.shared.impact(.light)
                          withAnimation(DrawerSettledRowController.stackExpandSpring) {
                            _ = expandedStackGroupIDs.insert(group.id)
                          }
                        }
                      )
                      .modifier(StaggeredWindowCardModifier(isVisible: windowWaveVisible, index: segmentBaseIndex + itemIdx))
                      .transition(.identity)
                      .id("landscapeFlatStack_\(group.id)")
                    }
                  }
                }

              case .expandedGroup(let group):
                VStack(alignment: .leading, spacing: 6) {
                  HStack(spacing: 6) {
                    CachedAppIconView(
                      path: group.appPath ?? "",
                      hostKey: hostKey,
                      iconCache: session.iconCache,
                      size: 16,
                      cornerRadius: 4,
                      fallbackGlyph: String(group.appName.prefix(1))
                    )

                    Text(group.appName)
                      .font(.system(size: 12.5, weight: .semibold))
                      .foregroundStyle(.white)
                      .lineLimit(1)

                    Text("\(group.windowCount)")
                      .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                      .foregroundStyle(Color.white.opacity(0.48))

                    Spacer(minLength: 4)

                    WindowStackCollapseButton {
                      HapticFeedback.shared.impact(.light)
                      withAnimation(DrawerSettledRowController.stackExpandSpring) {
                        _ = expandedStackGroupIDs.remove(group.id)
                      }
                    }
                    .accessibilityIdentifier("collapseWindowStack_\(group.appName)")
                  }
                  .frame(height: 20)

                  LazyVGrid(columns: windowColumns, alignment: .leading, spacing: rowSpacing) {
                    ForEach(Array(group.windows.enumerated()), id: \.element.id) { itemIdx, winItem in
                      let tile = WindowThumbnailTileView(
                        winItem: winItem,
                        hostKey: hostKey,
                        iconCache: session.iconCache,
                        thumbnailRefreshToken: thumbnailRefreshToken,
                        isPendingClose: session.pendingClosingWindowIDs.contains(winItem.id),
                        tileWidth: tileWidth,
                        cardHeight: tileHeight,
                        cornerRadius: cardCornerRadius,
                        titleSpacing: titleGap,
                        namespace: itemIdx < 3 ? windowReflowNamespace : nil,
                        isExpandedStackMember: itemIdx < 3,
                        onSelect: { win in
                          HapticFeedback.shared.impact(.light)
                          emitWindowSelectionTransition(window: win, cardRectInGlobal: nil)
                        },
                        onSelectWithRect: { win, rect in
                          HapticFeedback.shared.impact(.light)
                          emitWindowSelectionTransition(window: win, cardRectInGlobal: rect)
                        },
                        onClose: { item in
                          session.closeWindow(item)
                        }
                      )
                      .modifier(StaggeredWindowCardModifier(isVisible: windowWaveVisible, index: segmentBaseIndex + itemIdx))

                      if itemIdx >= 3 {
                        SelfStaggeredAppearingTile(index: itemIdx - 3, offsetX: 0, offsetY: 8) {
                          tile
                        }
                        .zIndex(Double(max(1, group.windows.count - itemIdx)))
                        .transition(
                          .asymmetric(
                            insertion: .identity,
                            removal: .opacity
                              .combined(with: .scale(scale: 0.92, anchor: .top))
                              .animation(.easeOut(duration: 0.14))
                          )
                        )
                        .id("landscapeFlatWindow_\(winItem.id)")
                      } else {
                        tile
                          .zIndex(Double(max(1, group.windows.count - itemIdx)))
                          .transition(.identity)
                          .id("landscapeFlatWindow_\(winItem.id)")
                      }
                    }
                  }
                }
              }
            }
          }
          .animation(DrawerSettledRowController.stackExpandSpring, value: expandedStackGroupIDs)
          .animation(reflowSpring, value: groups.flatMap(\.windows).map(\.id))
          .padding(.top, 2)
          .padding(.bottom, bottomPad)
        }
      }
    }
    .frame(width: spec.isPadLayout ? columnWidth : nil, alignment: .topLeading)
  }

  // MARK: - Portrait Section 2: Official Dock (`77pt` height, `20pt` radius, `14pt` side pad, `11pt` gap, Exact 6 Icons, Zero 7th Bleed)

  private func portraitDockSection(
    dockApps: [DockApp],
    containerWidth: CGFloat,
    isPadLayout: Bool = false,
    hostKey: String
  ) -> some View {
    let sidePad = AppLibraryLayoutSpec.portraitDockHorizontalPadding
    let innerViewport = AppLibraryLayoutSpec.portraitDockInnerViewportWidth(containerWidth: containerWidth)
    let iconSize = AppLibraryLayoutSpec.portraitDockIconSize(containerWidth: containerWidth)
    let resolvedSpacing = AppLibraryLayoutSpec.portraitDockResolvedSpacing(containerWidth: containerWidth, isPad: isPadLayout)
    let trailingBadgeAllowance: CGFloat = 4
    let iconCorner = (iconSize * 0.23).rounded()
    let controlHeight = iconSize + 10

    return VStack(alignment: .leading, spacing: 8) {
      Text("程序坞")
        .font(.system(size: 14.5, weight: .semibold))
        .foregroundStyle(sectionHeaderColor)
        .accessibilityIdentifier("libraryDockSectionHeader")

      ScrollViewReader { dockScrollProxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: resolvedSpacing) {
            ForEach(dockApps) { app in
              DockLaunchRectCaptureSlot(
                appPath: app.path,
                appName: app.name,
                hostKey: hostKey,
                badge: app.badge,
                isRunning: app.isRunning,
                iconSize: iconSize,
                cornerRadius: iconCorner,
                session: session
              ) { rect in
                emitAppLaunchTransition(appPath: app.path, appName: app.name, sourceRectInGlobal: rect)
              }
              .frame(width: iconSize, height: controlHeight)
              .id("dockScrollItem_\(app.path)")
            }
          }
          .animation(.smooth(duration: 0.30, extraBounce: 0), value: dockApps.map(\.id))
          .scrollTargetLayout()
          .frame(minHeight: AppLibraryLayoutSpec.portraitDockContainerHeight)
        }
        .contentMargins(.trailing, trailingBadgeAllowance, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .frame(
          width: innerViewport + trailingBadgeAllowance,
          height: AppLibraryLayoutSpec.portraitDockContainerHeight
        )
        .clipped()
        .padding(.leading, sidePad)
        .padding(.trailing, max(0, sidePad - trailingBadgeAllowance))
        .onChange(of: pendingDockScrollPath) { _, targetPath in
          guard let targetPath else { return }
          withAnimation(VeilMotion.panel) {
            dockScrollProxy.scrollTo("dockScrollItem_\(targetPath)", anchor: .leading)
          }
          pendingDockScrollPath = nil
        }
      }
      .frame(width: containerWidth, height: AppLibraryLayoutSpec.portraitDockContainerHeight, alignment: .leading)
      .background(
        Color.white.opacity(0.08),
        in: RoundedRectangle(cornerRadius: AppLibraryLayoutSpec.portraitDockCornerRadius, style: .continuous)
      )
    }
  }

  // MARK: - `.trailing` Column 2: Borderless Dark-Grey Vertical 2-Column Dock Capsule (Running Dots ONLY, Zero Pagination Dots)

  private func landscapeVerticalDockColumn(
    spec: AppLibraryLayoutSpec,
    dockApps: [DockApp],
    columnWidth: CGFloat,
    dockGridColumns: Int,
    availableBodyHeight: CGFloat,
    hostKey: String
  ) -> some View {
    let bodyHeight = max(110, availableBodyHeight)
    let cols = max(1, dockGridColumns)
    let baseGap = AppLibraryLayoutSpec.landscapeDockIconSpacing
    let targetIcon = spec.landscapeDockTargetIconSize
    let computedIconSize: CGFloat
    let sidePad: CGFloat
    let colGap: CGFloat
    let slotHeight: CGFloat
    let rowSpacing: CGFloat
    let verticalPad: CGFloat

    if spec.isPadLayout {
      colGap = spec.landscapeDockHorizontalSpacing
      let targetSidePad = spec.landscapeDockHorizontalPadding
      computedIconSize = min(
        targetIcon,
        max(40, floor((columnWidth - targetSidePad * 2 - colGap * CGFloat(max(0, cols - 1))) / CGFloat(cols)))
      )
      sidePad = max(12, floor((columnWidth - computedIconSize * CGFloat(cols) - colGap * CGFloat(max(0, cols - 1))) * 0.5))
      slotHeight = computedIconSize + 10
      rowSpacing = spec.landscapeDockVerticalSpacing
      verticalPad = 14
    } else {
      computedIconSize = if cols >= 2 {
        min(
          targetIcon,
          max(40, floor((columnWidth - 18 - baseGap) * 0.5))
        )
      } else {
        min(targetIcon, max(42, columnWidth - 16))
      }
      sidePad = cols >= 2
        ? max(8, min(14, floor((columnWidth - computedIconSize * 2 - baseGap) * 0.45)))
        : max(8, floor((columnWidth - computedIconSize) * 0.5))
      colGap = cols >= 2
        ? max(baseGap, columnWidth - sidePad * 2 - computedIconSize * 2)
        : baseGap
      slotHeight = computedIconSize + 8
      rowSpacing = spec.isCompactLandscapeWidth ? 12 : (baseGap + 4)
      verticalPad = 12
    }

    let gridCols = Array(
      repeating: GridItem(.fixed(computedIconSize), spacing: colGap, alignment: .center),
      count: cols
    )
    let capsuleCorner = spec.landscapeDockCapsuleCornerRadius

    return VStack(alignment: .leading, spacing: 6) {
      Text("程序坞")
        .font(.system(size: AppLibraryLayoutSpec.landscapeSectionHeaderFontSize, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.65))
        .accessibilityIdentifier("libraryDockSectionHeader")

      ScrollView(.vertical, showsIndicators: false) {
        LazyVGrid(columns: gridCols, spacing: rowSpacing) {
          ForEach(dockApps) { app in
            DockLaunchRectCaptureSlot(
              appPath: app.path,
              appName: app.name,
              hostKey: hostKey,
              badge: app.badge,
              isRunning: app.isRunning,
              iconSize: computedIconSize,
              cornerRadius: spec.landscapeDockResolvedIconCornerRadius,
              session: session
            ) { rect in
              emitAppLaunchTransition(appPath: app.path, appName: app.name, sourceRectInGlobal: rect)
            }
            .frame(width: computedIconSize, height: slotHeight)
            .id("landscapeDockScrollItem_\(app.path)")
          }
        }
        .animation(.smooth(duration: 0.30, extraBounce: 0), value: dockApps.map(\.id))
        .padding(.horizontal, sidePad)
        .padding(.vertical, verticalPad)
      }
      .frame(width: columnWidth, height: bodyHeight)
      .background(
        Color(white: 0.11),
        in: RoundedRectangle(cornerRadius: capsuleCorner, style: .continuous)
      )
    }
  }

  // MARK: - Section 3 / Column 3: All Apps Grid (`4` cols `60pt` Portrait, `3` cols iPhone Landscape, `4-8` cols iPad Landscape)

  private func landscapeAllAppsColumn(
    apps: [AppLibraryItem],
    columns: [GridItem],
    columnsCount: Int,
    pageSize: Int,
    iconSize: CGFloat,
    iconCornerRadius: CGFloat,
    titleFontSize: CGFloat = AppLibraryLayoutSpec.landscapeAllAppsTitleFontSize,
    rowSpacing: CGFloat,
    gridAlignment: HorizontalAlignment = .center,
    bottomPad: CGFloat,
    hostKey: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(runningOnly ? "运行中的应用" : "全部应用")
        .font(.system(size: AppLibraryLayoutSpec.landscapeSectionHeaderFontSize, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.65))
        .accessibilityIdentifier("libraryAllAppsSectionHeader")

      ScrollView(.vertical, showsIndicators: false) {
        allAppsGridBody(
          apps: apps,
          columns: columns,
          columnsCount: columnsCount,
          pageSize: pageSize,
          iconSize: iconSize,
          iconCornerRadius: iconCornerRadius,
          titleFontSize: titleFontSize,
          rowSpacing: rowSpacing,
          gridAlignment: gridAlignment,
          hostKey: hostKey
        )
        .padding(.top, 2)
        .padding(.bottom, bottomPad)
      }
      .scrollDismissesKeyboard(.interactively)
    }
  }

  private func allAppsSection(
    apps: [AppLibraryItem],
    columns: [GridItem],
    columnsCount: Int,
    pageSize: Int,
    iconSize: CGFloat,
    iconCornerRadius: CGFloat,
    titleFontSize: CGFloat,
    rowSpacing: CGFloat,
    gridAlignment: HorizontalAlignment = .center,
    hostKey: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(runningOnly ? "运行中的应用" : "全部应用")
        .font(.system(size: 14.5, weight: .semibold))
        .foregroundStyle(sectionHeaderColor)
        .accessibilityIdentifier("libraryAllAppsSectionHeader")

      allAppsGridBody(
        apps: apps,
        columns: columns,
        columnsCount: columnsCount,
        pageSize: pageSize,
        iconSize: iconSize,
        iconCornerRadius: iconCornerRadius,
        titleFontSize: titleFontSize,
        rowSpacing: rowSpacing,
        gridAlignment: gridAlignment,
        hostKey: hostKey
      )
    }
  }

  @ViewBuilder
  private func allAppsGridBody(
    apps: [AppLibraryItem],
    columns: [GridItem],
    columnsCount: Int,
    pageSize: Int,
    iconSize: CGFloat,
    iconCornerRadius: CGFloat,
    titleFontSize: CGFloat,
    rowSpacing: CGFloat,
    gridAlignment: HorizontalAlignment = .center,
    hostKey: String
  ) -> some View {
    if session.launcher == nil {
      VStack(spacing: 12) {
        LazyVGrid(columns: columns, alignment: gridAlignment, spacing: rowSpacing) {
          ForEach(0..<(columnsCount * 3), id: \.self) { _ in
            VStack(spacing: 6) {
              RoundedRectangle(cornerRadius: iconCornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.10))
                .frame(width: iconSize, height: iconSize)
              RoundedRectangle(cornerRadius: 3)
                .fill(Color.white.opacity(0.08))
                .frame(width: 40, height: 8)
            }
          }
        }
        Text("正在同步宿主 App 资源库…")
          .font(.system(size: 12))
          .foregroundStyle(Color.white.opacity(0.6))
      }
    } else if apps.isEmpty {
      VStack(spacing: 8) {
        Image(systemName: runningOnly ? "app.dashed" : "magnifyingglass")
          .font(.system(size: 22))
          .foregroundStyle(Color.white.opacity(0.45))
        Text(emptyStateText)
          .font(.system(size: 13))
          .foregroundStyle(Color.white.opacity(0.64))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 24)
    } else {
      LazyVGrid(columns: columns, alignment: gridAlignment, spacing: rowSpacing) {
        ForEach(Array(apps.enumerated()), id: \.element.id) { index, item in
          appGridCell(
            item,
            iconSize: iconSize,
            cornerRadius: iconCornerRadius,
            titleFontSize: titleFontSize,
            hostKey: hostKey
          )
          .id(item.id)
          .onAppear {
            schedulePrefetchIfNeeded(
              visibleIndex: index,
              apps: apps,
              columnsCount: columnsCount,
              pageSize: pageSize,
              hostKey: hostKey
            )
          }
        }
      }
      .animation(.smooth(duration: 0.30, extraBounce: 0), value: apps.map(\.id))
    }
  }

  private func appGridCell(
    _ item: AppLibraryItem,
    iconSize: CGFloat,
    cornerRadius: CGFloat,
    titleFontSize: CGFloat,
    hostKey: String
  ) -> some View {
    AppLibraryGridIconButton(
      item: item,
      hostKey: hostKey,
      iconCache: session.iconCache,
      iconSize: iconSize,
      cornerRadius: cornerRadius,
      titleFontSize: titleFontSize
    ) { rect in
      HapticFeedback.shared.impact(.light)
      emitAppLaunchTransition(appPath: item.path, appName: item.name, sourceRectInGlobal: rect)
    }
  }

  private func emitWindowSelectionTransition(window: LauncherWindow, cardRectInGlobal: CGRect?) {
    let resolvedName = window.appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? "窗口"
      : window.appName
    let thumb = session.iconCache.cachedOrImmediateWindowThumbnail(for: window.id)
    let icon: UIImage? = if let path = window.appPath, !path.isEmpty {
      session.iconCache.cachedImageMemoryOnly(forPath: path, hostKey: session.activeHostKey ?? "")
    } else {
      nil
    }
    let validRect: CGRect? = if let rect = cardRectInGlobal, rect.width > 10, rect.height > 10 {
      rect
    } else {
      nil
    }
    onLaunchTransitionIntent?(
      WindowLaunchTransitionIntent(
        appName: resolvedName,
        appPath: window.appPath,
        windowID: window.id,
        thumbnailImage: thumb,
        sourceRectInWindow: validRect,
        appIconImage: icon
      )
    )
    session.showWindow(id: window.id, pid: window.pid, appPath: window.appPath, displayName: window.appName)
    closeSheetAfterLaunchIfAccepted()
  }

  private func emitAppLaunchTransition(appPath: String, appName: String, sourceRectInGlobal: CGRect?) {
    let existingWindow = session.launcher?.windows.first(where: { $0.appPath == appPath })
    let thumb = existingWindow.flatMap { session.iconCache.cachedOrImmediateWindowThumbnail(for: $0.id) }
    let icon = session.iconCache.cachedImageMemoryOnly(forPath: appPath, hostKey: session.activeHostKey ?? "")
    let validRect: CGRect? = if let rect = sourceRectInGlobal, rect.width > 10, rect.height > 10 {
      rect
    } else {
      nil
    }
    onLaunchTransitionIntent?(
      WindowLaunchTransitionIntent(
        appName: appName,
        appPath: appPath,
        windowID: existingWindow?.id,
        thumbnailImage: thumb,
        sourceRectInWindow: validRect,
        appIconImage: icon
      )
    )
    session.openApp(path: appPath, displayName: appName)
    closeSheetAfterLaunchIfAccepted()
  }

  private var landscapeTopPushInSearchBar: some View {
    HStack(spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 14.5, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.62))

        TextField("搜索应用和窗口", text: searchTextBinding)
          .font(.system(size: 14.5))
          .foregroundStyle(.white)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .focused($isLandscapeSearchFocused)
          .accessibilityIdentifier("librarySearchField")

        if !searchText.isEmpty {
          Button {
            HapticFeedback.shared.impact(.light)
            withAnimation(VeilMotion.clearButton) {
              searchText = ""
            }
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: 14.5))
              .foregroundStyle(Color.white.opacity(0.55))
          }
          .buttonStyle(.veilCompactIcon)
          .transition(.scale(scale: 0.72).combined(with: .opacity))
          .accessibilityIdentifier("clearLibrarySearchButton")
        }
      }
      .padding(.horizontal, 12)
      .frame(height: 36)
      .background(Color.white.opacity(0.12), in: Capsule())
      .animation(VeilMotion.clearButton, value: searchText.isEmpty)

      Button("取消") {
        searchText = ""
        isLandscapeSearchFocused = false
        withAnimation(VeilMotion.dismiss) {
          isLandscapeSearchActive = false
        }
      }
      .font(.system(size: 13.5, weight: .medium))
      .foregroundStyle(Color.white.opacity(0.85))
      .buttonStyle(.veilControl)
      .accessibilityIdentifier("cancelLandscapeSearchButton")
    }
  }

  // MARK: - Portrait Toast Overlay

  @ViewBuilder
  private func drawerPopoverAndToastOverlay(
    isLandscape: Bool,
    proxySize: CGSize,
    resolvedTopSafe: CGFloat,
    resolvedBottomSafe: CGFloat,
    isFullScreenToast: Bool
  ) -> some View {
    ZStack {
      if !isLandscape, let toastMessage, !toastMessage.isEmpty {
        VStack {
          Label(toastMessage, systemImage: toastSymbol)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .systemGlassCapsule(interactive: false)
            .padding(.top, isFullScreenToast ? max(64, resolvedTopSafe + 10) : 14)
            .accessibilityIdentifier("drawerToastBanner")
          Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .transition(.opacity.combined(with: .scale(0.98)))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Skeleton Lifecycle (`300ms` Minimum Hold, `3s` Retry Fallback, `0.18s` Opacity Cross-Fade)

  private func startSkeletonLoadingCycle(triggerFetch: Bool) {
    withAnimation(.easeInOut(duration: DrawerSkeletonVisualSpec.crossFadeDuration)) {
      skeletonMachine.beginLoading(now: .now)
    }
    skeletonCycleID = UUID()
    if triggerFetch {
      session.fetchLauncher()
    }
  }

  private func scheduleSkeletonRevealIfReady() {
    guard session.launcher != nil else { return }
    guard let remaining = skeletonMachine.remainingHoldBeforeReveal(hasData: true, now: .now) else { return }
    if remaining <= .zero {
      if skeletonMachine.phase != .content {
        withAnimation(.easeInOut(duration: DrawerSkeletonVisualSpec.crossFadeDuration)) {
          skeletonMachine.revealContent()
        }
      }
      return
    }
    let capturedCycle = skeletonCycleID
    Task { @MainActor in
      try? await Task.sleep(for: remaining)
      guard !Task.isCancelled, skeletonCycleID == capturedCycle, session.launcher != nil else { return }
      withAnimation(.easeInOut(duration: DrawerSkeletonVisualSpec.crossFadeDuration)) {
        skeletonMachine.revealContent()
      }
    }
  }

  private func portraitIsomorphicSkeletonView(
    spec: AppLibraryLayoutSpec,
    innerWidth: CGFloat,
    horizontalPadding: CGFloat,
    bottomClearance: CGFloat
  ) -> some View {
    let viewportWidth = innerWidth + horizontalPadding * 2
    let dockSquareSize = AppLibraryLayoutSpec.portraitDockIconSize(containerWidth: innerWidth)
    let dockCount = spec.isPadLayout
      ? AppLibraryLayoutSpec.portraitDockResolvedPageSize(containerWidth: innerWidth, isPad: true)
      : DrawerSkeletonVisualSpec.dockSkeletonSquareCount
    let dockSpacing = AppLibraryLayoutSpec.portraitDockResolvedSpacing(containerWidth: innerWidth, isPad: spec.isPadLayout)
    let cardHeight: CGFloat = AppLibraryLayoutSpec.portraitWindowThumbHeight
    let cardWidth: CGFloat = (cardHeight * AppLibraryWindowCardSpec.aspectRatio * 2.0).rounded() * 0.5
    let usePadPortraitGrid = spec.isPadLayout && spec.portraitAllAppsCellWidth > 0
    let appColsCount = spec.isPadLayout ? spec.allAppsColumns : DrawerSkeletonVisualSpec.allAppsSkeletonColumns
    let appCols = Array(
      repeating: GridItem(
        usePadPortraitGrid ? .fixed(spec.portraitAllAppsCellWidth) : .flexible(),
        spacing: AppLibraryLayoutSpec.padPortraitAllAppsSpacing,
        alignment: .top
      ),
      count: appColsCount
    )
    let appGridAlignment: HorizontalAlignment = usePadPortraitGrid ? .leading : .center

    return ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        // 1. Isomorphic Windows Skeleton: 2 lanes (3 App groups total), each with 20pt square + 60x14 bar + 3 x (16:10, 94pt tall, 12pt radius) cards
        VStack(alignment: .leading, spacing: 8) {
          Text("窗口")
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(sectionHeaderColor)
            .padding(.horizontal, horizontalPadding)

          ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
              skeletonWindowGroupCard(cardWidth: cardWidth, cardHeight: cardHeight, cardCount: 3)

              if activeWindowRows >= 2 {
                HStack(spacing: AppLibraryLayoutSpec.portraitWindowGroupSpacing) {
                  skeletonWindowGroupCard(cardWidth: cardWidth, cardHeight: cardHeight, cardCount: 1)
                  skeletonWindowGroupCard(cardWidth: cardWidth, cardHeight: cardHeight, cardCount: 2)
                }
              }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 1)
          }
          .scrollDisabled(true)
          .frame(width: viewportWidth, alignment: .leading)
          .clipped()
        }

        // 2. Isomorphic Dock Skeleton: 6 x rounded-12 squares (or adaptive count on iPad portrait) inside 77pt rounded-20 container
        VStack(alignment: .leading, spacing: 8) {
          Text("程序坞")
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(sectionHeaderColor)

          HStack(spacing: dockSpacing) {
            ForEach(0..<dockCount, id: \.self) { _ in
              SkeletonBoneView(cornerRadius: DrawerSkeletonVisualSpec.dockSquareCornerRadius)
                .frame(width: dockSquareSize, height: dockSquareSize)
            }
          }
          .padding(.horizontal, AppLibraryLayoutSpec.portraitDockHorizontalPadding)
          .frame(width: innerWidth, height: AppLibraryLayoutSpec.portraitDockContainerHeight, alignment: .leading)
          .background(
            Color.white.opacity(0.05),
            in: RoundedRectangle(cornerRadius: AppLibraryLayoutSpec.portraitDockCornerRadius, style: .continuous)
          )
        }
        .padding(.horizontal, horizontalPadding)

        // 3. Isomorphic All Apps Skeleton: 4 cols x 2 rows on iPhone (or adaptive cols on iPad portrait) of 60pt rounded-14 squares + 11pt grey title bars
        VStack(alignment: .leading, spacing: 10) {
          Text("全部应用")
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(sectionHeaderColor)

          LazyVGrid(columns: appCols, alignment: appGridAlignment, spacing: 13) {
            ForEach(
              0..<(appColsCount * DrawerSkeletonVisualSpec.allAppsSkeletonRows),
              id: \.self
            ) { idx in
              VStack(spacing: 5) {
                SkeletonBoneView(cornerRadius: DrawerSkeletonVisualSpec.appIconCornerRadius)
                  .frame(
                    width: AppLibraryLayoutSpec.portraitAllAppsIconSize,
                    height: AppLibraryLayoutSpec.portraitAllAppsIconSize
                  )
                SkeletonBoneView(cornerRadius: 3.5)
                  .frame(width: 44, height: 11)
              }
              .accessibilityElement(children: .contain)
              .accessibilityIdentifier("skeletonAllAppsItem_\(idx)")
            }
          }
        }
        .padding(.horizontal, horizontalPadding)
      }
      .frame(width: viewportWidth, alignment: .leading)
      .padding(.top, 2)
      .padding(.bottom, bottomClearance)
    }
    .scrollDisabled(true)
    .frame(width: viewportWidth, alignment: .topLeading)
    .clipped()
    .accessibilityIdentifier("drawerIsomorphicSkeleton")
  }

  private func skeletonWindowGroupCard(cardWidth: CGFloat, cardHeight: CGFloat, cardCount: Int) -> some View {
    VStack(alignment: .leading, spacing: DrawerWindowReflowPlanner.headerToTilesSpacing) {
      HStack(spacing: 7) {
        SkeletonBoneView(cornerRadius: 5)
          .frame(width: 20, height: 20)
        SkeletonBoneView(cornerRadius: 4)
          .frame(width: 60, height: 14)
      }

      HStack(spacing: AppLibraryLayoutSpec.portraitWindowCardSpacing) {
        ForEach(0..<cardCount, id: \.self) { _ in
          VStack(alignment: .leading, spacing: AppLibraryWindowCardSpec.cardToTitleSpacing) {
            SkeletonBoneView(cornerRadius: DrawerSkeletonVisualSpec.windowCardCornerRadius)
              .frame(width: cardWidth, height: cardHeight)
            SkeletonBoneView(cornerRadius: 3.5)
              .frame(width: 68, height: 11)
          }
        }
      }
    }
  }

  private func landscapeIsomorphicSkeletonView(
    spec: AppLibraryLayoutSpec,
    availableDockHeight: CGFloat,
    appIconSize: CGFloat
  ) -> some View {
    let winColCount = max(1, spec.landscapeWindowGridColumns)
    let winGap = spec.landscapeWindowGridGap
    let winRowSpacing: CGFloat = spec.isCompactLandscapeWidth
      ? 10
      : (spec.isPadLayout ? AppLibraryLayoutSpec.padLandscapeWindowRowSpacing : 10)
    let rawTileW = floor((spec.landscapeWindowsColumnWidth - winGap * CGFloat(winColCount - 1)) / CGFloat(winColCount))
    let tileW = spec.isPadLayout ? max(120, rawTileW) : max(72, rawTileW)
    let tileH = max(60, (tileW / spec.landscapeWindowAspectRatio).rounded())
    let winCols = Array(
      repeating: GridItem(.fixed(tileW), spacing: winGap, alignment: .top),
      count: winColCount
    )
    let winSkeletonCount = max(6, winColCount * 3)

    let dockColsCount = max(1, spec.landscapeDockGridColumns)
    let dockSidePad: CGFloat = spec.isPadLayout ? spec.landscapeDockHorizontalPadding : 10
    let dockGap: CGFloat = spec.isPadLayout ? spec.landscapeDockHorizontalSpacing : 8
    let dockRowSpacing: CGFloat = spec.isPadLayout ? spec.landscapeDockVerticalSpacing : 12
    let dockVerticalPad: CGFloat = spec.isPadLayout ? 14 : 12
    let dockSquareSize: CGFloat = if spec.isPadLayout {
      min(
        spec.landscapeDockTargetIconSize,
        max(40, floor((spec.landscapeDockColumnWidth - dockSidePad * 2 - dockGap * CGFloat(max(0, dockColsCount - 1))) / CGFloat(dockColsCount)))
      )
    } else if dockColsCount >= 2 {
      min(spec.landscapeDockTargetIconSize, max(24, floor((spec.landscapeDockColumnWidth - dockSidePad * 2 - dockGap) * 0.5)))
    } else {
      min(spec.landscapeDockTargetIconSize, max(24, spec.landscapeDockColumnWidth - dockSidePad * 2))
    }
    let dockCols = Array(
      repeating: GridItem(
        spec.isPadLayout ? .fixed(dockSquareSize) : .flexible(),
        spacing: dockGap,
        alignment: .center
      ),
      count: dockColsCount
    )
    let usePadLandscapeAppGrid = spec.isPadLayout && spec.landscapeAllAppsCellWidth > 0
    let appCols = Array(
      repeating: GridItem(
        usePadLandscapeAppGrid ? .fixed(spec.landscapeAllAppsCellWidth) : .flexible(),
        spacing: spec.landscapeAllAppsResolvedSpacing,
        alignment: .top
      ),
      count: spec.allAppsColumns
    )
    let appRowSpacing: CGFloat = spec.isPadLayout ? spec.landscapeAllAppsRowSpacing : 12
    let appGridAlignment: HorizontalAlignment = usePadLandscapeAppGrid ? .leading : .center
    let totalWidth = spec.landscapeWindowsColumnWidth
      + spec.landscapeDockColumnWidth
      + spec.landscapeAllAppsColumnWidth
      + spec.landscapeColumnSpacingResolved * 2

    return HStack(alignment: .top, spacing: spec.landscapeColumnSpacingResolved) {
      VStack(alignment: .leading, spacing: 6) {
        Text("窗口")
          .font(.system(size: AppLibraryLayoutSpec.landscapeSectionHeaderFontSize, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.65))

        ScrollView(.vertical, showsIndicators: false) {
          LazyVGrid(columns: winCols, alignment: .leading, spacing: winRowSpacing) {
            ForEach(0..<winSkeletonCount, id: \.self) { _ in
              VStack(alignment: .leading, spacing: 4) {
                SkeletonBoneView(cornerRadius: spec.landscapeWindowCornerRadius)
                  .frame(width: tileW, height: tileH)
                SkeletonBoneView(cornerRadius: 3.5)
                  .frame(width: min(68, tileW * 0.72), height: 10)
              }
            }
          }
          .padding(.top, 2)
        }
        .scrollDisabled(true)
      }
      .frame(width: spec.landscapeWindowsColumnWidth, alignment: .topLeading)
      .clipped()

      VStack(alignment: .leading, spacing: 6) {
        Text("程序坞")
          .font(.system(size: AppLibraryLayoutSpec.landscapeSectionHeaderFontSize, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.65))

        LazyVGrid(columns: dockCols, spacing: dockRowSpacing) {
          ForEach(0..<(dockColsCount * (spec.isPadLayout ? 5 : 4)), id: \.self) { _ in
            SkeletonBoneView(
              cornerRadius: spec.isPadLayout
                ? spec.landscapeDockResolvedIconCornerRadius
                : DrawerSkeletonVisualSpec.dockSquareCornerRadius
            )
            .frame(width: dockSquareSize, height: dockSquareSize)
            .frame(height: spec.isPadLayout ? dockSquareSize + 10 : dockSquareSize, alignment: .top)
          }
        }
        .padding(.horizontal, dockSidePad)
        .padding(.vertical, dockVerticalPad)
        .frame(width: columnWidthOrFallback(spec.landscapeDockColumnWidth), height: availableDockHeight, alignment: .top)
        .clipped()
        .background(
          Color(white: 0.11),
          in: RoundedRectangle(cornerRadius: spec.landscapeDockCapsuleCornerRadius, style: .continuous)
        )
      }
      .frame(width: spec.landscapeDockColumnWidth, alignment: .topLeading)
      .clipped()

      VStack(alignment: .leading, spacing: 6) {
        Text("全部应用")
          .font(.system(size: AppLibraryLayoutSpec.landscapeSectionHeaderFontSize, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.65))

        ScrollView(.vertical, showsIndicators: false) {
          LazyVGrid(columns: appCols, alignment: appGridAlignment, spacing: appRowSpacing) {
            ForEach(0..<(spec.allAppsColumns * 3), id: \.self) { _ in
              VStack(spacing: 5) {
                SkeletonBoneView(
                  cornerRadius: spec.isPadLayout
                    ? spec.landscapeAllAppsResolvedIconCornerRadius
                    : DrawerSkeletonVisualSpec.appIconCornerRadius
                )
                .frame(width: appIconSize, height: appIconSize)
                SkeletonBoneView(cornerRadius: 3.5)
                  .frame(width: 42, height: 10)
              }
            }
          }
          .padding(.top, 2)
        }
        .scrollDisabled(true)
      }
      .frame(width: spec.landscapeAllAppsColumnWidth, alignment: .topLeading)
      .clipped()
    }
    .frame(width: totalWidth, alignment: .topLeading)
    .clipped()
    .accessibilityIdentifier("drawerIsomorphicSkeleton")
  }

  private func columnWidthOrFallback(_ width: CGFloat) -> CGFloat {
    max(60, width)
  }

  private var skeletonFailureRetryView: some View {
    VStack {
      Spacer(minLength: 48)
      Button {
        HapticFeedback.shared.impact(.light)
        startSkeletonLoadingCycle(triggerFetch: true)
      } label: {
        Text(DrawerSkeletonVisualSpec.failureRetryText)
          .font(.system(size: 14.5, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.78))
          .lineLimit(1)
          .padding(.horizontal, 18)
          .padding(.vertical, 12)
          .contentShape(Rectangle())
      }
      .buttonStyle(.veilControl)
      .accessibilityIdentifier("drawerSkeletonRetryButton")
      Spacer(minLength: 48)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Banners & Helpers

  private func errorBanner(message: String) -> some View {
    HStack(spacing: 9) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 14))
        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.34))

      Text(message)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.white)
        .lineLimit(3)

      Spacer(minLength: 4)

      if session.controller != .you {
        Button("接管") {
          session.takeControl()
          session.clearLaunchError()
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.20), in: Capsule())
        .buttonStyle(.veilControl)
      }

      Button {
        session.clearLaunchError()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 11.5, weight: .bold))
          .foregroundStyle(Color.white.opacity(0.8))
          .padding(4)
      }
      .buttonStyle(.veilCompactIcon)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background(Color(red: 0.72, green: 0.16, blue: 0.18).opacity(0.82), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.25), lineWidth: 1.0))
    .accessibilityIdentifier("libraryErrorBanner")
  }

  private func hostNoticeCard(_ notice: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "info.circle.fill")
        .font(.system(size: 13))
        .foregroundStyle(.orange)
      Text(notice)
        .font(.system(size: 12))
        .foregroundStyle(Color.white.opacity(0.85))
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.orange.opacity(0.32), lineWidth: 0.75))
  }

  private var emptyStateText: String {
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
      return "未找到匹配「\(trimmed)」的应用"
    }
    return runningOnly ? "当前没有运行中的应用" : "宿主未返回可用应用"
  }

  private func closeSheet(clearLaunchError: Bool = true) {
    if clearLaunchError {
      session.clearLaunchError()
    }
    drawerPopover = .none
    isLandscapeSearchActive = false
    isLandscapeSearchFocused = false
    if !searchText.isEmpty {
      searchText = ""
    }
    expandedStackGroupIDs.removeAll()
    isPresented = false
  }

  private func closeSheetAfterLaunchIfAccepted() {
    if case .failed = session.launchState {
      return
    }
    closeSheet(clearLaunchError: false)
  }

  private func schedulePrefetchIfNeeded(
    visibleIndex: Int,
    apps: [AppLibraryItem],
    columnsCount: Int,
    pageSize: Int,
    hostKey: String
  ) {
    let page = visibleIndex / max(1, pageSize)
    guard page != lastPrefetchedPage else { return }
    lastPrefetchedPage = page

    let start = max(0, (page + 1) * pageSize - columnsCount)
    let end = min(apps.count, start + pageSize)
    guard start < end else { return }

    let upcomingPaths = apps[start..<end].map(\.path)
    prefetchTask?.cancel()
    prefetchTask = session.iconCache.prefetchPage(paths: upcomingPaths, hostKey: hostKey)
  }

  private func resetPrefetch() {
    lastPrefetchedPage = -1
    prefetchTask?.cancel()
    prefetchTask = nil
  }

  #if DEBUG
  private func handleDebugCommand(_ cmd: String, catalog: AppLibraryCatalog) {
    if cmd == "libraryFilter:running" {
      withAnimation(VeilMotion.control) { runningOnly = true }
    } else if cmd == "libraryFilter:all" {
      withAnimation(VeilMotion.control) { runningOnly = false }
    } else if cmd.hasPrefix("librarySearch:") {
      searchText = String(cmd.dropFirst("librarySearch:".count))
    } else if cmd == "libraryToggleLandscapeSearch" {
      withAnimation(VeilMotion.control) {
        isLandscapeSearchActive.toggle()
      }
    } else if cmd == "libraryToggleControlCenter" {
      withAnimation(VeilMotion.control) {
        drawerPopover = (drawerPopover == .controlCenter) ? .none : .controlCenter
      }
    } else if cmd.hasPrefix("libraryScrollDockTo:") {
      let query = String(cmd.dropFirst("libraryScrollDockTo:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      if let match = catalog.dockApps.first(where: {
        $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
      }) {
        pendingDockScrollPath = match.path
      }
    } else if cmd.hasPrefix("libraryScrollTo:") {
      if let idx = Int(cmd.dropFirst("libraryScrollTo:".count)) {
        pendingScrollIndex = idx
      }
    } else if cmd.hasPrefix("drawerScrollPrimary:") {
      if let idx = Int(cmd.dropFirst("drawerScrollPrimary:".count)) {
        pendingPrimaryScrollIndex = idx
      }
    } else if cmd.hasPrefix("drawerScrollGroups:") {
      if let idx = Int(cmd.dropFirst("drawerScrollGroups:".count)) {
        pendingGroupScrollIndex = idx
      }
    } else if cmd == "drawerForcePlaceholder:all" {
      session.iconCache.forceRejectThumbnailsForTesting(nil)
      thumbnailRefreshToken += 1
    } else if cmd == "drawerForcePlaceholder:clear" {
      session.iconCache.clearForcedThumbnailRejectionsForTesting()
      thumbnailRefreshToken += 1
    } else if cmd.hasPrefix("drawerPullExtra:") {
      let raw = String(cmd.dropFirst("drawerPullExtra:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      if let pts = Double(raw) {
        liveMetricsBox.debugExtraPullHeight = CGFloat(pts)
        let stage = liveMetricsBox.resolveFloorStage(for: liveMetricsBox.liveSheetFraction)
        applyTargetWindowRows(
          liveMetricsBox.computeTargetRows(
            baseHeight: liveMetricsBox.liveVisibleHeight,
            stage: stage,
            previousRows: activeWindowRows
          )
        )
      }
    } else if cmd.hasPrefix("dumpDrawerMetrics:") {
      let fileName = String(cmd.dropFirst("dumpDrawerMetrics:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      let groups = catalog.filteredWindowGroups(query: searchText)
      let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      let plan = DrawerWindowReflowPlanner.plan(
        groups: groups,
        targetRows: activeWindowRows,
        stackThreshold: searching ? nil : DrawerWindowReflowPlanner.defaultStackThreshold,
        expandedGroupIDs: expandedStackGroupIDs
      )
      let ids = plan.allMatchedGeometryIDs
      let snapshot = DrawerMetricsSnapshot(
        stage: "\(currentStage)",
        liveSheetFraction: liveMetricsBox.liveSheetFraction,
        liveVisibleHeight: liveMetricsBox.liveVisibleHeight,
        effectiveDrawerHeight: liveMetricsBox.effectiveDrawerHeight,
        overLargePull: liveMetricsBox.overLargePull,
        activeWindowRows: activeWindowRows,
        effectivePlanRows: plan.effectiveRows,
        catalogBuildCount: liveMetricsBox.catalogBuildCount,
        uniqueTileIDsCount: Set(ids).count,
        totalTileIDsCount: ids.count
      )
      if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
         let data = try? JSONEncoder().encode(snapshot)
      {
        let outName = fileName.isEmpty ? "drawer-metrics.json" : fileName
        try? data.write(to: docs.appendingPathComponent(outName), options: .atomic)
      }
    } else if cmd.hasPrefix("libraryTapApp:") {
      let query = String(cmd.dropFirst("libraryTapApp:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      if let match = catalog.apps.first(where: {
        $0.path.caseInsensitiveCompare(query) == .orderedSame
          || $0.name.caseInsensitiveCompare(query) == .orderedSame
          || $0.fileName.caseInsensitiveCompare(query) == .orderedSame
      }) ?? catalog.apps.first(where: {
        $0.name.localizedCaseInsensitiveContains(query) || $0.fileName.localizedCaseInsensitiveContains(query)
      }) {
        session.openApp(path: match.path, displayName: match.name)
        closeSheetAfterLaunchIfAccepted()
      }
    } else if cmd.hasPrefix("libraryTapWindow:") {
      let query = String(cmd.dropFirst("libraryTapWindow:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      let target: RunningWindowItem? = if let idx = Int(query), idx >= 0, idx < catalog.runningWindows.count {
        catalog.runningWindows[idx]
      } else {
        catalog.runningWindows.first {
          $0.window.appName.localizedCaseInsensitiveContains(query)
            || $0.window.title.localizedCaseInsensitiveContains(query)
        }
      }
      if let win = target?.window {
        session.showWindow(id: win.id, pid: win.pid, appPath: win.appPath, displayName: win.appName)
        closeSheetAfterLaunchIfAccepted()
      }
    } else if cmd.hasPrefix("libraryCloseWindow:") {
      let query = String(cmd.dropFirst("libraryCloseWindow:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      let target: RunningWindowItem? = if let idx = Int(query), idx >= 0, idx < catalog.runningWindows.count {
        catalog.runningWindows[idx]
      } else {
        catalog.runningWindows.first {
          $0.window.appName.localizedCaseInsensitiveContains(query)
            || $0.window.title.localizedCaseInsensitiveContains(query)
            || ($0.window.appPath ?? "").localizedCaseInsensitiveContains(query)
        }
      }
      if let target {
        HapticFeedback.shared.impact(.medium)
        session.closeWindow(target)
      }
    } else if cmd.hasPrefix("libraryLongPressDock:") {
      let query = String(cmd.dropFirst("libraryLongPressDock:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      if let target = catalog.dockApps.first(where: {
        $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
      }) {
        dockMenuNavState.reset()
        HapticFeedback.shared.impact(.medium)
        session.fetchDockMenu(path: target.path)
      }
    } else if cmd.hasPrefix("dockMenuPushSubmenu:") {
      if let idx = Int(cmd.dropFirst("dockMenuPushSubmenu:".count)) {
        withAnimation(VeilMotion.panel) {
          dockMenuNavState.pushSubmenu(index: idx)
        }
      }
    } else if cmd == "dockMenuPop" {
      withAnimation(VeilMotion.panel) {
        dockMenuNavState.pop()
      }
    } else if cmd.hasPrefix("dockMenuPressItem:") {
      if let idx = Int(cmd.dropFirst("dockMenuPressItem:".count)),
         let activePath = session.activeDockMenuPath
      {
        let fullPath = dockMenuNavState.fullPressPath(itemIndex: idx)
        session.pressDockMenuItem(path: activePath, item: fullPath)
      }
    } else if cmd == "dismissDockMenu" {
      session.dismissDockMenu()
    }
  }
  #endif
}

// MARK: - Isolated Leaf Views for Drag-Interpolated Bottom Chrome & Search Chrome

private struct PortraitTopSafeOffsetModifier: ViewModifier {
  let presentationMode: LauncherPresentationMode
  let resolvedTopSafe: CGFloat
  let chromeState: DrawerBottomChromeState

  func body(content: Content) -> some View {
    let topOffset: CGFloat = (presentationMode == .fullScreenEntry)
      ? 0
      : DrawerBottomFullScreenChromeSpec.topSafeSpacerHeight(
        forProgress: chromeState.fullScreenProgress,
        resolvedTopSafe: resolvedTopSafe
      )
    content.offset(y: topOffset)
  }
}

private struct PortraitTopDrawerHeaderView: View {
  let presentationMode: LauncherPresentationMode
  let resolvedTopSafe: CGFloat
  let currentStage: DockSheetDetentStage
  let onSelectStage: (DockSheetDetentStage) -> Void

  var body: some View {
    if presentationMode == .fullScreenEntry {
      Color.clear
        .frame(height: max(resolvedTopSafe + 6, 16))
    } else {
      HStack {
        Spacer()
        Capsule()
          .fill(Color.white.opacity(0.42))
          .frame(width: 38, height: 4.5)
        Spacer()
      }
      .frame(height: DrawerBottomFullScreenChromeSpec.grabberHeight)
      .contentShape(Rectangle())
      .onTapGesture {
        switch currentStage {
        case .collapsed, .peek:
          onSelectStage(.large)
        case .large:
          onSelectStage(.peek)
        }
      }
      .accessibilityIdentifier("drawerTopGrabber")
    }
  }
}

private struct PortraitBottomGlassBackgroundView: View {
  let isFullScreenPureBlack: Bool
  let fallbackCornerRadius: CGFloat
  let chromeState: DrawerBottomChromeState

  var body: some View {
    NearBlackDrawerGlassRepresentable(
      axis: .bottom,
      cornerRadius: fallbackCornerRadius,
      isFullScreenPureBlack: isFullScreenPureBlack,
      bottomFullScreenProgress: isFullScreenPureBlack ? nil : chromeState.fullScreenProgress
    )
  }
}

private struct PortraitBottomBorderOverlayView: View {
  let showsBorder: Bool
  let chromeState: DrawerBottomChromeState

  var body: some View {
    if showsBorder {
      let progress = chromeState.fullScreenProgress
      let opacity = DrawerBottomFullScreenChromeSpec.borderOpacity(forProgress: progress)
      if opacity > 0.002 {
        let cornerRadius = DrawerBottomFullScreenChromeSpec.cornerRadius(forProgress: progress)
        AxisRoundedCornersShape(axis: .bottom, cornerRadius: cornerRadius)
          .stroke(Color.white.opacity(opacity), lineWidth: 0.85)
      }
    }
  }
}

private struct PortraitBottomClipModifier: ViewModifier {
  let isActive: Bool
  let chromeState: DrawerBottomChromeState

  func body(content: Content) -> some View {
    if isActive {
      let cornerRadius = DrawerBottomFullScreenChromeSpec.cornerRadius(forProgress: chromeState.fullScreenProgress)
      content
        .clipShape(AxisRoundedCornersShape(axis: .bottom, cornerRadius: cornerRadius))
    } else {
      content
    }
  }
}

private struct PortraitBottomSearchChromeOverlay: View {
  let session: PinnaceSessionClient
  let settings: AppSettings?
  @Binding var drawerPopover: DrawerInternalPopover
  @Binding var drawerControlCenterSubpage: ControlCenterSubpage
  @Binding var isKeyboardVisible: Bool
  let videoDimensions: CGSize
  let proxySize: CGSize
  let chromeState: DrawerSearchChromeState
  let isStageLarge: Bool
  @Binding var searchText: String
  let bottomPadding: CGFloat
  let keyboardHeight: CGFloat
  let horizontalPadding: CGFloat
  let activeAccentColor: Color
  var onPromoteToLarge: (() -> Void)? = nil
  let onSwitchInteractionMode: ((InteractionMode) -> Void)?
  let onOpenClipboard: (() -> Void)?
  let onOpenSettings: (() -> Void)?
  let onRequestScreenSize: ((DisplayPreset) -> Void)?
  let isExternalDisplayOutputting: Bool
  let onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)?
  let onWillDisconnect: (() -> Void)?
  let onMoreButtonRectChanged: ((CGRect) -> Void)?
  let onRefreshLauncher: () -> Void
  let onToggleRunningOnly: () -> Void
  let runningOnly: Bool
  let onCloseSheet: () -> Void

  @FocusState private var isSearchFocused: Bool
  @Namespace private var controlCenterMorphNamespace

  private let drawerControlCenterMorphID = "drawerControlCenterMorph"
  private let glassTint = Color(white: 0.24, opacity: 0.50)
  private let glassWash = Color(white: 0.16, opacity: 0.34)

  var body: some View {
    let progress = min(max(chromeState.revealProgress, 0), 1)
    let translationY = AppLibraryLayoutSpec.searchChromeTranslationY(
      forProgress: progress,
      barHeight: AppLibraryLayoutSpec.searchChromeBarHeight,
      bottomSafeArea: bottomPadding
    )
    let opacity = AppLibraryLayoutSpec.searchChromeOpacity(forProgress: progress)
    let effectiveBottomPadding = keyboardHeight > 0 ? (keyboardHeight + 10) : bottomPadding
    let resolvedOffsetY: CGFloat = keyboardHeight > 0
      ? 0
      : (translationY + chromeState.viewportBottomCompensationY)
    let isControlCenterOpen = (drawerPopover == .controlCenter && settings != nil)
    let bottomAnchorOffset = effectiveBottomPadding + 44 + 10

    ZStack(alignment: .bottomTrailing) {
      if isControlCenterOpen {
        Color.black.opacity(0.001)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .ignoresSafeArea()
          .onTapGesture {
            withAnimation(VeilMotion.dismiss) {
              drawerPopover = .none
            }
          }
      }

      SystemGlassContainer(spacing: 8) {
        ZStack(alignment: .bottomTrailing) {
          HStack(spacing: 10) {
            HStack(spacing: 8) {
              Image(systemName: "magnifyingglass")
                .font(.system(size: 15.5, weight: .medium))
                .foregroundStyle(isSearchFocused ? activeAccentColor : Color.white.opacity(0.58))

              TextField("搜索应用和窗口", text: $searchText)
                .font(.system(size: 15))
                .foregroundStyle(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isSearchFocused)
                .accessibilityIdentifier("librarySearchField")

              if !searchText.isEmpty {
                Button {
                  HapticFeedback.shared.impact(.light)
                  withAnimation(VeilMotion.clearButton) {
                    searchText = ""
                  }
                } label: {
                  Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.white.opacity(0.55))
                }
                .buttonStyle(.veilCompactIcon)
                .transition(.scale(scale: 0.72).combined(with: .opacity))
                .accessibilityIdentifier("clearLibrarySearchButton")
              }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Color(red: 28 / 255, green: 30 / 255, blue: 36 / 255).opacity(0.94), in: Capsule())
            .animation(VeilMotion.clearButton, value: searchText.isEmpty)
            .animation(VeilMotion.control, value: isSearchFocused)

            if isSearchFocused {
              Button("取消") {
                HapticFeedback.shared.impact(.light)
                isSearchFocused = false
                withAnimation(VeilMotion.clearButton) {
                  searchText = ""
                }
              }
              .font(.system(size: 14, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.88))
              .buttonStyle(.veilControl)
              .transition(.move(edge: .trailing).combined(with: .opacity))
              .accessibilityIdentifier("cancelPortraitSearchButton")
            }

            if settings != nil {
              ZStack {
                Color.clear
                  .frame(width: 44, height: 44)
                  .allowsHitTesting(false)
                  .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                    if rect.width > 1, rect.height > 1 {
                      onMoreButtonRectChanged?(rect)
                    }
                  }

                if !isControlCenterOpen {
                  Button {
                    HapticFeedback.shared.impact(.light)
                    isSearchFocused = false
                    drawerControlCenterSubpage = .root
                    withAnimation(VeilMotion.panel) {
                      drawerPopover = .controlCenter
                    }
                  } label: {
                    Image(systemName: "ellipsis")
                      .font(.system(size: 16, weight: .bold))
                      .foregroundStyle(.white)
                      .frame(width: 44, height: 44)
                      .background(glassWash, in: Circle())
                      .contentShape(Circle())
                  }
                  .buttonStyle(.veilControl)
                  .systemGlassCircle(interactive: true, tint: glassTint)
                  .systemGlassMorph(id: drawerControlCenterMorphID, in: controlCenterMorphNamespace)
                  .accessibilityIdentifier("libraryMoreButton")
                }
              }
            } else {
              Menu {
                Button(action: onRefreshLauncher) {
                  Label("刷新资源库", systemImage: "arrow.clockwise")
                }
                Button(action: onToggleRunningOnly) {
                  Label(
                    runningOnly ? "显示全部应用" : "仅看运行中",
                    systemImage: runningOnly ? "checkmark.circle.fill" : "circle.dotted"
                  )
                }
                Divider()
                Button("关闭", action: onCloseSheet)
              } label: {
                Image(systemName: "ellipsis")
                  .font(.system(size: 15.5, weight: .bold))
                  .foregroundStyle(.white)
                  .frame(width: 44, height: 44)
                  .background(glassWash, in: Circle())
                  .contentShape(Circle())
              }
              .buttonStyle(.veilControl)
              .systemGlassCircle(interactive: true, tint: glassTint)
              .accessibilityIdentifier("libraryMoreButton")
            }
          }
          .animation(VeilMotion.control, value: isSearchFocused)
          .padding(.horizontal, horizontalPadding)
          .padding(.top, 10)
          .padding(.bottom, effectiveBottomPadding)
          .background(
            LinearGradient(
              colors: [
                Color.black.opacity(0.0),
                Color(red: 10 / 255, green: 11 / 255, blue: 14 / 255).opacity(0.88),
                Color(red: 10 / 255, green: 11 / 255, blue: 14 / 255).opacity(0.96),
              ],
              startPoint: .top,
              endPoint: .bottom
            )
          )
          .opacity(keyboardHeight > 0 ? 1.0 : opacity)
          .offset(y: resolvedOffsetY)
          .allowsHitTesting(progress > 0.65 || isSearchFocused)
          .onChange(of: isSearchFocused) { _, focused in
            if focused {
              onPromoteToLarge?()
            }
          }
          .accessibilityHidden(progress < 0.05 && keyboardHeight <= 0)
          .preference(
            key: AppLibraryRenderedSnapshotKey.self,
            value: AppLibraryRenderedSnapshot(hasBottomSearchBar: progress > 0.5)
          )

          if isControlCenterOpen, let settings {
            SessionControlCenterPopoverView(
              session: session,
              settings: settings,
              subpage: $drawerControlCenterSubpage,
              isKeyboardVisible: $isKeyboardVisible,
              videoDimensions: videoDimensions,
              panelWidth: ControlCenterLayout.resolvedPanelWidth(containerWidth: proxySize.width),
              maxPanelHeight: max(200, proxySize.height - bottomAnchorOffset - 24),
              onSwitchInteractionMode: { onSwitchInteractionMode?($0) },
              onOpenClipboard: {
                withAnimation(VeilMotion.dismiss) {
                  drawerPopover = .none
                }
                onOpenClipboard?()
              },
              onOpenLibrary: { onCloseSheet() },
              onOpenSettings: {
                withAnimation(VeilMotion.dismiss) {
                  drawerPopover = .none
                }
                onOpenSettings?()
              },
              onRequestScreenSize: { onRequestScreenSize?($0) },
              onWillDisconnect: {
                withAnimation(VeilMotion.dismiss) {
                  drawerPopover = .none
                }
                onWillDisconnect?()
              },
              onDismiss: {
                withAnimation(VeilMotion.dismiss) {
                  drawerPopover = .none
                }
              },
              isExternalDisplayOutputting: isExternalDisplayOutputting,
              onSwitchBuiltInDesktopMode: onSwitchBuiltInDesktopMode
            )
            .systemGlassMorph(
              id: drawerControlCenterMorphID,
              in: controlCenterMorphNamespace,
              fallbackTransitionAnchor: .bottomTrailing
            )
            .padding(.trailing, horizontalPadding)
            .padding(.bottom, bottomAnchorOffset)
          }
        }
      }
    }
  }
}

/// Overlapping stagger constants for drawer window-card entrances (`35ms` step, capped at `240ms`, zero overshoot).
private enum WindowCardStaggerSpec {
  static let stepDelaySeconds: Double = 0.035
  static let maxDelaySeconds: Double = 0.24
  static let spring: Animation = .smooth(duration: 0.28, extraBounce: 0)

  static func delay(forIndex index: Int) -> Double {
    min(maxDelaySeconds, Double(max(0, index)) * stepDelaySeconds)
  }
}

private struct StaggeredWindowCardModifier: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let isVisible: Bool
  let index: Int
  var offsetY: CGFloat = 10
  var initialScale: CGFloat = 0.94

  func body(content: Content) -> some View {
    let delay = reduceMotion ? 0 : WindowCardStaggerSpec.delay(forIndex: index)
    let anim: Animation = reduceMotion
      ? VeilMotion.micro
      : WindowCardStaggerSpec.spring.delay(delay)
    content
      .opacity(isVisible ? 1.0 : 0.0)
      .scaleEffect((isVisible || reduceMotion) ? 1.0 : initialScale)
      .offset(y: (isVisible || reduceMotion) ? 0 : offsetY)
      .animation(anim, value: isVisible)
  }
}

private struct SelfStaggeredAppearingTile<Content: View>: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let index: Int
  var offsetX: CGFloat = 0
  var offsetY: CGFloat = 10
  @ViewBuilder let content: () -> Content
  @State private var appeared = false

  var body: some View {
    content()
      .opacity(appeared ? 1.0 : 0.0)
      .scaleEffect((appeared || reduceMotion) ? 1.0 : 0.94)
      .offset(
        x: (appeared || reduceMotion) ? 0 : offsetX,
        y: (appeared || reduceMotion) ? 0 : offsetY
      )
      .onAppear {
        guard !appeared else { return }
        if reduceMotion {
          appeared = true
        } else {
          let delay = WindowCardStaggerSpec.delay(forIndex: index)
          withAnimation(.smooth(duration: 0.34, extraBounce: 0).delay(delay)) {
            appeared = true
          }
        }
      }
  }
}

/// Official-aligned window thumbnail card (`cornerRadius: 12`, `1px` hairline border, 1-line left-aligned title,
/// zero `"运行中"` badge, zero `"无实时预览"` text block, tap `showWindow` + M5-9 destructive long-press `"关闭窗口"`).
struct WindowThumbnailTileView: View {
  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let winItem: RunningWindowItem
  let hostKey: String
  let iconCache: LauncherIconCache
  let thumbnailRefreshToken: Int
  let isPendingClose: Bool
  let tileWidth: CGFloat?
  let cardHeight: CGFloat
  let cornerRadius: CGFloat
  let titleSpacing: CGFloat
  let namespace: Namespace.ID?
  let isExpandedStackMember: Bool
  let onSelect: (LauncherWindow) -> Void
  let onSelectWithRect: ((LauncherWindow, CGRect) -> Void)?
  let onClose: (RunningWindowItem) -> Void

  @State private var cardFrameInGlobal: CGRect = .zero
  @State private var expandedTitleVisible: Bool

  init(
    winItem: RunningWindowItem,
    hostKey: String,
    iconCache: LauncherIconCache,
    thumbnailRefreshToken: Int,
    isPendingClose: Bool,
    tileWidth: CGFloat? = nil,
    cardHeight: CGFloat = DrawerWindowReflowPlanner.cardThumbHeight,
    cornerRadius: CGFloat = AppLibraryWindowCardSpec.cornerRadius,
    titleSpacing: CGFloat = AppLibraryWindowCardSpec.cardToTitleSpacing,
    namespace: Namespace.ID? = nil,
    isExpandedStackMember: Bool = false,
    onSelect: @escaping (LauncherWindow) -> Void,
    onSelectWithRect: ((LauncherWindow, CGRect) -> Void)? = nil,
    onClose: @escaping (RunningWindowItem) -> Void
  ) {
    self.winItem = winItem
    self.hostKey = hostKey
    self.iconCache = iconCache
    self.thumbnailRefreshToken = thumbnailRefreshToken
    self.isPendingClose = isPendingClose
    self.tileWidth = tileWidth
    self.cardHeight = cardHeight
    self.cornerRadius = cornerRadius
    self.titleSpacing = titleSpacing
    self.namespace = namespace
    self.isExpandedStackMember = isExpandedStackMember
    self.onSelect = onSelect
    self.onSelectWithRect = onSelectWithRect
    self.onClose = onClose
    self._expandedTitleVisible = State(initialValue: !isExpandedStackMember)
  }

  private func selectWindow(_ win: LauncherWindow) {
    guard !isPendingClose else { return }
    if let onSelectWithRect {
      onSelectWithRect(win, cardFrameInGlobal)
    } else {
      onSelect(win)
    }
  }

  @ViewBuilder
  private func compactContextMenuPreview(resolvedWidth: CGFloat) -> some View {
    let win = winItem.window
    let previewWidth = max(124, min(resolvedWidth, 168))
    let previewHeight = max(68, min(cardHeight, 84))

    ZStack(alignment: .bottomLeading) {
      Color(
        red: AppLibraryWindowCardSpec.placeholderDarkRed,
        green: AppLibraryWindowCardSpec.placeholderDarkGreen,
        blue: AppLibraryWindowCardSpec.placeholderDarkBlue
      )

      CachedWindowThumbnailView(
        windowID: win.id,
        appPath: win.appPath,
        appName: win.appName,
        hostKey: hostKey,
        iconCache: iconCache,
        refreshToken: thumbnailRefreshToken
      )
      .frame(width: previewWidth, height: previewHeight)
      .clipped()

      LinearGradient(
        colors: [
          Color.clear,
          Color.black.opacity(0.68),
        ],
        startPoint: .center,
        endPoint: .bottom
      )

      Text(winItem.displayTitle)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(AppLibraryWindowCardSpec.primaryTitleColor)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }
    .frame(width: previewWidth, height: previewHeight)
    .background(
      Color(
        red: AppLibraryWindowCardSpec.placeholderDarkRed,
        green: AppLibraryWindowCardSpec.placeholderDarkGreen,
        blue: AppLibraryWindowCardSpec.placeholderDarkBlue
      )
    )
    .environment(\.colorScheme, .dark)
  }

  var body: some View {
    let win = winItem.window
    let resolvedWidth = tileWidth ?? DrawerWindowReflowPlanner.tileWidth(for: win, cardHeight: cardHeight)
    let onePixelStroke = AppLibraryWindowCardSpec.borderPixelWidth / max(1.0, displayScale)
    let resolvedCornerRadius = cornerRadius
    let titleHeight = max(14, DrawerWindowReflowPlanner.tileTitleBlockHeight - titleSpacing)
    let opaqueCardFill = Color(
      red: AppLibraryWindowCardSpec.placeholderDarkRed,
      green: AppLibraryWindowCardSpec.placeholderDarkGreen,
      blue: AppLibraryWindowCardSpec.placeholderDarkBlue
    )

    let rawThumbnailButton = Button {
      selectWindow(win)
    } label: {
      CachedWindowThumbnailView(
        windowID: win.id,
        appPath: win.appPath,
        appName: win.appName,
        hostKey: hostKey,
        iconCache: iconCache,
        refreshToken: thumbnailRefreshToken
      )
      .frame(width: resolvedWidth, height: cardHeight)
      .background(
        RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous)
          .fill(opaqueCardFill)
      )
      .clipShape(RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous))
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
        if rect.width > 10, rect.height > 10 {
          cardFrameInGlobal = rect
        }
      }
      .overlay(
        RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous)
          .stroke(
            winItem.isActiveOnSession
              ? Color.white.opacity(0.75)
              : Color.white.opacity(0.14),
            lineWidth: winItem.isActiveOnSession ? max(1.4, onePixelStroke * 2.5) : onePixelStroke
          )
          .animation(VeilMotion.control, value: winItem.isActiveOnSession)
      )
    }
    .buttonStyle(.veilTile)
    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous))
    // A long press must present exactly one affordance. A second `LongPressGesture` here used to fire the
    // haptic at 0.4 s and end the press before the context menu could present, so a long press felt
    // acknowledged but never offered 关闭窗口. The menu is the only long-press handler now, and the haptic
    // moved into the destructive action itself.
    .contextMenu {
      Button(role: .destructive) {
        HapticFeedback.shared.impact(.light)
        onClose(winItem)
      } label: {
        Label("关闭窗口", systemImage: "xmark.circle")
      }
    } preview: {
      compactContextMenuPreview(resolvedWidth: resolvedWidth)
    }
    .accessibilityIdentifier("runningWindow_\(win.id)")

    VStack(alignment: .leading, spacing: titleSpacing) {
      if let namespace {
        rawThumbnailButton.matchedGeometryEffect(
          id: DrawerWindowReflowPlanner.matchedGeometryID(forWindowID: win.id),
          in: namespace
        )
      } else {
        rawThumbnailButton
      }

      Text(winItem.displayTitle)
        .font(.system(size: AppLibraryWindowCardSpec.titleFontSize))
        .foregroundStyle(AppLibraryWindowCardSpec.primaryTitleColor)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(width: resolvedWidth, height: titleHeight, alignment: .leading)
        .clipped()
        .opacity(expandedTitleVisible ? 1.0 : 0.0)
        .contentShape(Rectangle())
        .onTapGesture {
          selectWindow(win)
        }
    }
    .preference(
      key: AppLibraryRenderedSnapshotKey.self,
      value: AppLibraryRenderedSnapshot(renderedWindowTitles: [winItem.displayTitle])
    )
    .scaleEffect(isPendingClose ? WindowClosePendingStyle.pendingScale : 1.0)
    .opacity(isPendingClose ? WindowClosePendingStyle.pendingOpacity : 1.0)
    .allowsHitTesting(!isPendingClose)
    .animation(.smooth(duration: 0.22, extraBounce: 0), value: isPendingClose)
    .onAppear {
      if isExpandedStackMember && !expandedTitleVisible {
        if reduceMotion {
          expandedTitleVisible = true
        } else {
          withAnimation(.smooth(duration: 0.18, extraBounce: 0).delay(0.08)) {
            expandedTitleVisible = true
          }
        }
      }
    }
    .onChange(of: isExpandedStackMember) { _, nowExpandedMember in
      if !nowExpandedMember && !expandedTitleVisible {
        expandedTitleVisible = true
      }
    }
  }
}

private struct DockLaunchRectCaptureSlot: View {
  let appPath: String
  let appName: String
  let hostKey: String
  let badge: String?
  let isRunning: Bool
  let iconSize: CGFloat
  let cornerRadius: CGFloat
  let session: PinnaceSessionClient
  let onTapWithRect: (CGRect) -> Void

  @State private var frameInGlobal: CGRect = .zero

  var body: some View {
    NativeDockIconRepresentable(
      appPath: appPath,
      appName: appName,
      hostKey: hostKey,
      badge: badge,
      isRunning: isRunning,
      showsRunningDot: true,
      iconSize: iconSize,
      cornerRadius: cornerRadius,
      session: session
    ) {
      onTapWithRect(frameInGlobal)
    }
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
      if rect.width > 10, rect.height > 10 {
        frameInGlobal = rect
      }
    }
  }
}

private struct AppLibraryGridIconButton: View {
  let item: AppLibraryItem
  let hostKey: String
  let iconCache: LauncherIconCache
  let iconSize: CGFloat
  let cornerRadius: CGFloat
  let titleFontSize: CGFloat
  let onTapWithRect: (CGRect) -> Void

  @State private var iconFrameInGlobal: CGRect = .zero

  var body: some View {
    Button {
      onTapWithRect(iconFrameInGlobal)
    } label: {
      VStack(spacing: 5) {
        CachedAppIconView(
          path: item.path,
          hostKey: hostKey,
          iconCache: iconCache,
          size: iconSize,
          cornerRadius: cornerRadius,
          fallbackGlyph: String(item.name.prefix(1))
        )
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
          if rect.width > 10, rect.height > 10 {
            iconFrameInGlobal = rect
          }
        }
        .overlay(alignment: .topTrailing) {
          if let badge = item.badge, !badge.isEmpty {
            Text(badge)
              .font(.system(size: 9.5, weight: .bold))
              .foregroundStyle(.white)
              .padding(.horizontal, 5)
              .padding(.vertical, 1.5)
              .background(Color(red: 1.0, green: 0.23, blue: 0.19), in: Capsule())
              .offset(x: 4, y: -3)
          }
        }

        Text(item.name)
          .font(.system(size: titleFontSize))
          .foregroundStyle(AppLibraryWindowCardSpec.primaryTitleColor)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.veilTile)
    .accessibilityIdentifier("libraryApp_\(item.fileName)")
  }
}

private enum LandscapeWindowGridItem: Identifiable {
  case window(RunningWindowItem)
  case stack(group: AppWindowGroup, overflow: [RunningWindowItem])

  var id: String {
    switch self {
    case .window(let item):
      return "win_\(item.id)"
    case .stack(let group, _):
      return "stack_\(group.id)"
    }
  }
}

private enum LandscapeWindowGridSegment: Identifiable {
  case flat(id: String, items: [LandscapeWindowGridItem])
  case expandedGroup(AppWindowGroup)

  var id: String {
    switch self {
    case .flat(let id, _):
      return id
    case .expandedGroup(let group):
      return "expanded_\(group.id)"
    }
  }
}

private struct WindowStackCollapseButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 3) {
        Image(systemName: "chevron.up")
          .font(.system(size: 9.5, weight: .bold))
        Text("收起")
          .font(.system(size: 11, weight: .semibold))
      }
      .foregroundStyle(Color.white.opacity(0.88))
      .padding(.horizontal, 7)
      .frame(height: 20)
      .background(Color.white.opacity(0.14), in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.veilControl)
  }
}

/// Stacked window card representing all `windows` (`N > 3`) of an app inside the exact `tileWidth x cardHeight` footprint.
struct WindowStackTileView: View {
  @Environment(\.displayScale) private var displayScale

  let group: AppWindowGroup
  let overflow: [RunningWindowItem]
  let hostKey: String
  let iconCache: LauncherIconCache
  let thumbnailRefreshToken: Int
  var tileWidth: CGFloat? = nil
  var cardHeight: CGFloat = DrawerWindowReflowPlanner.cardThumbHeight
  var cornerRadius: CGFloat = AppLibraryWindowCardSpec.cornerRadius
  var titleSpacing: CGFloat = AppLibraryWindowCardSpec.cardToTitleSpacing
  var titleText: String? = nil
  let activeAccentColor: Color
  var namespace: Namespace.ID? = nil
  let onExpand: () -> Void

  @ViewBuilder
  var body: some View {
    if let leadItem = overflow.first {
      let resolvedWidth = tileWidth ?? DrawerWindowReflowPlanner.tileWidth(for: leadItem.window, cardHeight: cardHeight)
      let onePixelStroke = AppLibraryWindowCardSpec.borderPixelWidth / max(1.0, displayScale)
      let previewItems = Array(overflow.prefix(3))
      let maxDepth = previewItems.count >= 3 ? 2 : 1
      let stepX: CGFloat = min(4.5, max(3.0, resolvedWidth * 0.032))
      let stepY: CGFloat = min(3.5, max(2.5, cardHeight * 0.04))
      let frontWidth = max(24, resolvedWidth - CGFloat(maxDepth) * stepX)
      let frontHeight = max(24, cardHeight - CGFloat(maxDepth) * stepY)
      let hasActiveInOverflow = overflow.contains(where: \.isActiveOnSession)
      let isCompactBadge = frontWidth < 74
      let badgeOuterPadding: CGFloat = isCompactBadge ? 4 : 6
      let badgeHPadding: CGFloat = isCompactBadge ? 5 : 7
      let badgeVPadding: CGFloat = isCompactBadge ? 2.5 : 3.5
      let badgeSpacing: CGFloat = isCompactBadge ? 2.5 : 4
      let badgeIconSize: CGFloat = isCompactBadge ? 8.5 : 10
      let badgeFontSize: CGFloat = isCompactBadge ? 10 : 11
      let dotSize: CGFloat = isCompactBadge ? 4.5 : 5.5
      let badgeText = "\(overflow.count)"
      let estimatedBadgeWidth: CGFloat = badgeHPadding * 2
        + (hasActiveInOverflow ? dotSize + badgeSpacing : 0)
        + (badgeIconSize * 1.25)
        + badgeSpacing
        + CGFloat(badgeText.count) * (badgeFontSize * 0.62)
      let maxBadgeWidth = max(24, frontWidth - badgeOuterPadding * 2)
      let badgeScale: CGFloat = estimatedBadgeWidth > maxBadgeWidth
        ? max(0.76, maxBadgeWidth / estimatedBadgeWidth)
        : 1.0

      Button(action: onExpand) {
        VStack(alignment: .leading, spacing: titleSpacing) {
          ZStack(alignment: .topLeading) {
            ForEach((0...maxDepth).reversed(), id: \.self) { depth in
              let layerWidth = max(20, frontWidth - CGFloat(depth) * 1.5)
              let layerHeight = max(20, frontHeight - CGFloat(depth) * 1.0)
              let layerRadius = max(4, cornerRadius - CGFloat(depth))
              let offsetX = CGFloat(depth) * stepX
              let offsetY = CGFloat(maxDepth - depth) * stepY

              stackLayerCard(
                depth: depth,
                previewItems: previewItems,
                layerWidth: layerWidth,
                layerHeight: layerHeight,
                layerRadius: layerRadius,
                onePixelStroke: onePixelStroke,
                hasActiveInOverflow: hasActiveInOverflow,
                badgeText: badgeText,
                badgeSpacing: badgeSpacing,
                badgeIconSize: badgeIconSize,
                badgeFontSize: badgeFontSize,
                dotSize: dotSize,
                badgeHPadding: badgeHPadding,
                badgeVPadding: badgeVPadding,
                badgeScale: badgeScale,
                badgeOuterPadding: badgeOuterPadding
              )
              .offset(x: offsetX, y: offsetY)
              .zIndex(Double(maxDepth - depth + 1))
            }
          }
          .frame(width: resolvedWidth, height: cardHeight, alignment: .topLeading)

          Text(titleText ?? "全部 \(overflow.count) 个窗口")
            .font(.system(size: AppLibraryWindowCardSpec.titleFontSize))
            .foregroundStyle(AppLibraryWindowCardSpec.primaryTitleColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(
              width: resolvedWidth,
              height: max(14, DrawerWindowReflowPlanner.tileTitleBlockHeight - titleSpacing),
              alignment: .leading
            )
            .clipped()
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.veilTile)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(group.appName)，展开全部 \(overflow.count) 个窗口")
      .accessibilityIdentifier("runningWindowStack_\(group.id)")
    }
  }

  @ViewBuilder
  private func stackLayerCard(
    depth: Int,
    previewItems: [RunningWindowItem],
    layerWidth: CGFloat,
    layerHeight: CGFloat,
    layerRadius: CGFloat,
    onePixelStroke: CGFloat,
    hasActiveInOverflow: Bool,
    badgeText: String,
    badgeSpacing: CGFloat,
    badgeIconSize: CGFloat,
    badgeFontSize: CGFloat,
    dotSize: CGFloat,
    badgeHPadding: CGFloat,
    badgeVPadding: CGFloat,
    badgeScale: CGFloat,
    badgeOuterPadding: CGFloat
  ) -> some View {
    let baseCard = Group {
      if depth < previewItems.count {
        let preview = previewItems[depth]
        CachedWindowThumbnailView(
          windowID: preview.window.id,
          appPath: preview.window.appPath,
          appName: preview.window.appName,
          hostKey: hostKey,
          iconCache: iconCache,
          refreshToken: thumbnailRefreshToken
        )
      } else {
        Color(
          red: AppLibraryWindowCardSpec.placeholderDarkRed,
          green: AppLibraryWindowCardSpec.placeholderDarkGreen,
          blue: AppLibraryWindowCardSpec.placeholderDarkBlue
        )
      }
    }
    .frame(width: layerWidth, height: layerHeight)
    .overlay {
      if depth == 2 {
        Color.black.opacity(0.48)
      } else if depth == 1 {
        Color.black.opacity(0.28)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: layerRadius, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: layerRadius, style: .continuous)
        .stroke(
          depth == 0
            ? (hasActiveInOverflow ? activeAccentColor.opacity(0.92) : Color.white.opacity(0.28))
            : Color.white.opacity(depth == 1 ? 0.16 : 0.10),
          lineWidth: depth == 0 && hasActiveInOverflow
            ? max(1.4, onePixelStroke * 2.5)
            : onePixelStroke
        )
    )
    .overlay(alignment: .bottomTrailing) {
      if depth == 0 {
        HStack(spacing: badgeSpacing) {
          if hasActiveInOverflow {
            Circle()
              .fill(activeAccentColor)
              .frame(width: dotSize, height: dotSize)
          }
          Image(systemName: "rectangle.stack.fill")
            .font(.system(size: badgeIconSize, weight: .semibold))
          Text(badgeText)
            .font(.system(size: badgeFontSize, weight: .bold).monospacedDigit())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .fixedSize()
        .foregroundStyle(.white)
        .padding(.horizontal, badgeHPadding)
        .padding(.vertical, badgeVPadding)
        .background(
          Capsule()
            .fill(Color(red: 18 / 255, green: 20 / 255, blue: 24 / 255).opacity(0.86))
        )
        .overlay(
          Capsule()
            .stroke(
              hasActiveInOverflow ? activeAccentColor.opacity(0.85) : Color.white.opacity(0.24),
              lineWidth: hasActiveInOverflow ? 1.0 : 0.75
            )
        )
        .scaleEffect(badgeScale, anchor: .bottomTrailing)
        .padding(badgeOuterPadding)
      }
    }

    if depth < previewItems.count, let namespace {
      baseCard.matchedGeometryEffect(
        id: DrawerWindowReflowPlanner.matchedGeometryID(forWindowID: previewItems[depth].id),
        in: namespace
      )
    } else {
      baseCard
    }
  }
}

/// Portrait App window group card participating in `PlacedFramesLayout` multi-row reflow while preserving sticky leading group headers.
private struct ReflowableStickyWindowGroupCard: View {
  let placedGroup: PlacedWindowGroup
  let hostKey: String
  let iconCache: LauncherIconCache
  let thumbnailRefreshToken: Int
  let pendingClosingWindowIDs: Set<UInt32>
  let revealedRowFadeThreshold: Int
  let cardAlreadyFadingAsWhole: Bool
  let windowWaveVisible: Bool
  let waveBaseIndex: Int
  let horizontalInset: CGFloat
  let activeAccentColor: Color
  let namespace: Namespace.ID
  let onSelectWindow: (LauncherWindow) -> Void
  var onSelectWindowWithRect: ((LauncherWindow, CGRect) -> Void)? = nil
  let onCloseWindow: (RunningWindowItem) -> Void
  let onExpandStack: (String) -> Void
  let onCollapseStack: (String) -> Void

  @State private var cardMinXInScroll: CGFloat = 0
  @State private var headerWidth: CGFloat = 88

  private let cardHeight: CGFloat = DrawerWindowReflowPlanner.cardThumbHeight
  private let horizontalPadding: CGFloat = DrawerWindowReflowPlanner.cardPadding

  var body: some View {
    let group = placedGroup.group
    let maxHeaderWidth = max(0, placedGroup.frame.width - horizontalPadding * 2)
    let clampedHeaderWidth = min(headerWidth, maxHeaderWidth)
    let stickyOffset = WindowGroupHeaderLayout.stickyLeadingOffset(
      cardMinXInScroll: cardMinXInScroll,
      cardWidth: placedGroup.frame.width,
      headerWidth: clampedHeaderWidth,
      horizontalPadding: horizontalPadding,
      leadingAnchorX: horizontalInset
    )

    VStack(alignment: .leading, spacing: DrawerWindowReflowPlanner.headerToTilesSpacing) {
      ZStack(alignment: .leading) {
        HStack(spacing: 7) {
          CachedAppIconView(
            path: group.appPath ?? "",
            hostKey: hostKey,
            iconCache: iconCache,
            size: 20,
            cornerRadius: 5,
            fallbackGlyph: String(group.appName.prefix(1))
          )
          .fixedSize()

          Text(group.appName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(1)

          if group.windowCount > 1 {
            Text("\(group.windowCount)")
              .font(.system(size: 13, weight: .medium).monospacedDigit())
              .foregroundStyle(Color.white.opacity(0.48))
              .fixedSize()
          }

          if placedGroup.canCollapseStack {
            WindowStackCollapseButton {
              onCollapseStack(group.id)
            }
            .fixedSize()
            .accessibilityIdentifier("collapseWindowStack_\(group.appName)")
          }
        }
        .frame(height: DrawerWindowReflowPlanner.groupHeaderHeight, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
          if width > 0 {
            headerWidth = width
          }
        }
        .offset(x: stickyOffset)
      }
      .frame(width: maxHeaderWidth, height: DrawerWindowReflowPlanner.groupHeaderHeight, alignment: .leading)
      .clipped()
      .accessibilityIdentifier("windowGroupHeader_\(group.appName)")
      .preference(
        key: AppLibraryRenderedSnapshotKey.self,
        value: AppLibraryRenderedSnapshot(renderedGroupHeaders: [group.headerTitle])
      )

      PlacedFramesLayout(canvasSize: placedGroup.tilesCanvasSize) {
        ForEach(Array(placedGroup.windows.enumerated()), id: \.element.stableTileID) { slotIdx, placedTile in
          tileView(
            for: placedTile,
            slotIndex: slotIdx,
            totalCount: placedGroup.windows.count,
            canCollapseStack: placedGroup.canCollapseStack,
            group: group
          )
          .id(tileScrollID(for: placedTile, groupID: group.id))
          .layoutValue(key: PlacedRectLayoutKey.self, value: placedTile.localFrame)
        }
      }
    }
    .padding(horizontalPadding)
    .frame(width: placedGroup.frame.width, height: placedGroup.frame.height, alignment: .topLeading)
    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("windowReflowScroll")).minX } action: { minX in
      cardMinXInScroll = minX
    }
    .accessibilityIdentifier("secondaryWindowGroup_\(group.appName)")
  }

  private func tileScrollID(for placedTile: PlacedWindowTile, groupID: String) -> String {
    placedTile.isStackCard ? "runningWindowStack_\(groupID)" : "runningWindowTile_\(placedTile.id)"
  }

  @ViewBuilder
  private func tileView(
    for placedTile: PlacedWindowTile,
    slotIndex: Int,
    totalCount: Int,
    canCollapseStack: Bool,
    group: AppWindowGroup
  ) -> some View {
    let isRow2Hidden = !cardAlreadyFadingAsWhole && placedTile.globalRowIndex >= revealedRowFadeThreshold
    let stackTransitionNamespace: Namespace.ID? = (canCollapseStack && slotIndex < 3) ? namespace : nil
    let tileZIndex = Double(max(1, totalCount - slotIndex))
    let baseTile = Group {
      if placedTile.isStackCard {
        WindowStackTileView(
          group: group,
          overflow: placedTile.overflowWindows,
          hostKey: hostKey,
          iconCache: iconCache,
          thumbnailRefreshToken: thumbnailRefreshToken,
          tileWidth: placedTile.localFrame.width,
          cardHeight: cardHeight,
          activeAccentColor: activeAccentColor,
          namespace: namespace,
          onExpand: {
            onExpandStack(group.id)
          }
        )
      } else {
        WindowThumbnailTileView(
          winItem: placedTile.item,
          hostKey: hostKey,
          iconCache: iconCache,
          thumbnailRefreshToken: thumbnailRefreshToken,
          isPendingClose: pendingClosingWindowIDs.contains(placedTile.id),
          tileWidth: placedTile.localFrame.width,
          cardHeight: cardHeight,
          namespace: stackTransitionNamespace,
          isExpandedStackMember: canCollapseStack && slotIndex < 3,
          onSelect: onSelectWindow,
          onSelectWithRect: onSelectWindowWithRect,
          onClose: onCloseWindow
        )
      }
    }
    .opacity(isRow2Hidden ? 0.0 : 1.0)
    .modifier(
      StaggeredWindowCardModifier(
        isVisible: windowWaveVisible,
        index: waveBaseIndex + slotIndex,
        offsetY: 10,
        initialScale: 0.94
      )
    )

    if canCollapseStack, !placedTile.isStackCard, slotIndex >= 3 {
      SelfStaggeredAppearingTile(index: slotIndex - 3, offsetX: -14, offsetY: 0) {
        baseTile
      }
      .zIndex(tileZIndex)
      .transition(
        .asymmetric(
          insertion: .identity,
          removal: .opacity
            .combined(with: .scale(scale: 0.92, anchor: .leading))
            .animation(.easeOut(duration: 0.14))
        )
      )
    } else {
      baseTile
        .zIndex(tileZIndex)
        .transition(.identity)
    }
  }
}

// MARK: - Live Sheet Presentation Layer Tracker & Animated Detent Bridge

private struct SheetLiveFractionBridge: UIViewRepresentable {
  let targetStage: DockSheetDetentStage
  let onMetricsChanged: (CGFloat, CGFloat, CGFloat, DockSheetDetentStage, Bool) -> Void

  func makeUIView(context: Context) -> SheetLiveFractionTrackingView {
    let view = SheetLiveFractionTrackingView()
    view.fallbackStage = targetStage
    view.onMetricsChanged = onMetricsChanged
    view.configureSheetSizingIfNeeded()
    view.applyAnimatedDetentIfNeeded(stage: targetStage)
    return view
  }

  func updateUIView(_ uiView: SheetLiveFractionTrackingView, context: Context) {
    uiView.fallbackStage = targetStage
    uiView.onMetricsChanged = onMetricsChanged
    uiView.configureSheetSizingIfNeeded()
    uiView.applyAnimatedDetentIfNeeded(stage: targetStage)
  }

  static func dismantleUIView(_ uiView: SheetLiveFractionTrackingView, coordinator: ()) {
    uiView.stopTracking(emitZero: true)
  }
}

private final class SheetLiveFractionTrackingView: UIView {
  var fallbackStage: DockSheetDetentStage = .peek
  var onMetricsChanged: ((CGFloat, CGFloat, CGFloat, DockSheetDetentStage, Bool) -> Void)?
  private var displayLink: CADisplayLink?
  private var lastReportedFraction: CGFloat = -1
  private var lastReportedVisibleHeight: CGFloat = -1
  private var lastReportedCommittedStage: DockSheetDetentStage?
  private var lastReportedGestureActive: Bool = false
  private var lastChangeTimestamp: CFTimeInterval = 0
  private var lastAppliedStage: DockSheetDetentStage?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      configureSheetSizingIfNeeded()
      startTrackingIfNeeded()
      if let stage = lastAppliedStage {
        applyAnimatedDetentIfNeeded(stage: stage)
      }
    } else {
      stopTracking(emitZero: true)
    }
  }

  func configureSheetSizingIfNeeded() {
    guard let sheet = resolveSheetPresentationController() else { return }
    if !sheet.prefersEdgeAttachedInCompactHeight {
      sheet.prefersEdgeAttachedInCompactHeight = true
    }
    if sheet.widthFollowsPreferredContentSizeWhenEdgeAttached {
      sheet.widthFollowsPreferredContentSizeWhenEdgeAttached = false
    }
  }

  func applyAnimatedDetentIfNeeded(stage: DockSheetDetentStage) {
    let changed = (lastAppliedStage != stage)
    lastAppliedStage = stage
    if changed {
      lastChangeTimestamp = CACurrentMediaTime()
    }
    guard changed,
          let sheet = resolveSheetPresentationController(),
          sheet.detents.count >= 2
    else { return }

    let targetIndex: Int = switch stage {
    case .collapsed, .peek: 0
    case .large: 1
    }
    let targetID = sheet.detents[targetIndex].identifier
    guard sheet.selectedDetentIdentifier != targetID else { return }

    sheet.animateChanges {
      sheet.selectedDetentIdentifier = targetID
    }
  }

  private func startTrackingIfNeeded() {
    guard displayLink == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(handleDisplayTick))
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  func stopTracking(emitZero: Bool = false) {
    displayLink?.invalidate()
    displayLink = nil
    if emitZero, lastReportedFraction > 0 {
      lastReportedFraction = 0
      lastReportedVisibleHeight = 0
      onMetricsChanged?(0, 0, window?.bounds.height ?? 874, .collapsed, false)
    }
  }

  @objc private func handleDisplayTick(_ link: CADisplayLink) {
    guard let win = window else { return }
    let winHeight = win.bounds.height
    guard winHeight > 1 else { return }

    let yInWindow: CGFloat
    if let winPres = win.layer.presentation(), let selfPres = self.layer.presentation() {
      yInWindow = winPres.convert(CGPoint.zero, from: selfPres).y
    } else {
      yInWindow = win.layer.convert(CGPoint.zero, from: self.layer).y
    }

    let visibleHeight = max(0, winHeight - yInWindow)
    let fraction = min(max(visibleHeight / winHeight, 0), 1)
    let sheet = resolveSheetPresentationController()
    let committedStage = resolveCommittedStage(sheet: sheet)
    let isGestureActive = hasActiveSheetPanGesture(sheet: sheet)

    let moved = abs(fraction - lastReportedFraction) > 0.0005 || abs(visibleHeight - lastReportedVisibleHeight) > 0.2
    let stateChanged = (committedStage != lastReportedCommittedStage) || (isGestureActive != lastReportedGestureActive)
    if moved || stateChanged {
      lastChangeTimestamp = link.timestamp
    }

    // Keep reporting frames briefly (100ms) after movement / gesture release / detent commit, then go completely idle.
    let withinSettleObservationWindow = (link.timestamp - lastChangeTimestamp) <= 0.10
    if moved || stateChanged || withinSettleObservationWindow {
      lastReportedFraction = fraction
      lastReportedVisibleHeight = visibleHeight
      lastReportedCommittedStage = committedStage
      lastReportedGestureActive = isGestureActive
      onMetricsChanged?(fraction, visibleHeight, winHeight, committedStage, isGestureActive)
    }
  }

  private func resolveCommittedStage(sheet: UISheetPresentationController?) -> DockSheetDetentStage {
    guard let sheet, sheet.detents.count >= 2 else {
      return fallbackStage
    }
    if let selectedID = sheet.selectedDetentIdentifier {
      if selectedID == .large || selectedID == sheet.detents[1].identifier {
        return .large
      }
      if selectedID == sheet.detents[0].identifier {
        return .peek
      }
    }
    return fallbackStage
  }

  private func hasActiveSheetPanGesture(sheet: UISheetPresentationController?) -> Bool {
    guard let container = sheet?.containerView else { return false }

    func hasActivePan(on view: UIView) -> Bool {
      for recognizer in view.gestureRecognizers ?? [] {
        if let pan = recognizer as? UIPanGestureRecognizer,
           pan.state == .began || pan.state == .changed
        {
          return true
        }
      }
      return false
    }

    // Check containerView and ancestor chain from presentedView up to containerView (UIKit sheet pan gestures live here).
    if hasActivePan(on: container) {
      return true
    }
    var cursor: UIView? = sheet?.presentedView
    while let current = cursor, current !== container {
      if hasActivePan(on: current) {
        return true
      }
      cursor = current.superview
    }

    // Also check vertical UIScrollViews inside presentedView (top-bounce drag drives sheet detent transitions).
    func hasActiveVerticalScrollPan(in root: UIView) -> Bool {
      if let scroll = root as? UIScrollView {
        let isVertical = scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height + 1
        if isVertical {
          let state = scroll.panGestureRecognizer.state
          if state == .began || state == .changed {
            return true
          }
        }
      }
      for sub in root.subviews where hasActiveVerticalScrollPan(in: sub) {
        return true
      }
      return false
    }

    if let presented = sheet?.presentedView, hasActiveVerticalScrollPan(in: presented) {
      return true
    }
    return false
  }

  private func resolveSheetPresentationController() -> UISheetPresentationController? {
    var responder: UIResponder? = self
    while let next = responder?.next {
      if let vc = next as? UIViewController, let sheet = vc.sheetPresentationController {
        return sheet
      }
      responder = next
    }
    return nil
  }
}

// MARK: - Unified Axis-Parameterized UIKit `DrawerPresentationController` (`.bottom` & `.trailing`)

private final class DrawerPassthroughRootView: UIView {
  var interceptsTouches: Bool = false
  var isAnimatingDismiss: Bool = false
  var liveAssemblyFrameProvider: (() -> CGRect)?

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard !isHidden, alpha > 0.001 else { return false }
    if interceptsTouches {
      return bounds.contains(point)
    }
    if isAnimatingDismiss, let liveFrame = liveAssemblyFrameProvider?(), liveFrame.contains(point) {
      return true
    }
    return false
  }
}

/// Single axis-parameterized UIKit presentation controller driving both `.bottom` (`0.45 / .large` vertical detents)
/// and `.trailing` (full-height right-sliding binary open/closed panel) with unified `UIViewPropertyAnimator`
/// (`spring(response: 0.34, dampingFraction: 0.98)` + initial velocity injection) and continuous velocity-projected dismiss physics.
@MainActor
public final class DrawerPresentationController: UIViewController, UIGestureRecognizerDelegate {
  public let metricsBridge = DrawerPresentationMetricsBridge()

  public var onRequestDismiss: (() -> Void)?
  public var onRequestStageChange: ((DockSheetDetentStage) -> Void)?
  public var onBackdropChanged: ((DrawerAxis, CGFloat, Bool) -> Void)?
  public var onExternalDockDragSettled: ((DockSheetDetentStage) -> Void)?
  public var onExternalTrailingDragSettled: ((Bool) -> Void)?
  public var onTrailingInteractiveHUDAlphaChanged: ((CGFloat, Bool) -> Void)?

  private let backdropDismissView = UIControl()
  private let bottomOverscrollBackdropView = UIView()
  private let assemblyContainerView = UIView()
  private let bottomCardClipView = UIView()
  private var hostingController: UIHostingController<AppLibrarySheetView>?
  private var panRecognizer: UIPanGestureRecognizer!

  private var activeAnimator: UIViewPropertyAnimator?
  private var displayLink: CADisplayLink?
  private var lastActivityTimestamp: CFTimeInterval = 0

  private var appliedIsPresented: Bool = false
  private var appliedStage: DockSheetDetentStage = .collapsed
  private var currentAxis: DrawerAxis = .bottom
  private var presentationMode: LauncherPresentationMode = .sessionDrawer

  // Live continuous state: on `.trailing` this is `openProgress` in `[0, 1]`; on `.bottom` this is `visibleHeight` in `pt`.
  private var trailingOpenProgress: CGFloat = 0
  private var bottomVisibleHeight: CGFloat = 0
  private var dragStartTrailingProgress: CGFloat = 1
  private var dragStartTrailingTx: CGFloat = 0
  private var dragStartBottomHeight: CGFloat = 0
  private var isSimulatedGestureActive: Bool = false
  private var isExternalDockDragActive: Bool = false
  private var isExternalTrailingDragActive: Bool = false
  private var lastKnownBoundsSize: CGSize = .zero
  private var lastKnownTrailingCutoutInset: CGFloat = 0

  public var debugBottomVisibleHeight: CGFloat { bottomVisibleHeight }
  public var debugTrailingOpenProgress: CGFloat { trailingOpenProgress }
  public var debugAppliedStage: DockSheetDetentStage { appliedStage }
  public var debugIsAppliedPresented: Bool { appliedIsPresented }
  public var debugIsExternalDockDragActive: Bool { isExternalDockDragActive }
  public var debugIsExternalTrailingDragActive: Bool { isExternalTrailingDragActive }
  public var isAnyInteractiveDragActiveForHUD: Bool {
    isPanActive || isExternalDockDragActive || isExternalTrailingDragActive
  }

  private func currentTrailingCutoutInset() -> CGFloat {
    let insets = view.window?.safeAreaInsets ?? view.safeAreaInsets
    let orientation = view.window?.windowScene?.interfaceOrientation
      ?? SessionSafeAreaMetrics.currentInterfaceOrientation()
    return SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: orientation,
      safeAreaLeading: insets.left,
      safeAreaTrailing: insets.right
    ).trailing
  }

  private func currentTrailingRestingFrame() -> CGRect {
    DrawerAxis.trailing.restingAssemblyFrame(
      in: view.bounds,
      trailingCutoutInset: currentTrailingCutoutInset()
    )
  }

  #if DEBUG
  private var debugSimLink: CADisplayLink?
  private var debugSimStartTime: CFTimeInterval = 0
  private var debugSimMode: String = ""
  #endif

  private var passthroughRoot: DrawerPassthroughRootView {
    view as! DrawerPassthroughRootView
  }

  public override func loadView() {
    overrideUserInterfaceStyle = .dark
    let root = DrawerPassthroughRootView(frame: .zero)
    root.overrideUserInterfaceStyle = .dark
    root.backgroundColor = .clear
    root.isHidden = true
    self.view = root
  }

  public override func viewDidLoad() {
    super.viewDidLoad()

    backdropDismissView.backgroundColor = .clear
    backdropDismissView.addTarget(self, action: #selector(handleBackdropTap), for: .touchUpInside)
    view.addSubview(backdropDismissView)

    bottomOverscrollBackdropView.backgroundColor = .black
    bottomOverscrollBackdropView.isUserInteractionEnabled = false
    bottomOverscrollBackdropView.isHidden = true
    view.addSubview(bottomOverscrollBackdropView)

    assemblyContainerView.backgroundColor = .clear
    assemblyContainerView.clipsToBounds = false
    view.addSubview(assemblyContainerView)

    bottomCardClipView.backgroundColor = .clear
    bottomCardClipView.clipsToBounds = false
    assemblyContainerView.addSubview(bottomCardClipView)

    let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePanGesture(_:)))
    pan.delegate = self
    pan.maximumNumberOfTouches = 2
    assemblyContainerView.addGestureRecognizer(pan)
    self.panRecognizer = pan

    passthroughRoot.liveAssemblyFrameProvider = { [weak self] in
      guard let self else { return .zero }
      return (self.assemblyContainerView.layer.presentation() ?? self.assemblyContainerView.layer).frame
    }

    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("-ui-test-hooks") {
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(handleDebugNotification(_:)),
        name: .veilDebugCommand,
        object: nil
      )
    }
    #endif
  }

  #if DEBUG
  @objc private func handleDebugNotification(_ note: Notification) {
    guard let cmd = note.object as? String else { return }
    handleDebugSimulationCommand(cmd)
  }
  #endif

  public func mountOrUpdateContent(_ rootView: AppLibrarySheetView) {
    if let existing = hostingController {
      existing.rootView = rootView
    } else {
      let hc = UIHostingController(rootView: rootView)
      hc.overrideUserInterfaceStyle = .dark
      hc.view.overrideUserInterfaceStyle = .dark
      hc.view.backgroundColor = .clear
      hc.sizingOptions = []
      hc.safeAreaRegions = []
      addChild(hc)
      bottomCardClipView.addSubview(hc.view)
      hc.didMove(toParent: self)
      self.hostingController = hc
    }
  }

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    backdropDismissView.frame = view.bounds

    let boundsSize = view.bounds.size
    guard boundsSize.width > 10, boundsSize.height > 10 else { return }

    let resolvedAxis = DrawerAxis.resolve(containerSize: boundsSize, traitCollection: traitCollection)
    let resolvedTrailingCutout = currentTrailingCutoutInset()
    let sizeChanged = abs(boundsSize.width - lastKnownBoundsSize.width) > 0.5
      || abs(boundsSize.height - lastKnownBoundsSize.height) > 0.5
    let axisChanged = (resolvedAxis != currentAxis)
    let cutoutChanged = abs(resolvedTrailingCutout - lastKnownTrailingCutoutInset) > 0.5
    lastKnownBoundsSize = boundsSize
    currentAxis = resolvedAxis
    lastKnownTrailingCutoutInset = resolvedTrailingCutout

    if axisChanged {
      if activeAnimator?.isRunning == true {
        activeAnimator?.stopAnimation(true)
        activeAnimator = nil
      }
      let wasExternalDockDrag = isExternalDockDragActive
      let wasExternalTrailingDrag = isExternalTrailingDragActive
      if wasExternalDockDrag || wasExternalTrailingDrag {
        isExternalDockDragActive = false
        isExternalTrailingDragActive = false
        passthroughRoot.isAnimatingDismiss = false
        onTrailingInteractiveHUDAlphaChanged?(1.0, false)
        if wasExternalDockDrag {
          onExternalDockDragSettled?(.collapsed)
        }
        if wasExternalTrailingDrag {
          onExternalTrailingDragSettled?(false)
        }
      }
    }

    if (sizeChanged || axisChanged || cutoutChanged), activeAnimator?.isRunning != true, !isPanActive {
      if appliedIsPresented {
        if presentationMode == .fullScreenEntry {
          applyFullScreenEntryLayoutAndEmit()
        } else {
          switch currentAxis {
          case .trailing:
            trailingOpenProgress = 1.0
            applyTrailingLayout(openProgress: 1.0)
            onBackdropChanged?(.trailing, 1.0, false)
          case .bottom:
            let targetH = targetBottomHeight(for: appliedStage == .collapsed ? .large : appliedStage)
            bottomVisibleHeight = targetH
            applyBottomLayout(visibleHeight: targetH)
            let frac = min(max(targetH / max(1, boundsSize.height), 0), 1)
            onBackdropChanged?(.bottom, frac, false)
            emitBottomMetrics(visibleHeight: targetH)
          }
        }
      } else {
        switch currentAxis {
        case .trailing:
          applyTrailingLayout(openProgress: 0)
        case .bottom:
          applyBottomLayout(visibleHeight: 0)
        }
      }
    }
  }

  public func refreshCutoutLayoutIfNeeded() {
    guard view.bounds.width > 10, view.bounds.height > 10 else { return }
    let resolvedTrailingCutout = currentTrailingCutoutInset()
    guard abs(resolvedTrailingCutout - lastKnownTrailingCutoutInset) > 0.5 else { return }
    lastKnownTrailingCutoutInset = resolvedTrailingCutout
    guard currentAxis == .trailing, activeAnimator?.isRunning != true, !isPanActive else { return }
    if appliedIsPresented {
      if presentationMode == .fullScreenEntry {
        applyFullScreenEntryLayoutAndEmit()
      } else {
        trailingOpenProgress = 1.0
        applyTrailingLayout(openProgress: 1.0)
        onBackdropChanged?(.trailing, 1.0, false)
      }
    } else {
      applyTrailingLayout(openProgress: 0)
    }
  }

  public func syncPresentation(
    isPresented: Bool,
    requestedStage: DockSheetDetentStage,
    presentationMode: LauncherPresentationMode = .sessionDrawer
  ) {
    guard !isExternalDockDragActive && !isExternalTrailingDragActive else { return }
    let boundsSize = view.bounds.size
    if boundsSize.width > 10, boundsSize.height > 10 {
      currentAxis = DrawerAxis.resolve(containerSize: boundsSize, traitCollection: traitCollection)
    }

    let supportsPeek = (presentationMode == .sessionDrawer) && currentAxis.supportsPeekDetent
    let effectiveStage: DockSheetDetentStage = if !isPresented {
      .collapsed
    } else if !supportsPeek {
      .large
    } else {
      requestedStage == .collapsed ? .peek : requestedStage
    }

    let previousMode = self.presentationMode
    guard isPresented != appliedIsPresented || effectiveStage != appliedStage || presentationMode != previousMode else {
      return
    }
    let wasPresented = appliedIsPresented
    self.presentationMode = presentationMode
    appliedIsPresented = isPresented
    appliedStage = effectiveStage

    guard view.bounds.width > 10, view.bounds.height > 10 else {
      passthroughRoot.isHidden = !isPresented
      passthroughRoot.interceptsTouches = isPresented
      return
    }

    if isPresented {
      activeAnimator?.stopAnimation(true)
      activeAnimator = nil
      assemblyContainerView.alpha = 1.0
      passthroughRoot.isHidden = false
      passthroughRoot.interceptsTouches = true
      passthroughRoot.isAnimatingDismiss = false

      if presentationMode == .fullScreenEntry {
        applyFullScreenEntryLayoutAndEmit()
      } else {
        if !wasPresented {
          // Place at exact offscreen starting coordinates before running spring-in
          switch currentAxis {
          case .trailing:
            trailingOpenProgress = 0
            applyTrailingLayout(openProgress: 0)
            assemblyContainerView.layoutIfNeeded()
          case .bottom:
            bottomVisibleHeight = 0
            applyBottomLayout(visibleHeight: 0)
            assemblyContainerView.layoutIfNeeded()
          }
        }
        animateToRestingState(isOpen: true, stage: effectiveStage, initialVelocity: .zero)
      }
    } else if wasPresented {
      onTrailingInteractiveHUDAlphaChanged?(1.0, true)
      passthroughRoot.interceptsTouches = false
      if previousMode == .fullScreenEntry || presentationMode == .fullScreenEntry {
        animateDismissFromFullScreenEntry()
      } else {
        animateToRestingState(isOpen: false, stage: .collapsed, initialVelocity: .zero)
      }
    }
  }

  // MARK: - Axis Geometry & Unified Spring Animator

  private func applyFullScreenEntryLayoutAndEmit() {
    assemblyContainerView.transform = .identity
    assemblyContainerView.alpha = 1.0
    assemblyContainerView.clipsToBounds = false
    assemblyContainerView.layer.cornerRadius = 0
    assemblyContainerView.layer.borderWidth = 0
    assemblyContainerView.layer.borderColor = nil
    bottomOverscrollBackdropView.isHidden = true
    assemblyContainerView.frame = view.bounds
    bottomCardClipView.clipsToBounds = false
    bottomCardClipView.layer.cornerRadius = 0
    bottomCardClipView.layer.borderWidth = 0
    bottomCardClipView.layer.borderColor = nil
    bottomCardClipView.frame = assemblyContainerView.bounds
    hostingController?.view.frame = bottomCardClipView.bounds
    assemblyContainerView.layoutIfNeeded()

    switch currentAxis {
    case .trailing:
      trailingOpenProgress = 1.0
      onBackdropChanged?(.trailing, 1.0, false)
    case .bottom:
      bottomVisibleHeight = view.bounds.height
      onBackdropChanged?(.bottom, 1.0, false)
      emitBottomMetrics(visibleHeight: view.bounds.height)
    }
  }

  private func animateDismissFromFullScreenEntry() {
    activeAnimator?.stopAnimation(true)
    stopDisplayLink()
    let axis = currentAxis
    let timing = DrawerAxis.makeSpringTimingParameters(response: 0.20, dampingFraction: 0.98)
    let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
    animator.addAnimations { [weak self] in
      guard let self else { return }
      self.assemblyContainerView.alpha = 0.0
      self.assemblyContainerView.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
    }
    animator.addCompletion { [weak self] _ in
      guard let self else { return }
      if !self.appliedIsPresented {
        self.passthroughRoot.isHidden = true
        self.passthroughRoot.interceptsTouches = false
        self.bottomOverscrollBackdropView.isHidden = true
        self.assemblyContainerView.alpha = 1.0
        self.assemblyContainerView.transform = .identity
        self.trailingOpenProgress = 0
        self.bottomVisibleHeight = 0
        self.onBackdropChanged?(axis, 0, false)
      }
    }
    activeAnimator = animator
    animator.startAnimation()
  }

  private func peekBottomHeight() -> CGFloat {
    round(max(1, view.bounds.height) * DockSheetDetentStage.peekFraction)
  }

  private func largeBottomHeight() -> CGFloat {
    DrawerAxis.bottom.restingAssemblyFrame(in: view.bounds, topSafeArea: view.safeAreaInsets.top).height
  }

  private func targetBottomHeight(for stage: DockSheetDetentStage) -> CGFloat {
    switch stage {
    case .collapsed:
      return 0
    case .peek:
      return peekBottomHeight()
    case .large:
      return largeBottomHeight()
    }
  }

  private func applyTrailingLayout(openProgress rawProgress: CGFloat) {
    let resting = currentTrailingRestingFrame()
    assemblyContainerView.clipsToBounds = false
    assemblyContainerView.layer.cornerRadius = 0
    assemblyContainerView.layer.borderWidth = 0
    assemblyContainerView.layer.borderColor = nil
    bottomOverscrollBackdropView.isHidden = true

    let targetCenter = CGPoint(x: resting.midX, y: resting.midY)
    if abs(assemblyContainerView.bounds.width - resting.width) > 0.5
      || abs(assemblyContainerView.bounds.height - resting.height) > 0.5
      || abs(assemblyContainerView.center.x - targetCenter.x) > 0.5
      || abs(assemblyContainerView.center.y - targetCenter.y) > 0.5
    {
      assemblyContainerView.transform = .identity
      assemblyContainerView.frame = resting
    }
    bottomCardClipView.clipsToBounds = false
    bottomCardClipView.layer.cornerRadius = 0
    bottomCardClipView.layer.borderWidth = 0
    bottomCardClipView.layer.borderColor = nil
    if abs(bottomCardClipView.bounds.width - resting.width) > 0.5
      || abs(bottomCardClipView.bounds.height - resting.height) > 0.5
      || abs(bottomCardClipView.center.x - resting.width * 0.5) > 0.5
      || abs(bottomCardClipView.center.y - resting.height * 0.5) > 0.5
    {
      bottomCardClipView.frame = assemblyContainerView.bounds
    }
    if let hcView = hostingController?.view,
       abs(hcView.bounds.width - resting.width) > 0.5
         || abs(hcView.bounds.height - resting.height) > 0.5
         || abs(hcView.center.x - resting.width * 0.5) > 0.5
         || abs(hcView.center.y - resting.height * 0.5) > 0.5
    {
      hcView.frame = bottomCardClipView.bounds
    }

    let tx = DrawerAxis.trailing.translation(forOpenProgress: rawProgress, travelDistance: resting.width).x
    assemblyContainerView.transform = CGAffineTransform(translationX: tx, y: 0)
  }

  private func applyBottomLayout(
    visibleHeight rawHeight: CGFloat,
    keepOverscrollBackdropAlive: Bool = false,
    updateClipChrome: Bool = true
  ) {
    let W = view.bounds.width
    let H = view.bounds.height
    guard W > 1, H > 1 else { return }
    let largeH = largeBottomHeight()
    let clamped = max(0, rawHeight)
    let fraction = min(max(clamped / max(1, H), 0), 1)

    assemblyContainerView.clipsToBounds = false
    assemblyContainerView.layer.cornerRadius = 0
    assemblyContainerView.layer.borderWidth = 0
    assemblyContainerView.layer.borderColor = nil

    let targetSize = CGSize(width: W, height: largeH)
    let targetCenter = CGPoint(x: W * 0.5, y: H - largeH * 0.5)
    if abs(assemblyContainerView.bounds.width - targetSize.width) > 0.5
      || abs(assemblyContainerView.bounds.height - targetSize.height) > 0.5
      || abs(assemblyContainerView.center.x - targetCenter.x) > 0.5
      || abs(assemblyContainerView.center.y - targetCenter.y) > 0.5
    {
      assemblyContainerView.transform = .identity
      assemblyContainerView.frame = CGRect(x: 0, y: H - largeH, width: W, height: largeH)
    }
    if let hcView = hostingController?.view,
       abs(hcView.bounds.width - W) > 0.5 || abs(hcView.bounds.height - largeH) > 0.5
    {
      hcView.bounds = CGRect(x: 0, y: 0, width: W, height: largeH)
    }
    if updateClipChrome {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      applyBottomCardChrome(forFraction: fraction)
      CATransaction.commit()
    }

    let ty = largeH - clamped
    assemblyContainerView.transform = CGAffineTransform(translationX: 0, y: ty)
    if ty < -0.5 {
      bottomOverscrollBackdropView.isHidden = false
      bottomOverscrollBackdropView.frame = CGRect(x: 0, y: H + ty - 2, width: W, height: max(24, -ty + 24))
    } else if !keepOverscrollBackdropAlive {
      bottomOverscrollBackdropView.isHidden = true
    }
  }

  /// Applies continuous GPU-backed `.peek` floating-card horizontal inset (`8pt` -> `0pt`),
  /// continuous corner radius (`28pt` -> `0pt`), and border opacity directly on `bottomCardClipView`
  /// while `hostingController.view` remains pinned at `(W, largeH)` with zero SwiftUI rebuilds.
  private func applyBottomCardChrome(forFraction rawFraction: CGFloat) {
    let W = view.bounds.width
    let largeH = largeBottomHeight()
    guard W > 1, largeH > 1 else { return }
    let fraction = min(max(rawFraction, 0), 1)
    let fullScreenProgress = (presentationMode == .fullScreenEntry)
      ? 1.0
      : DrawerBottomFullScreenChromeSpec.progress(forSheetFraction: fraction)
    let horizontalInset = (presentationMode == .fullScreenEntry)
      ? 0
      : DrawerBottomFullScreenChromeSpec.horizontalInset(forProgress: fullScreenProgress)
    let cornerRadius = DrawerBottomFullScreenChromeSpec.cornerRadius(forProgress: fullScreenProgress)
    let borderOpacity = (presentationMode == .fullScreenEntry)
      ? 0
      : DrawerBottomFullScreenChromeSpec.borderOpacity(forProgress: fullScreenProgress)

    let clipWidth = max(1, W - horizontalInset * 2)
    bottomCardClipView.bounds = CGRect(x: 0, y: 0, width: clipWidth, height: largeH)
    bottomCardClipView.center = CGPoint(x: W * 0.5, y: largeH * 0.5)
    bottomCardClipView.clipsToBounds = (horizontalInset > 0.01 || cornerRadius > 0.01)
    bottomCardClipView.layer.cornerCurve = .continuous
    bottomCardClipView.layer.maskedCorners = DrawerAxis.bottom.maskedCorners
    bottomCardClipView.layer.cornerRadius = cornerRadius
    if borderOpacity > 0.002 {
      bottomCardClipView.layer.borderWidth = 0.85
      bottomCardClipView.layer.borderColor = UIColor.white.withAlphaComponent(borderOpacity).cgColor
    } else {
      bottomCardClipView.layer.borderWidth = 0
      bottomCardClipView.layer.borderColor = nil
    }
    if let hcView = hostingController?.view {
      if abs(hcView.bounds.width - W) > 0.5 || abs(hcView.bounds.height - largeH) > 0.5 {
        hcView.bounds = CGRect(x: 0, y: 0, width: W, height: largeH)
      }
      let targetCenter = CGPoint(x: clipWidth * 0.5, y: largeH * 0.5)
      if abs(hcView.center.x - targetCenter.x) > 0.2 || abs(hcView.center.y - targetCenter.y) > 0.2 {
        hcView.center = targetCenter
      }
    }
  }

  private func animateToRestingState(
    isOpen: Bool,
    stage: DockSheetDetentStage,
    initialVelocity: CGVector
  ) {
    activeAnimator?.stopAnimation(true)
    startDisplayLinkIfNeeded()
    lastActivityTimestamp = CACurrentMediaTime()

    let axis = currentAxis
    passthroughRoot.isAnimatingDismiss = !isOpen
    let timing = DrawerAxis.makeSpringTimingParameters(initialVelocity: initialVelocity)
    let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
    let hadOverscrollBackdrop = !bottomOverscrollBackdropView.isHidden

    animator.addAnimations { [weak self] in
      guard let self else { return }
      switch axis {
      case .trailing:
        let targetProgress: CGFloat = isOpen ? 1.0 : 0.0
        self.trailingOpenProgress = targetProgress
        self.applyTrailingLayout(openProgress: targetProgress)
      case .bottom:
        let targetH = isOpen ? self.targetBottomHeight(for: stage) : 0
        self.bottomVisibleHeight = targetH
        self.applyBottomLayout(
          visibleHeight: targetH,
          keepOverscrollBackdropAlive: hadOverscrollBackdrop,
          updateClipChrome: false
        )
      }
    }

    animator.addCompletion { [weak self] _ in
      guard let self else { return }
      self.lastActivityTimestamp = CACurrentMediaTime()
      self.passthroughRoot.isAnimatingDismiss = false
      if self.assemblyContainerView.transform.ty >= -0.5 {
        self.bottomOverscrollBackdropView.isHidden = true
      }
      if !self.appliedIsPresented {
        self.passthroughRoot.isHidden = true
        self.passthroughRoot.interceptsTouches = false
        self.bottomOverscrollBackdropView.isHidden = true
        if self.currentAxis == .bottom {
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          self.applyBottomCardChrome(forFraction: 0)
          CATransaction.commit()
        }
        self.onBackdropChanged?(axis, 0, false)
      } else {
        switch self.currentAxis {
        case .trailing:
          self.onBackdropChanged?(.trailing, 1.0, false)
        case .bottom:
          let targetH = self.targetBottomHeight(for: self.appliedStage)
          let frac = min(max(targetH / max(1, self.view.bounds.height), 0), 1)
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          self.applyBottomCardChrome(forFraction: frac)
          CATransaction.commit()
          self.onBackdropChanged?(.bottom, frac, false)
          self.emitBottomMetrics(visibleHeight: targetH)
        }
      }
    }

    activeAnimator = animator
    animator.startAnimation()
  }

  // MARK: - Live Presentation Layer DisplayLink

  private var isPanActive: Bool {
    if isSimulatedGestureActive || isExternalDockDragActive || isExternalTrailingDragActive { return true }
    guard let state = panRecognizer?.state else { return false }
    return state == .began || state == .changed
  }

  private func startDisplayLinkIfNeeded() {
    guard displayLink == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(handleDisplayLinkTick(_:)))
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  private func stopDisplayLink() {
    displayLink?.invalidate()
    displayLink = nil
  }

  @objc private func handleDisplayLinkTick(_ link: CADisplayLink) {
    let bounds = view.bounds
    guard bounds.width > 10, bounds.height > 10 else { return }

    let presFrame = (assemblyContainerView.layer.presentation() ?? assemblyContainerView.layer).frame
    let animatorRunning = (activeAnimator?.isRunning == true)
    if animatorRunning || isPanActive {
      lastActivityTimestamp = link.timestamp
    }

    switch currentAxis {
    case .trailing:
      let resting = currentTrailingRestingFrame()
      let liveTx = max(0, presFrame.minX - resting.minX)
      let liveProgress = min(max(1.0 - liveTx / max(1, resting.width), 0), 1)
      onBackdropChanged?(.trailing, appliedIsPresented || animatorRunning || isPanActive ? liveProgress : 0, false)

    case .bottom:
      let liveVisH = max(0, bounds.height - presFrame.minY)
      let liveFraction = min(max(liveVisH / max(1, bounds.height), 0), 1)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      applyBottomCardChrome(forFraction: liveFraction)
      CATransaction.commit()
      onBackdropChanged?(.bottom, appliedIsPresented || animatorRunning || isPanActive ? liveFraction : 0, false)
      emitBottomMetrics(visibleHeight: liveVisH)
    }

    // Keep ticking briefly (80ms) after motion/gesture stops to flush final settled metrics, then go completely idle.
    if !animatorRunning && !isPanActive && (link.timestamp - lastActivityTimestamp) > 0.08 {
      stopDisplayLink()
    }
  }

  private func emitBottomMetrics(visibleHeight: CGFloat) {
    let H = max(1, view.bounds.height)
    let fraction = min(max(visibleHeight / H, 0), 1)
    metricsBridge.onBottomMetrics?(fraction, visibleHeight, H, appliedStage, isPanActive)
  }

  // MARK: - Unified Axis-Projected Gesture Handling (`30%` or `800 pt/s`)

  @objc private func handleBackdropTap() {
    guard appliedIsPresented else { return }
    HapticFeedback.shared.impact(.light)
    onRequestDismiss?()
  }

  public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard gestureRecognizer === panRecognizer else { return true }
    let canCatchTrailingDismiss = (currentAxis == .trailing && activeAnimator?.isRunning == true && !passthroughRoot.isHidden)
    guard appliedIsPresented || canCatchTrailingDismiss else { return true }
    if presentationMode == .fullScreenEntry {
      return false
    }
    let v = panRecognizer.velocity(in: view)
    switch currentAxis {
    case .trailing:
      // Strictly horizontal pan so vertical scrolling inside all 3 columns is completely unimpeded.
      return abs(v.x) > abs(v.y) * 1.15
    case .bottom:
      guard abs(v.y) > abs(v.x) * 1.15 else { return false }
      let location = panRecognizer.location(in: assemblyContainerView)
      if let hitView = assemblyContainerView.hitTest(location, with: nil),
         let verticalScroll = enclosingVerticalScrollView(from: hitView)
      {
        let atTop = verticalScroll.contentOffset.y <= -verticalScroll.adjustedContentInset.top + 1.5
        if appliedStage == .large {
          // At .large, only capture downward drag when vertical scroll view is already at top.
          return v.y > 0 && atTop
        }
      }
      return true
    }
  }

  public func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    guard gestureRecognizer === panRecognizer,
          appliedIsPresented,
          presentationMode == .sessionDrawer,
          currentAxis == .bottom,
          otherGestureRecognizer is UIPanGestureRecognizer,
          let scroll = otherGestureRecognizer.view as? UIScrollView,
          scroll !== assemblyContainerView,
          scroll.isScrollEnabled,
          scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height + 1
    else {
      return false
    }
    return true
  }

  private func enclosingVerticalScrollView(from startView: UIView) -> UIScrollView? {
    var cursor: UIView? = startView
    while let current = cursor, current !== assemblyContainerView {
      if let scroll = current as? UIScrollView,
         scroll.isScrollEnabled,
         scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height + 1
      {
        return scroll
      }
      cursor = current.superview
    }
    return nil
  }

  @objc private func handlePanGesture(_ pan: UIPanGestureRecognizer) {
    let t = pan.translation(in: view)
    let v = pan.velocity(in: view)

    switch pan.state {
    case .began:
      beginInteractiveDrag()
    case .changed:
      updateInteractiveDrag(translation: t)
    case .ended, .cancelled, .failed:
      endInteractiveDrag(translation: t, velocity: v)
    default:
      break
    }
  }

  public func beginInteractiveDrag() {
    HapticFeedback.shared.prepare()
    activeAnimator?.stopAnimation(true)
    activeAnimator = nil
    startDisplayLinkIfNeeded()
    lastActivityTimestamp = CACurrentMediaTime()

    let presFrame = (assemblyContainerView.layer.presentation() ?? assemblyContainerView.layer).frame
    switch currentAxis {
    case .trailing:
      let resting = currentTrailingRestingFrame()
      let panelW = max(1, resting.width)
      let liveTx = min(max(presFrame.minX - resting.minX, 0), panelW)
      passthroughRoot.isAnimatingDismiss = false
      passthroughRoot.interceptsTouches = true
      trailingOpenProgress = min(max(1.0 - liveTx / panelW, 0), 1)
      dragStartTrailingProgress = trailingOpenProgress
      dragStartTrailingTx = liveTx
      applyTrailingLayout(openProgress: trailingOpenProgress)
    case .bottom:
      assemblyContainerView.endEditing(true)
      bottomVisibleHeight = max(0, view.bounds.height - presFrame.minY)
      dragStartBottomHeight = bottomVisibleHeight
      applyBottomLayout(visibleHeight: bottomVisibleHeight)
    }
  }

  public func updateInteractiveDrag(translation: CGPoint) {
    lastActivityTimestamp = CACurrentMediaTime()
    switch currentAxis {
    case .trailing:
      let resting = currentTrailingRestingFrame()
      let panelW = max(1, resting.width)
      let rawTx = dragStartTrailingTx + translation.x
      let dismissDistance: CGFloat
      if rawTx < 0 {
        // Progressive Apple rubber-band resistance when over-dragging past fully open.
        let bandedTx = DrawerAxis.rubberBand(offset: rawTx, dimension: min(160, panelW * 0.25))
        applyTrailingLayout(openProgress: 1.0)
        assemblyContainerView.transform = CGAffineTransform(translationX: bandedTx, y: 0)
        trailingOpenProgress = 1.0
        dismissDistance = 0
        onBackdropChanged?(.trailing, 1.0, false)
      } else {
        let clampedTx = min(rawTx, panelW)
        let progress = min(max(1.0 - clampedTx / panelW, 0), 1)
        trailingOpenProgress = progress
        dismissDistance = max(0, clampedTx)
        applyTrailingLayout(openProgress: progress)
        onBackdropChanged?(.trailing, progress, false)
      }
      let hudAlpha: CGFloat = dismissDistance > 0.5 ? max(0.0, 1.0 - dismissDistance / 72.0) : 1.0
      onTrailingInteractiveHUDAlphaChanged?(hudAlpha, false)

    case .bottom:
      let largeH = largeBottomHeight()
      let rawH = dragStartBottomHeight - translation.y
      let clampedH: CGFloat = if rawH > largeH {
        largeH + DrawerAxis.rubberBand(offset: rawH - largeH, dimension: min(160, largeH * 0.22))
      } else {
        max(0, rawH)
      }
      bottomVisibleHeight = clampedH
      applyBottomLayout(visibleHeight: clampedH)
      let frac = min(max(clampedH / max(1, view.bounds.height), 0), 1)
      onBackdropChanged?(.bottom, frac, false)
      emitBottomMetrics(visibleHeight: clampedH)
    }
  }

  public func endInteractiveDrag(translation: CGPoint, velocity: CGPoint) {
    _ = translation
    lastActivityTimestamp = CACurrentMediaTime()
    switch currentAxis {
    case .trailing:
      let wasPresentedBeforeEnd = appliedIsPresented
      let resting = currentTrailingRestingFrame()
      let panelW = max(1, resting.width)
      let currentTx = assemblyContainerView.transform.tx
      let projectedTx = DrawerAxis.projectedOffset(current: currentTx, velocity: velocity.x)
      let dismissMidpoint = min(panelW * 0.5, 380)
      let shouldDismiss = projectedTx >= dismissMidpoint
      let targetTx: CGFloat = shouldDismiss ? panelW : 0
      let vx = DrawerAxis.normalizedSpringVelocity(
        velocityAlongAxis: velocity.x,
        current: currentTx,
        target: targetTx
      )
      onTrailingInteractiveHUDAlphaChanged?(1.0, true)
      if shouldDismiss {
        HapticFeedback.shared.impact(.light)
        appliedIsPresented = false
        appliedStage = .collapsed
        passthroughRoot.interceptsTouches = false
        passthroughRoot.isAnimatingDismiss = true
        animateToRestingState(isOpen: false, stage: .collapsed, initialVelocity: CGVector(dx: vx, dy: 0))
        if wasPresentedBeforeEnd {
          onRequestDismiss?()
        } else {
          onExternalTrailingDragSettled?(false)
        }
      } else {
        appliedIsPresented = true
        appliedStage = .large
        passthroughRoot.interceptsTouches = true
        passthroughRoot.isAnimatingDismiss = false
        animateToRestingState(isOpen: true, stage: .large, initialVelocity: CGVector(dx: vx, dy: 0))
        if !wasPresentedBeforeEnd {
          onExternalTrailingDragSettled?(true)
        }
      }

    case .bottom:
      onTrailingInteractiveHUDAlphaChanged?(1.0, true)
      let peekH = peekBottomHeight()
      let largeH = largeBottomHeight()
      let currentH = bottomVisibleHeight
      let projectedH = DrawerAxis.projectedOffset(current: currentH, velocity: -velocity.y)
      let targetStage: DockSheetDetentStage
      if projectedH < peekH * 0.5 {
        if appliedStage == .large && currentH >= peekH * 0.92 && projectedH >= peekH * 0.35 {
          targetStage = .peek
        } else {
          targetStage = .collapsed
        }
      } else if projectedH < (peekH + largeH) * 0.5 {
        targetStage = .peek
      } else {
        targetStage = .large
      }

      let targetH = targetBottomHeight(for: targetStage)
      let vy = DrawerAxis.normalizedSpringVelocity(
        velocityAlongAxis: velocity.y,
        current: largeH - currentH,
        target: largeH - targetH
      )
      let initialVelocity = CGVector(dx: 0, dy: vy)

      switch targetStage {
      case .collapsed:
        HapticFeedback.shared.impact(.light)
        appliedIsPresented = false
        appliedStage = .collapsed
        passthroughRoot.interceptsTouches = false
        animateToRestingState(isOpen: false, stage: .collapsed, initialVelocity: initialVelocity)
        onRequestDismiss?()
      case .peek, .large:
        if targetStage != appliedStage {
          HapticFeedback.shared.impact(.light)
          appliedStage = targetStage
          onRequestStageChange?(targetStage)
        }
        emitBottomMetrics(visibleHeight: currentH)
        animateToRestingState(isOpen: true, stage: targetStage, initialVelocity: initialVelocity)
      }
    }
  }

  // MARK: - Continuous External Bottom Dock / Grabber Interactive Pan

  public func beginExternalBottomDockDrag() {
    let boundsSize = view.bounds.size
    guard boundsSize.width > 10, boundsSize.height > 10 else { return }
    currentAxis = DrawerAxis.resolve(containerSize: boundsSize, traitCollection: traitCollection)
    guard currentAxis == .bottom else { return }

    HapticFeedback.shared.prepare()
    activeAnimator?.stopAnimation(true)
    activeAnimator = nil
    presentationMode = .sessionDrawer
    isExternalDockDragActive = true
    appliedIsPresented = false
    appliedStage = .collapsed
    assemblyContainerView.alpha = 1.0
    passthroughRoot.isHidden = false
    passthroughRoot.interceptsTouches = false
    bottomVisibleHeight = 0
    dragStartBottomHeight = 0
    applyBottomLayout(visibleHeight: 0)
    assemblyContainerView.layoutIfNeeded()
    startDisplayLinkIfNeeded()
    lastActivityTimestamp = CACurrentMediaTime()
    onBackdropChanged?(.bottom, 0, false)
    emitBottomMetrics(visibleHeight: 0)
  }

  @discardableResult
  public func updateExternalBottomDockDrag(translationY: CGFloat) -> CGFloat {
    guard isExternalDockDragActive, currentAxis == .bottom else { return bottomVisibleHeight }
    lastActivityTimestamp = CACurrentMediaTime()
    let largeH = largeBottomHeight()
    let rawH = dragStartBottomHeight - translationY
    let clampedH: CGFloat = if rawH > largeH {
      largeH + DrawerAxis.rubberBand(offset: rawH - largeH, dimension: min(160, largeH * 0.22))
    } else {
      max(0, rawH)
    }
    bottomVisibleHeight = clampedH
    applyBottomLayout(visibleHeight: clampedH)
    let frac = min(max(clampedH / max(1, view.bounds.height), 0), 1)
    onBackdropChanged?(.bottom, frac, false)
    emitBottomMetrics(visibleHeight: clampedH)
    return clampedH
  }

  public func endExternalBottomDockDrag(translationY: CGFloat, velocityY: CGFloat) {
    guard isExternalDockDragActive else { return }
    guard currentAxis == .bottom else {
      isExternalDockDragActive = false
      appliedIsPresented = false
      appliedStage = .collapsed
      passthroughRoot.interceptsTouches = false
      passthroughRoot.isAnimatingDismiss = false
      bottomVisibleHeight = 0
      trailingOpenProgress = 0
      passthroughRoot.isHidden = true
      onTrailingInteractiveHUDAlphaChanged?(1.0, true)
      onBackdropChanged?(currentAxis, 0, false)
      onExternalDockDragSettled?(.collapsed)
      return
    }
    _ = translationY
    isExternalDockDragActive = false
    lastActivityTimestamp = CACurrentMediaTime()

    let peekH = peekBottomHeight()
    let largeH = largeBottomHeight()
    let currentH = bottomVisibleHeight
    let projectedH = DrawerAxis.projectedOffset(current: currentH, velocity: -velocityY)
    let toPeekThreshold = min(peekH * 0.45, 160)
    let toLargeThreshold = (peekH + largeH) * 0.5

    let targetStage: DockSheetDetentStage
    if projectedH >= toLargeThreshold {
      targetStage = (currentH >= peekH * 0.45 || projectedH >= largeH * 0.85) ? .large : .peek
    } else if projectedH >= toPeekThreshold {
      targetStage = .peek
    } else {
      targetStage = .collapsed
    }

    let targetH = targetBottomHeight(for: targetStage)
    let vy = DrawerAxis.normalizedSpringVelocity(
      velocityAlongAxis: velocityY,
      current: largeH - currentH,
      target: largeH - targetH
    )
    let initialVelocity = CGVector(dx: 0, dy: vy)

    switch targetStage {
    case .collapsed:
      appliedIsPresented = false
      appliedStage = .collapsed
      passthroughRoot.interceptsTouches = false
      animateToRestingState(isOpen: false, stage: .collapsed, initialVelocity: initialVelocity)
      onExternalDockDragSettled?(.collapsed)

    case .peek, .large:
      HapticFeedback.shared.impact(.light)
      appliedIsPresented = true
      appliedStage = targetStage
      passthroughRoot.interceptsTouches = true
      emitBottomMetrics(visibleHeight: currentH)
      animateToRestingState(isOpen: true, stage: targetStage, initialVelocity: initialVelocity)
      onExternalDockDragSettled?(targetStage)
    }
  }

  // MARK: - Continuous External Trailing-Edge Interactive Pan (Landscape)

  public func beginExternalTrailingEdgeDrag() {
    let boundsSize = view.bounds.size
    guard boundsSize.width > 10, boundsSize.height > 10 else { return }
    currentAxis = DrawerAxis.resolve(containerSize: boundsSize, traitCollection: traitCollection)
    guard currentAxis == .trailing else { return }

    let resting = currentTrailingRestingFrame()
    let panelW = max(1, resting.width)
    let startTx: CGFloat = if !passthroughRoot.isHidden && (activeAnimator?.isRunning == true || passthroughRoot.isAnimatingDismiss) {
      {
        let presFrame = (assemblyContainerView.layer.presentation() ?? assemblyContainerView.layer).frame
        return min(max(presFrame.minX - resting.minX, 0), panelW)
      }()
    } else {
      panelW
    }

    HapticFeedback.shared.prepare()
    activeAnimator?.stopAnimation(true)
    activeAnimator = nil
    presentationMode = .sessionDrawer
    isExternalTrailingDragActive = true
    appliedIsPresented = false
    appliedStage = .collapsed
    assemblyContainerView.alpha = 1.0
    passthroughRoot.isHidden = false
    passthroughRoot.interceptsTouches = false
    passthroughRoot.isAnimatingDismiss = false
    dragStartTrailingTx = startTx
    let initialProgress = min(max(1.0 - startTx / panelW, 0), 1)
    trailingOpenProgress = initialProgress
    applyTrailingLayout(openProgress: initialProgress)
    assemblyContainerView.layoutIfNeeded()
    startDisplayLinkIfNeeded()
    lastActivityTimestamp = CACurrentMediaTime()
    onBackdropChanged?(.trailing, initialProgress, false)
  }

  @discardableResult
  public func updateExternalTrailingEdgeDrag(translationX: CGFloat) -> CGFloat {
    guard isExternalTrailingDragActive, currentAxis == .trailing else { return 0 }
    lastActivityTimestamp = CACurrentMediaTime()
    let resting = currentTrailingRestingFrame()
    let panelW = max(1, resting.width)
    let rawTx = dragStartTrailingTx + translationX
    if rawTx < 0 {
      let bandedTx = DrawerAxis.rubberBand(offset: rawTx, dimension: min(160, panelW * 0.25))
      applyTrailingLayout(openProgress: 1.0)
      assemblyContainerView.transform = CGAffineTransform(translationX: bandedTx, y: 0)
      trailingOpenProgress = 1.0
      onBackdropChanged?(.trailing, 1.0, false)
      return panelW - bandedTx
    } else {
      let clampedTx = min(rawTx, panelW)
      let progress = min(max(1.0 - clampedTx / panelW, 0), 1)
      trailingOpenProgress = progress
      applyTrailingLayout(openProgress: progress)
      onBackdropChanged?(.trailing, progress, false)
      return panelW - clampedTx
    }
  }

  public func endExternalTrailingEdgeDrag(translationX: CGFloat, velocityX: CGFloat) {
    guard isExternalTrailingDragActive else { return }
    guard currentAxis == .trailing else {
      isExternalTrailingDragActive = false
      appliedIsPresented = false
      appliedStage = .collapsed
      passthroughRoot.interceptsTouches = false
      passthroughRoot.isAnimatingDismiss = false
      bottomVisibleHeight = 0
      trailingOpenProgress = 0
      passthroughRoot.isHidden = true
      onTrailingInteractiveHUDAlphaChanged?(1.0, true)
      onBackdropChanged?(currentAxis, 0, false)
      onExternalTrailingDragSettled?(false)
      return
    }
    _ = translationX
    isExternalTrailingDragActive = false
    lastActivityTimestamp = CACurrentMediaTime()

    let resting = currentTrailingRestingFrame()
    let panelW = max(1, resting.width)
    let currentTx = assemblyContainerView.transform.tx
    let projectedTx = DrawerAxis.projectedOffset(current: currentTx, velocity: velocityX)
    let openThresholdWidth = min(panelW * 0.35, 220)
    let shouldOpen = (panelW - projectedTx) >= openThresholdWidth
    let targetTx: CGFloat = shouldOpen ? 0 : panelW
    let vx = DrawerAxis.normalizedSpringVelocity(
      velocityAlongAxis: velocityX,
      current: currentTx,
      target: targetTx
    )
    let initialVelocity = CGVector(dx: vx, dy: 0)

    if shouldOpen {
      HapticFeedback.shared.impact(.light)
      appliedIsPresented = true
      appliedStage = .large
      passthroughRoot.interceptsTouches = true
      passthroughRoot.isAnimatingDismiss = false
      animateToRestingState(isOpen: true, stage: .large, initialVelocity: initialVelocity)
      onExternalTrailingDragSettled?(true)
    } else {
      appliedIsPresented = false
      appliedStage = .collapsed
      passthroughRoot.interceptsTouches = false
      passthroughRoot.isAnimatingDismiss = true
      animateToRestingState(isOpen: false, stage: .collapsed, initialVelocity: initialVelocity)
      onExternalTrailingDragSettled?(false)
    }
  }

  #if DEBUG
  private func handleDebugSimulationCommand(_ cmd: String) {
    guard appliedIsPresented, presentationMode != .fullScreenEntry else { return }
    if cmd == "simulateDrawerInteractiveDragBounce" || cmd == "simulateDrawerInteractiveSwipeClose" {
      debugSimLink?.invalidate()
      debugSimMode = cmd
      debugSimStartTime = CACurrentMediaTime()
      isSimulatedGestureActive = true
      beginInteractiveDrag()
      let link = CADisplayLink(target: self, selector: #selector(handleDebugSimTick(_:)))
      link.add(to: .main, forMode: .common)
      debugSimLink = link
    }
  }

  @objc private func handleDebugSimTick(_ link: CADisplayLink) {
    let elapsed = link.timestamp - debugSimStartTime
    let panelW = DrawerAxis.trailingPanelWidth(screenWidth: view.bounds.width)
    let peekH = peekBottomHeight()
    let isBounce = (debugSimMode == "simulateDrawerInteractiveDragBounce")
    let duration: Double = isBounce ? 0.36 : 0.38
    let targetFraction: CGFloat = isBounce ? 0.21 : 0.44

    if elapsed < duration {
      let rawT = CGFloat(elapsed / duration)
      // Smooth ease-out follow-finger trajectory
      let eased = 1.0 - pow(1.0 - rawT, 2.2)
      switch currentAxis {
      case .trailing:
        updateInteractiveDrag(translation: CGPoint(x: panelW * targetFraction * eased, y: 0))
      case .bottom:
        updateInteractiveDrag(translation: CGPoint(x: 0, y: peekH * targetFraction * eased))
      }
    } else {
      link.invalidate()
      debugSimLink = nil
      isSimulatedGestureActive = false
      switch currentAxis {
      case .trailing:
        let finalDx = panelW * targetFraction
        let releaseVx: CGFloat = isBounce ? 0 : 940
        endInteractiveDrag(translation: CGPoint(x: finalDx, y: 0), velocity: CGPoint(x: releaseVx, y: 0))
      case .bottom:
        let finalDy = peekH * targetFraction
        let releaseVy: CGFloat = isBounce ? 0 : 940
        endInteractiveDrag(translation: CGPoint(x: 0, y: finalDy), velocity: CGPoint(x: 0, y: releaseVy))
      }
    }
  }
  #endif
}

/// SwiftUI bridge mounting the single axis-parameterized `DrawerPresentationController` over the live session canvas.
public struct UnifiedDrawerPresentationHost: UIViewControllerRepresentable {
  public let session: PinnaceSessionClient
  @Binding public var isPresented: Bool
  @Binding public var selectedDetent: PresentationDetent
  public let containerSize: CGSize
  public let safeAreaMetrics: SessionSafeAreaMetrics
  public let settings: AppSettings
  @Binding public var isKeyboardVisible: Bool
  public let videoDimensions: CGSize
  public let toastMessage: String?
  public let toastSymbol: String
  public var presentationMode: LauncherPresentationMode = .sessionDrawer
  public let onSwitchInteractionMode: (InteractionMode) -> Void
  public let onOpenClipboard: () -> Void
  public let onOpenSettings: () -> Void
  public let onRequestScreenSize: (DisplayPreset) -> Void
  public var isExternalDisplayOutputting: Bool = false
  public var onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)? = nil
  public var onWillDisconnect: () -> Void
  public var onLaunchTransitionIntent: ((WindowLaunchTransitionIntent) -> Void)? = nil
  public var onMoreButtonRectChanged: ((CGRect) -> Void)? = nil
  public let onBackdropChanged: (DrawerAxis, CGFloat, Bool) -> Void
  public var onExternalDockDragSettled: ((DockSheetDetentStage) -> Void)? = nil
  public var onExternalTrailingDragSettled: ((Bool) -> Void)? = nil
  public var onTrailingInteractiveHUDAlphaChanged: ((CGFloat, Bool) -> Void)? = nil
  public var onControllerReady: ((DrawerPresentationController) -> Void)? = nil
  public var externalSearchText: Binding<String>? = nil
  public var externalIsLandscapeSearchActive: Binding<Bool>? = nil

  public init(
    session: PinnaceSessionClient,
    isPresented: Binding<Bool>,
    selectedDetent: Binding<PresentationDetent>,
    containerSize: CGSize,
    safeAreaMetrics: SessionSafeAreaMetrics = SessionSafeAreaMetrics(topInset: 0, bottomInset: 0),
    settings: AppSettings,
    isKeyboardVisible: Binding<Bool>,
    videoDimensions: CGSize,
    toastMessage: String?,
    toastSymbol: String,
    presentationMode: LauncherPresentationMode = .sessionDrawer,
    onSwitchInteractionMode: @escaping (InteractionMode) -> Void,
    onOpenClipboard: @escaping () -> Void,
    onOpenSettings: @escaping () -> Void,
    onRequestScreenSize: @escaping (DisplayPreset) -> Void,
    isExternalDisplayOutputting: Bool = false,
    onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)? = nil,
    onWillDisconnect: @escaping () -> Void,
    onLaunchTransitionIntent: ((WindowLaunchTransitionIntent) -> Void)? = nil,
    onMoreButtonRectChanged: ((CGRect) -> Void)? = nil,
    onBackdropChanged: @escaping (DrawerAxis, CGFloat, Bool) -> Void,
    onExternalDockDragSettled: ((DockSheetDetentStage) -> Void)? = nil,
    onExternalTrailingDragSettled: ((Bool) -> Void)? = nil,
    onTrailingInteractiveHUDAlphaChanged: ((CGFloat, Bool) -> Void)? = nil,
    onControllerReady: ((DrawerPresentationController) -> Void)? = nil,
    externalSearchText: Binding<String>? = nil,
    externalIsLandscapeSearchActive: Binding<Bool>? = nil
  ) {
    self.session = session
    self._isPresented = isPresented
    self._selectedDetent = selectedDetent
    self.containerSize = containerSize
    self.safeAreaMetrics = safeAreaMetrics
    self.settings = settings
    self._isKeyboardVisible = isKeyboardVisible
    self.videoDimensions = videoDimensions
    self.toastMessage = toastMessage
    self.toastSymbol = toastSymbol
    self.presentationMode = presentationMode
    self.onSwitchInteractionMode = onSwitchInteractionMode
    self.onOpenClipboard = onOpenClipboard
    self.onOpenSettings = onOpenSettings
    self.onRequestScreenSize = onRequestScreenSize
    self.isExternalDisplayOutputting = isExternalDisplayOutputting
    self.onSwitchBuiltInDesktopMode = onSwitchBuiltInDesktopMode
    self.onWillDisconnect = onWillDisconnect
    self.onLaunchTransitionIntent = onLaunchTransitionIntent
    self.onMoreButtonRectChanged = onMoreButtonRectChanged
    self.onBackdropChanged = onBackdropChanged
    self.onExternalDockDragSettled = onExternalDockDragSettled
    self.onExternalTrailingDragSettled = onExternalTrailingDragSettled
    self.onTrailingInteractiveHUDAlphaChanged = onTrailingInteractiveHUDAlphaChanged
    self.onControllerReady = onControllerReady
    self.externalSearchText = externalSearchText
    self.externalIsLandscapeSearchActive = externalIsLandscapeSearchActive
  }

  public func makeUIViewController(context: Context) -> DrawerPresentationController {
    let controller = DrawerPresentationController()
    wireCallbacks(on: controller)
    controller.mountOrUpdateContent(makeContent(bridge: controller.metricsBridge))
    let stage = DockSheetDetentStage.from(detent: selectedDetent, isPresented: isPresented)
    controller.syncPresentation(isPresented: isPresented, requestedStage: stage, presentationMode: presentationMode)
    onControllerReady?(controller)
    return controller
  }

  public func updateUIViewController(_ uiViewController: DrawerPresentationController, context: Context) {
    wireCallbacks(on: uiViewController)
    uiViewController.mountOrUpdateContent(makeContent(bridge: uiViewController.metricsBridge))
    let stage = DockSheetDetentStage.from(detent: selectedDetent, isPresented: isPresented)
    uiViewController.syncPresentation(isPresented: isPresented, requestedStage: stage, presentationMode: presentationMode)
    uiViewController.refreshCutoutLayoutIfNeeded()
    onControllerReady?(uiViewController)
  }

  private func wireCallbacks(on controller: DrawerPresentationController) {
    controller.onRequestDismiss = {
      if isPresented {
        isPresented = false
      }
    }
    controller.onRequestStageChange = { nextStage in
      let nextDetent = nextStage.presentationDetent
      if selectedDetent != nextDetent {
        selectedDetent = nextDetent
      }
    }
    controller.onBackdropChanged = onBackdropChanged
    controller.onExternalDockDragSettled = onExternalDockDragSettled
    controller.onExternalTrailingDragSettled = onExternalTrailingDragSettled
    controller.onTrailingInteractiveHUDAlphaChanged = onTrailingInteractiveHUDAlphaChanged
  }

  private func makeContent(bridge: DrawerPresentationMetricsBridge) -> AppLibrarySheetView {
    AppLibrarySheetView(
      session: session,
      isPresented: $isPresented,
      selectedDetent: $selectedDetent,
      containerSize: containerSize,
      safeAreaMetrics: safeAreaMetrics,
      settings: settings,
      isKeyboardVisible: $isKeyboardVisible,
      videoDimensions: videoDimensions,
      toastMessage: toastMessage,
      toastSymbol: toastSymbol,
      presentationMode: presentationMode,
      onSwitchInteractionMode: onSwitchInteractionMode,
      onOpenClipboard: onOpenClipboard,
      onOpenSettings: onOpenSettings,
      onRequestScreenSize: onRequestScreenSize,
      isExternalDisplayOutputting: isExternalDisplayOutputting,
      onSwitchBuiltInDesktopMode: onSwitchBuiltInDesktopMode,
      onWillDisconnect: onWillDisconnect,
      onLaunchTransitionIntent: onLaunchTransitionIntent,
      onMoreButtonRectChanged: onMoreButtonRectChanged,
      presentationMetricsBridge: bridge,
      externalSearchText: externalSearchText,
      externalIsLandscapeSearchActive: externalIsLandscapeSearchActive
    )
  }
}
