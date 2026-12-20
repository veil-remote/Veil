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
  /// Client-side viewport pinch-zoom scale (`>= 1.0`; 已无手势驱动，本地画面缩放已移除，仅保留几何参数默认值 `1.0`).
  public var contentZoomScale: CGFloat
  /// Client-side viewport pinch-zoom translation around `viewportBounds` center (已无手势驱动，保留默认值 `.zero`).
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
