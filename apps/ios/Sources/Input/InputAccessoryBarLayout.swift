import UIKit

/// Geometry of the keyboard shortcut bar.
///
/// The bar is split into two glass clusters: a horizontally scrolling chip
/// strip on the left and a dismiss-keyboard pill pinned to the trailing edge.
/// Keeping the math in a pure value type lets the tests assert that the
/// dismiss pill never scrolls away, never overlaps the scrolling strip, and
/// respects portrait, landscape and iPad safe areas.
enum InputAccessoryBarLayout {
  static let height: CGFloat = 46
  static let contentHeight: CGFloat = 36
  static let dismissWidth: CGFloat = 36
  /// Minimum breathing room between the trailing edge and the dismiss pill.
  static let horizontalInset: CGFloat = 10
  static let clusterGap: CGFloat = 8
  static let clusterCornerRadius: CGFloat = contentHeight / 2
  static let scrollContentInset = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
  static let separatorWidth: CGFloat = 0
  static let separatorHeight: CGFloat = 0

  struct Frames: Equatable {
    var scrollCluster: CGRect
    var dismissCluster: CGRect
    /// Retained for API compatibility; zeroed so no stray hairline renders beside the glass edge.
    var separator: CGRect
  }

  static func frames(in bounds: CGRect, safeAreaInsets: UIEdgeInsets) -> Frames {
    let leading = max(horizontalInset, safeAreaInsets.left)
    let trailing = max(horizontalInset, safeAreaInsets.right)
    let clusterY = bounds.midY - contentHeight / 2

    let available = max(0, bounds.width - leading - trailing)
    let dismissWidth = min(Self.dismissWidth, available)
    let scrollMinX = bounds.minX + leading
    // On absurdly narrow bounds (a sliver, or insets larger than the bar) the pinned pill would land left of the
    // strip; clamping its origin keeps the two clusters from ever overlapping.
    let dismissX = max(scrollMinX, bounds.maxX - trailing - dismissWidth)
    let dismissCluster = CGRect(
      x: dismissX,
      y: clusterY,
      width: dismissWidth,
      height: contentHeight
    )

    let scrollMaxX = dismissCluster.minX - clusterGap
    let scrollWidth = max(0, scrollMaxX - scrollMinX)
    let scrollCluster = CGRect(
      x: scrollMinX,
      y: clusterY,
      width: scrollWidth,
      height: contentHeight
    )

    return Frames(
      scrollCluster: scrollCluster,
      dismissCluster: dismissCluster,
      separator: .zero
    )
  }
}
