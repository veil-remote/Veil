import AVFoundation
import CoreGraphics
import PinnaceProtocol
import UIKit

/// Pure geometry and input coordinate mapper across display mode changes (portrait <-> landscape / split-view),
/// client pinch-zoom transforms, and local keyboard avoidance vertical translation.
public struct ViewportInputCoordinateMapper: Equatable, Sendable {
  public var viewportBounds: CGRect
  public var hostDisplaySize: DisplaySize
  public var videoDimensions: CGSize
  public var scaleMode: VideoScaleMode
  /// Local vertical translation (in `viewportBounds` coordinate points, `<= 0` when lifted above keyboard).
  public var contentOffsetY: CGFloat
  /// Client-side viewport pinch-zoom scale (`1.0...4.0`) used in built-in screen Full Desktop mode.
  public var contentZoomScale: CGFloat
  /// Client-side viewport pinch-zoom translation around `viewportBounds` center in built-in screen Full Desktop mode.
  public var contentZoomTranslation: CGPoint

  public init(
    viewportBounds: CGRect,
    hostDisplaySize: DisplaySize,
    videoDimensions: CGSize = .zero,
    scaleMode: VideoScaleMode = .aspectFit,
    contentOffsetY: CGFloat = 0,
    contentZoomScale: CGFloat = 1.0,
    contentZoomTranslation: CGPoint = .zero
  ) {
    self.viewportBounds = viewportBounds
    self.hostDisplaySize = hostDisplaySize
    self.videoDimensions = videoDimensions
    self.scaleMode = scaleMode
    self.contentOffsetY = contentOffsetY
    self.contentZoomScale = max(0.001, contentZoomScale)
    self.contentZoomTranslation = contentZoomTranslation
  }

  /// Normalizes any `DisplaySize` to even physical pixel dimensions (`>= 2px`) before comparison or swapchain checks.
  public static func evenPixelSize(_ size: DisplaySize) -> DisplaySize {
    DisplaySize(
      width: max(2, size.width & ~1),
      height: max(2, size.height & ~1)
    )
  }

  /// Computes physical pixel `DisplaySize` (even pixel dimensions, never UIKit points) for `matchScreen`.
  public static func physicalDisplaySize(forPointSize pointSize: CGSize, displayScale: CGFloat) -> DisplaySize {
    let scale = max(1.0, displayScale)
    return evenPixelSize(DisplayPreset.matchScreen.displaySize(screenBounds: pointSize, scale: scale))
  }

  /// Hysteresis filter: ignores sub-threshold viewport jitter where neither dimension changed by both
  /// `>= minRelativeDelta` (`1.5%`) AND `>= minPixelDelta` (`8px`) after even-pixel rounding.
  public static func isSignificantDisplaySizeChange(
    from current: DisplaySize,
    to candidate: DisplaySize,
    minRelativeDelta: Double = 0.015,
    minPixelDelta: Int = 8
  ) -> Bool {
    let base = evenPixelSize(current)
    let next = evenPixelSize(candidate)
    guard base != next else { return false }

    let dw = abs(next.width - base.width)
    let dh = abs(next.height - base.height)
    let relW = Double(dw) / Double(max(1, base.width))
    let relH = Double(dh) / Double(max(1, base.height))

    let widthSignificant = dw >= minPixelDelta && relW >= minRelativeDelta
    let heightSignificant = dh >= minPixelDelta && relH >= minRelativeDelta
    return widthSignificant || heightSignificant
  }

  /// Distinguishes genuine rotation / scene transitions (which always recover immediately)
  /// from repetitive `viewDidLayoutSubviews` layout passes (subject to the 3-in-5s circuit breaker).
  public static func isAuthoritativeTransitionReason(_ reason: String) -> Bool {
    switch reason {
    case "viewWillTransition",
         "viewWillTransitionCompleted",
         "sceneDidActivate",
         "traitCollectionChanged",
         "manualPreset",
         "sessionReadyCatchUp":
      true
    default:
      false
    }
  }

  /// Symmetric single-side horizontal clearance reserved in landscape for the 48pt edge rail (`8pt` margin + `48pt` button + `8pt` gap = `64pt`).
  /// Matches the iPhone landscape Dynamic Island safe-area width (`~62pt`) so both edges stay symmetric and buttons split vertically around the island.
  public static let landscapeRailReservedSideWidth: CGFloat = 64

  /// Computes safe-area-adjacent video container frame inside `viewBounds`, deducting notch/Dynamic Island safe areas,
  /// keeping the portrait canvas `12pt` above the bottom dock, and reserving symmetric landscape side rails (`64pt` per side)
  /// so Mac video occupies the full center width identically across both 180° landscape orientations.
  public static func videoContainerFrame(
    in viewBounds: CGRect,
    safeAreaLayoutFrame: CGRect,
    reservedBottomHeight: CGFloat,
    enforceLandscapeSideMargin: Bool,
    leadingReservedSideWidth: CGFloat? = nil,
    trailingReservedSideWidth: CGFloat? = nil
  ) -> CGRect {
    guard viewBounds.width > 0, viewBounds.height > 0 else { return safeAreaLayoutFrame }
    let isLandscape = viewBounds.width > viewBounds.height
    var frame = safeAreaLayoutFrame

    if isLandscape, enforceLandscapeSideMargin {
      let minLeading = max(landscapeRailReservedSideWidth, leadingReservedSideWidth ?? landscapeRailReservedSideWidth)
      let minTrailing = max(landscapeRailReservedSideWidth, trailingReservedSideWidth ?? landscapeRailReservedSideWidth)
      let leftInset = max(frame.minX - viewBounds.minX, minLeading)
      let rightInset = max(viewBounds.maxX - frame.maxX, minTrailing)
      let x = viewBounds.minX + leftInset
      let width = max(64, viewBounds.width - leftInset - rightInset)
      frame.origin.x = x
      frame.size.width = width
    }

    if reservedBottomHeight > 0 {
      frame.size.height = max(64, frame.height - reservedBottomHeight)
    }
    return frame
  }

  /// Unshifted, unzoomed rendered video rect inside `viewportBounds`, falling back to `hostDisplaySize` right after swapchain recreation.
  public func baseVideoRect() -> CGRect {
    guard viewportBounds.width > 0, viewportBounds.height > 0 else {
      return viewportBounds
    }
    let resolvedDims: CGSize = if videoDimensions.width > 0, videoDimensions.height > 0 {
      videoDimensions
    } else if hostDisplaySize.width > 0, hostDisplaySize.height > 0 {
      CGSize(width: CGFloat(hostDisplaySize.width), height: CGFloat(hostDisplaySize.height))
    } else {
      viewportBounds.size
    }

    switch scaleMode {
    case .aspectFit:
      return AVMakeRect(aspectRatio: resolvedDims, insideRect: viewportBounds)
    case .aspectFill:
      let scale = max(viewportBounds.width / resolvedDims.width, viewportBounds.height / resolvedDims.height)
      let width = resolvedDims.width * scale
      let height = resolvedDims.height * scale
      return CGRect(
        x: viewportBounds.midX - width * 0.5,
        y: viewportBounds.midY - height * 0.5,
        width: width,
        height: height
      )
    }
  }

  /// Effective rendered video rect inside `viewportBounds` after applying client zoom and keyboard avoidance vertical translation.
  public func activeVideoRect() -> CGRect {
    let base = baseVideoRect()
    guard viewportBounds.width > 0, viewportBounds.height > 0 else {
      return base
    }
    let scale = contentZoomScale
    let tx = contentZoomTranslation.x
    let ty = contentZoomTranslation.y + contentOffsetY
    if abs(scale - 1.0) < 0.0001 && abs(tx) < 0.0001 && abs(ty) < 0.0001 {
      return base
    }
    let midX = viewportBounds.midX
    let midY = viewportBounds.midY
    return CGRect(
      x: midX + (base.minX - midX) * scale + tx,
      y: midY + (base.minY - midY) * scale + ty,
      width: base.width * scale,
      height: base.height * scale
    )
  }

  /// Maps a point in `viewportBounds` to clamped normalized coordinates `[0, 1] × [0, 1]`.
  public func normalizedPoint(fromViewPoint point: CGPoint) -> CGPoint {
    let rect = activeVideoRect()
    guard rect.width > 0, rect.height > 0 else {
      return CGPoint(x: 0.5, y: 0.5)
    }
    let nx = min(max((point.x - rect.minX) / rect.width, 0), 1)
    let ny = min(max((point.y - rect.minY) / rect.height, 0), 1)
    return CGPoint(x: nx, y: ny)
  }

  /// Maps normalized coordinates `[0, 1] × [0, 1]` to exact host display pixel coordinates.
  public func hostPixelPoint(fromNormalized normalized: CGPoint) -> CGPoint {
    let clampedX = min(max(normalized.x, 0), 1)
    let clampedY = min(max(normalized.y, 0), 1)
    return CGPoint(
      x: clampedX * CGFloat(hostDisplaySize.width),
      y: clampedY * CGFloat(hostDisplaySize.height)
    )
  }

  /// Maps a touch/click point in `viewportBounds` directly to host display pixel coordinates.
  public func hostPixelPoint(fromViewPoint point: CGPoint) -> CGPoint {
    hostPixelPoint(fromNormalized: normalizedPoint(fromViewPoint: point))
  }

  /// Maps normalized coordinates back into `viewportBounds` for cursor/ripple rendering.
  public func viewPoint(fromNormalized normalized: CGPoint) -> CGPoint {
    let rect = activeVideoRect()
    return CGPoint(
      x: rect.minX + min(max(normalized.x, 0), 1) * rect.width,
      y: rect.minY + min(max(normalized.y, 0), 1) * rect.height
    )
  }
}

/// Pure sizing & video scaling rules for built-in screen Full Desktop presentation.
public enum BuiltInFullDesktopDisplayPolicy {
  public static let maxBuiltInPhoneLongEdgePixels = 2560
  public static let maxBuiltInPadLongEdgePixels = 3840

  /// Returns an orientation-invariant landscape pixel size matching the device screen aspect ratio,
  /// capped at 2560px (iPhone) / 3840px (iPad) on the long edge and rounded to even dimensions.
  public static func targetDisplaySize(
    containerSize: CGSize,
    scale: CGFloat,
    isPad: Bool,
    fallbackSize: DisplaySize = DisplaySize(width: 1920, height: 1080)
  ) -> DisplaySize {
    let resolvedScale = max(scale, 1.0)
    guard containerSize.width > 10, containerSize.height > 10 else {
      return ViewportInputCoordinateMapper.evenPixelSize(fallbackSize)
    }
    let longPt = max(containerSize.width, containerSize.height)
    let shortPt = min(containerSize.width, containerSize.height)
    var widthPx = Double(longPt * resolvedScale)
    var heightPx = Double(shortPt * resolvedScale)
    let maxLongEdge = Double(isPad ? maxBuiltInPadLongEdgePixels : maxBuiltInPhoneLongEdgePixels)
    if widthPx > maxLongEdge {
      let factor = maxLongEdge / widthPx
      widthPx *= factor
      heightPx *= factor
    }
    let clampedW = max(640, Int(widthPx.rounded()))
    let clampedH = max(360, Int(heightPx.rounded()))
    return ViewportInputCoordinateMapper.evenPixelSize(DisplaySize(width: clampedW, height: clampedH))
  }

  /// Forces `.aspectFit` on external displays and on portrait built-in full desktop so the full Mac
  /// desktop stays completely visible without horizontal cropping.
  public static func effectiveVideoScaleMode(
    userScaleMode: VideoScaleMode,
    isExternalDisplayOutputting: Bool,
    activeDesktopMode: DesktopMode,
    containerSize: CGSize
  ) -> VideoScaleMode {
    if isExternalDisplayOutputting {
      return .aspectFit
    }
    if activeDesktopMode == .fullDesktop && containerSize.height > containerSize.width {
      return .aspectFit
    }
    return userScaleMode
  }
}

/// Pure local viewport zoom and pan state for built-in screen Full Desktop mode (`1.0x...4.0x`).
/// Keeps transformations strictly clamped within visible frame boundaries with anchor-preserving pinch math.
public struct LocalViewportZoomState: Equatable, Sendable {
  public static let minScale: CGFloat = 1.0
  public static let maxScale: CGFloat = 4.0
  public static let activeZoomThreshold: CGFloat = 1.02
  public static let snapResetScaleThreshold: CGFloat = 1.04
  public static let trackpadEdgeFollowMarginFraction: CGFloat = 0.14

  public private(set) var scale: CGFloat = 1.0
  public private(set) var translation: CGPoint = .zero

  public init(scale: CGFloat = 1.0, translation: CGPoint = .zero) {
    self.scale = scale.isFinite ? min(max(scale, Self.minScale), Self.maxScale) : Self.minScale
    self.translation = (translation.x.isFinite && translation.y.isFinite) ? translation : .zero
  }

  public var isZoomed: Bool {
    scale > Self.activeZoomThreshold
  }

  public var badgeText: String {
    String(format: "%.1f×", Double(scale))
  }

  /// Clamps `proposed` translation so the scaled `baseVideoRect` never pulls past `viewportBounds` edges
  /// to expose meaningless black gaps; axes still shorter than `viewportBounds` stay centered at `0`.
  public static func clampedTranslation(
    _ proposed: CGPoint,
    scale: CGFloat,
    viewportBounds: CGRect,
    baseVideoRect: CGRect
  ) -> CGPoint {
    let s = scale.isFinite ? min(max(scale, minScale), maxScale) : minScale
    guard s > 1.0001,
          viewportBounds.width > 1,
          viewportBounds.height > 1,
          baseVideoRect.width > 1,
          baseVideoRect.height > 1
    else {
      return .zero
    }

    let tx = proposed.x.isFinite ? proposed.x : 0
    let ty = proposed.y.isFinite ? proposed.y : 0
    let midX = viewportBounds.midX
    let midY = viewportBounds.midY
    let scaledW = baseVideoRect.width * s
    let scaledH = baseVideoRect.height * s

    let clampedX: CGFloat
    if scaledW <= viewportBounds.width + 0.01 {
      clampedX = 0
    } else {
      let zeroPanMinX = midX + (baseVideoRect.minX - midX) * s
      let zeroPanMaxX = zeroPanMinX + scaledW
      let minPanX = viewportBounds.maxX - zeroPanMaxX
      let maxPanX = viewportBounds.minX - zeroPanMinX
      clampedX = min(max(tx, minPanX), maxPanX)
    }

    let clampedY: CGFloat
    if scaledH <= viewportBounds.height + 0.01 {
      clampedY = 0
    } else {
      let zeroPanMinY = midY + (baseVideoRect.minY - midY) * s
      let zeroPanMaxY = zeroPanMinY + scaledH
      let minPanY = viewportBounds.maxY - zeroPanMaxY
      let maxPanY = viewportBounds.minY - zeroPanMinY
      clampedY = min(max(ty, minPanY), maxPanY)
    }

    return CGPoint(x: clampedX, y: clampedY)
  }

  /// Applies an incremental pinch step preserving the anchor under the two-finger midpoint
  /// while simultaneously supporting 1:1 two-finger panning in the same gesture.
  public mutating func applyPinchStep(
    scaleRatio: CGFloat,
    previousMidpoint: CGPoint,
    currentMidpoint: CGPoint,
    viewportBounds: CGRect,
    baseVideoRect: CGRect,
    keyboardOffsetY: CGFloat = 0
  ) {
    guard scaleRatio.isFinite, scaleRatio > 0.001,
          previousMidpoint.x.isFinite, previousMidpoint.y.isFinite,
          currentMidpoint.x.isFinite, currentMidpoint.y.isFinite
    else {
      return
    }
    let oldScale = scale
    let newScale = min(max(oldScale * scaleRatio, Self.minScale), Self.maxScale)
    let effectiveRatio = newScale / max(0.001, oldScale)

    let center = CGPoint(x: viewportBounds.midX, y: viewportBounds.midY + keyboardOffsetY)
    let prevRel = CGPoint(x: previousMidpoint.x - center.x, y: previousMidpoint.y - center.y)
    let currRel = CGPoint(x: currentMidpoint.x - center.x, y: currentMidpoint.y - center.y)
    let proposed = CGPoint(
      x: currRel.x - effectiveRatio * (prevRel.x - translation.x),
      y: currRel.y - effectiveRatio * (prevRel.y - translation.y)
    )

    scale = newScale
    translation = Self.clampedTranslation(
      proposed,
      scale: newScale,
      viewportBounds: viewportBounds,
      baseVideoRect: baseVideoRect
    )
  }

  /// Applies a direct viewport pan delta (in root view points) when zoomed.
  public mutating func applyPanDelta(
    _ delta: CGPoint,
    viewportBounds: CGRect,
    baseVideoRect: CGRect
  ) {
    guard isZoomed, delta.x.isFinite, delta.y.isFinite else { return }
    let proposed = CGPoint(x: translation.x + delta.x, y: translation.y + delta.y)
    translation = Self.clampedTranslation(
      proposed,
      scale: scale,
      viewportBounds: viewportBounds,
      baseVideoRect: baseVideoRect
    )
  }

  /// Snaps back to `1.0x / .zero` if released at or below `snapResetScaleThreshold` (`1.04x`).
  /// Returns `true` when state changed and the caller should animate the reset with zero overshoot.
  @discardableResult
  public mutating func settleAfterPinchRelease() -> Bool {
    guard scale <= Self.snapResetScaleThreshold else { return false }
    let neededReset = abs(scale - 1.0) > 0.0001
      || abs(translation.x) > 0.01
      || abs(translation.y) > 0.01
    scale = Self.minScale
    translation = .zero
    return neededReset
  }

  /// Re-clamps translation after viewport or video-dimension changes without discarding valid zoom.
  public mutating func reclamp(viewportBounds: CGRect, baseVideoRect: CGRect) {
    guard scale > 1.0001 else {
      scale = Self.minScale
      translation = .zero
      return
    }
    translation = Self.clampedTranslation(
      translation,
      scale: scale,
      viewportBounds: viewportBounds,
      baseVideoRect: baseVideoRect
    )
  }

  /// Resets scale to `1.0x` and translation to `.zero`.
  public mutating func reset() {
    scale = Self.minScale
    translation = .zero
  }

  /// Smoothly auto-pans the zoomed viewport when the trackpad cursor approaches the visible edge band (`14%` margin).
  /// Returns `true` if `translation` moved by more than `0.05pt`.
  @discardableResult
  public mutating func followTrackpadCursor(
    normalizedCursor: CGPoint,
    viewportBounds: CGRect,
    baseVideoRect: CGRect,
    visibleViewportRect: CGRect? = nil,
    keyboardOffsetY: CGFloat = 0,
    edgeMarginFraction: CGFloat = trackpadEdgeFollowMarginFraction
  ) -> Bool {
    guard isZoomed,
          viewportBounds.width > 1,
          viewportBounds.height > 1,
          baseVideoRect.width > 1,
          baseVideoRect.height > 1
    else {
      return false
    }

    let clampedNormX = min(max(normalizedCursor.x, 0), 1)
    let clampedNormY = min(max(normalizedCursor.y, 0), 1)
    let activeMinX = viewportBounds.midX + (baseVideoRect.minX - viewportBounds.midX) * scale + translation.x
    let activeMinY = viewportBounds.midY + (baseVideoRect.minY - viewportBounds.midY) * scale + translation.y + keyboardOffsetY
    let cursorX = activeMinX + clampedNormX * baseVideoRect.width * scale
    let cursorY = activeMinY + clampedNormY * baseVideoRect.height * scale

    let visible = visibleViewportRect ?? viewportBounds
    guard visible.width > 1, visible.height > 1 else { return false }
    let margin = min(max(edgeMarginFraction, 0.05), 0.35)
    let marginX = visible.width * margin
    let marginY = visible.height * margin
    let minComfortX = visible.minX + marginX
    let maxComfortX = visible.maxX - marginX
    let minComfortY = visible.minY + marginY
    let maxComfortY = visible.maxY - marginY

    var desiredX: CGFloat = 0
    if cursorX < minComfortX {
      desiredX = minComfortX - cursorX
    } else if cursorX > maxComfortX {
      desiredX = maxComfortX - cursorX
    }

    var desiredY: CGFloat = 0
    if cursorY < minComfortY {
      desiredY = minComfortY - cursorY
    } else if cursorY > maxComfortY {
      desiredY = maxComfortY - cursorY
    }

    guard abs(desiredX) > 0.01 || abs(desiredY) > 0.01 else { return false }

    let stepX = Self.smoothFollowStep(for: desiredX)
    let stepY = Self.smoothFollowStep(for: desiredY)
    let next = Self.clampedTranslation(
      CGPoint(x: translation.x + stepX, y: translation.y + stepY),
      scale: scale,
      viewportBounds: viewportBounds,
      baseVideoRect: baseVideoRect
    )
    let moved = hypot(next.x - translation.x, next.y - translation.y) > 0.05
    if moved {
      translation = next
    }
    return moved
  }

  private static func smoothFollowStep(for desired: CGFloat) -> CGFloat {
    let mag = abs(desired)
    guard mag > 0.01 else { return 0 }
    let stepMag = mag <= 22 ? mag : (22 + (mag - 22) * 0.28)
    return desired >= 0 ? stepMag : -stepMag
  }
}
