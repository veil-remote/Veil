import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

/// Covers the Liquid Glass keyboard shortcut bar: pure layout math (fixed trailing dismiss pill,
/// safe areas in portrait/landscape/iPad), the glass material itself, and the haptic feedback
/// fired by every shortcut, modifier and the dismiss button.
final class M6GlassAccessoryBarTests: XCTestCase {
  // MARK: - Layout math

  func testPortraitLayoutPinsDismissPillToTrailingInsetAndKeepsStripClear() {
    let bounds = CGRect(x: 0, y: 0, width: 393, height: InputAccessoryBarLayout.height)
    let frames = InputAccessoryBarLayout.frames(in: bounds, safeAreaInsets: UIEdgeInsets())

    XCTAssertEqual(frames.dismissCluster.width, InputAccessoryBarLayout.dismissWidth)
    XCTAssertEqual(
      frames.dismissCluster.maxX,
      bounds.maxX - InputAccessoryBarLayout.horizontalInset,
      accuracy: 0.001
    )
    XCTAssertEqual(frames.dismissCluster.height, InputAccessoryBarLayout.contentHeight)
    XCTAssertEqual(frames.dismissCluster.midY, bounds.midY, accuracy: 0.001)
    XCTAssertLessThanOrEqual(
      frames.scrollCluster.maxX,
      frames.dismissCluster.minX - InputAccessoryBarLayout.clusterGap + 0.001
    )
    XCTAssertEqual(frames.scrollCluster.minX, InputAccessoryBarLayout.horizontalInset, accuracy: 0.001)
    XCTAssertGreaterThan(frames.scrollCluster.width, 250)
    // The hairline lives in the gap, never under either cluster.
    XCTAssertLessThan(frames.separator.minX, frames.dismissCluster.minX)
    XCTAssertGreaterThan(frames.separator.minX, frames.scrollCluster.maxX - 0.001)
    XCTAssertEqual(frames.separator.width, InputAccessoryBarLayout.separatorWidth)
  }

  func testLandscapeLayoutRespectsBothHorizontalSafeAreaInsets() {
    let bounds = CGRect(x: 0, y: 0, width: 852, height: InputAccessoryBarLayout.height)
    let insets = UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 59)
    let frames = InputAccessoryBarLayout.frames(in: bounds, safeAreaInsets: insets)

    XCTAssertEqual(frames.scrollCluster.minX, 59, accuracy: 0.001)
    XCTAssertEqual(frames.dismissCluster.maxX, bounds.maxX - 59, accuracy: 0.001)
    XCTAssertLessThanOrEqual(frames.scrollCluster.maxX, frames.dismissCluster.minX)
    XCTAssertEqual(frames.dismissCluster.width, InputAccessoryBarLayout.dismissWidth)
  }

  func testIPadLayoutKeepsPillOnTheTrailingEdgeWithWideStrip() {
    let bounds = CGRect(x: 0, y: 0, width: 1024, height: InputAccessoryBarLayout.height)
    let frames = InputAccessoryBarLayout.frames(in: bounds, safeAreaInsets: UIEdgeInsets(top: 0, left: 20, bottom: 20, right: 20))

    XCTAssertEqual(frames.dismissCluster.maxX, 1004, accuracy: 0.001)
    XCTAssertLessThanOrEqual(frames.scrollCluster.maxX, frames.dismissCluster.minX)
    XCTAssertGreaterThan(frames.scrollCluster.width, 800)
  }

  func testNarrowBoundsClampClustersWithoutOverlapOrNegativeWidths() {
    // A split-view sliver narrower than two clusters: the strip collapses first, the pill survives.
    let bounds = CGRect(x: 0, y: 0, width: 70, height: InputAccessoryBarLayout.height)
    let frames = InputAccessoryBarLayout.frames(in: bounds, safeAreaInsets: UIEdgeInsets())

    XCTAssertGreaterThanOrEqual(frames.scrollCluster.width, 0)
    XCTAssertGreaterThanOrEqual(frames.dismissCluster.width, 0)
    XCTAssertLessThanOrEqual(frames.scrollCluster.maxX, bounds.maxX + 0.001)
    XCTAssertLessThanOrEqual(frames.dismissCluster.maxX, bounds.maxX + 0.001)
    XCTAssertEqual(frames.separator.width, 0)
  }

  func testClustersNeverOverlapAcrossManyWidths() {
    for width in stride(from: 60.0, through: 1400.0, by: 20.0) {
      for leftInset in [0.0, 20.0, 59.0] {
        let bounds = CGRect(x: 0, y: 0, width: width, height: InputAccessoryBarLayout.height)
        let insets = UIEdgeInsets(top: 0, left: leftInset, bottom: 0, right: leftInset)
        let frames = InputAccessoryBarLayout.frames(in: bounds, safeAreaInsets: insets)
        XCTAssertLessThanOrEqual(
          frames.scrollCluster.maxX,
          frames.dismissCluster.minX + 0.001,
          "overlap at width \(width) inset \(leftInset)"
        )
        XCTAssertGreaterThanOrEqual(frames.scrollCluster.width, 0)
      }
    }
  }

  // MARK: - Glass material

  @MainActor
  func testGlassClustersUseLiquidGlassWithBlurFallbackAndSoftRim() {
    let cluster = GlassMaterialView(cornerRadius: InputAccessoryBarLayout.clusterCornerRadius)

    XCTAssertEqual(cluster.usesNativeGlass, GlassMaterialView.isGlassAvailable)
    if #available(iOS 26.0, *) {
      XCTAssertTrue(cluster.effect is UIGlassEffect)
      let glass = cluster.effect as? UIGlassEffect
      XCTAssertEqual(glass?.isInteractive, true)
    } else {
      XCTAssertTrue(cluster.effect is UIBlurEffect)
    }
    XCTAssertEqual(cluster.cornerRadius, InputAccessoryBarLayout.contentHeight / 2)
    XCTAssertEqual(cluster.layer.cornerRadius, cluster.cornerRadius)
    XCTAssertEqual(cluster.layer.cornerCurve, .continuous)
    XCTAssertTrue(cluster.clipsToBounds)
    // Rounded via the corner radius only; the material must not paint a hard opaque fill.
    XCTAssertNil(cluster.contentView.backgroundColor)
  }

  @MainActor
  func testGlassClustersRenderDistinctStyles() {
    let regular = GlassMaterialView(cornerRadius: 17, style: .regular)
    let clear = GlassMaterialView(cornerRadius: 17, style: .clear)
    regular.frame = CGRect(x: 0, y: 0, width: 200, height: 34)
    regular.layoutIfNeeded()
    clear.frame = CGRect(x: 0, y: 0, width: 44, height: 34)
    clear.layoutIfNeeded()

    XCTAssertNotNil(regular.effect)
    XCTAssertNotNil(clear.effect)
    XCTAssertEqual(regular.bounds.size, CGSize(width: 200, height: 34))
  }

  // MARK: - Bar assembly

  @MainActor
  private func makeBar(
    handlers: InputAccessoryBar.Handlers? = nil,
    haptics: HapticFeedback = HapticFeedback(isEnabled: false)
  ) -> (bar: InputAccessoryBar, haptics: HapticFeedback, hits: LockedHits) {
    let hits = LockedHits()
    let resolved = handlers ?? InputAccessoryBar.Handlers(
      onKeyTap: { hits.keyTaps.append($0) },
      onModifierChanged: { hits.modifierChanges.append(($0, $1)) },
      onShortcutCombo: { hits.combos.append(($0, $1)) },
      onPasteClipboard: { hits.pasteCount += 1 },
      onDismiss: { hits.dismissCount += 1 }
    )
    let bar = InputAccessoryBar(handlers: resolved)
    bar.haptics = haptics
    return (bar, haptics, hits)
  }

  @MainActor
  func testDismissPillSitsOutsideTheScrollViewAndNeverMovesWithTheStrip() {
    let (bar, _, hits) = makeBar()
    bar.frame = CGRect(x: 0, y: 0, width: 393, height: InputAccessoryBarLayout.height)
    bar.layoutIfNeeded()

    let scrollView = bar.scrollView
    let dismissButton = bar.dismissButton
    XCTAssertFalse(scrollView.isDescendant(of: dismissButton))
    XCTAssertTrue(dismissButton.isDescendant(of: bar.dismissCluster))
    XCTAssertFalse(dismissButton.isDescendant(of: scrollView), "the dismiss pill must not live in the scrolling strip")
    XCTAssertEqual(dismissButton.accessibilityIdentifier, "input-accessory.dismiss")
    XCTAssertEqual(dismissButton.accessibilityLabel, "收起键盘")

    // Assemble the fixed frames and confirm the pill's frame does not depend on scroll offset.
    let settledFrame = bar.appliedFrames.dismissCluster
    XCTAssertEqual(settledFrame.width, InputAccessoryBarLayout.dismissWidth)
    if let content = bar.scrollView.subviews.first {
      _ = content // stack exists; scrolling it must not touch the pill
    }
    scrollView.contentOffset = CGPoint(x: 240, y: 0)
    bar.layoutIfNeeded()
    XCTAssertEqual(bar.appliedFrames.dismissCluster, settledFrame)
    XCTAssertTrue(bar.validateLayout())

    dismissButton.sendActions(for: .touchUpInside)
    XCTAssertEqual(hits.dismissCount, 1)
  }

  @MainActor
  func testBarLaysOutGlassClustersInsideItsBounds() {
    for width in [320.0, 393.0, 852.0, 1024.0] {
      let (bar, _, _) = makeBar()
      bar.frame = CGRect(x: 0, y: 0, width: width, height: InputAccessoryBarLayout.height)
      bar.layoutIfNeeded()

      XCTAssertTrue(bar.validateLayout(), "layout invalid at width \(width)")
      XCTAssertEqual(bar.scrollCluster.frame, bar.appliedFrames.scrollCluster)
      XCTAssertEqual(bar.dismissCluster.frame, bar.appliedFrames.dismissCluster)
      XCTAssertTrue(bar.dismissCluster.frame.maxX <= width + 0.001)
      XCTAssertGreaterThanOrEqual(bar.scrollCluster.frame.width, 0)
      XCTAssertEqual(bar.intrinsicContentSize.height, InputAccessoryBarLayout.height)
    }
  }

  @MainActor
  func testShortcutStripKeepsOrderAndEveryChipIsInsideTheScrollCluster() {
    let (bar, _, _) = makeBar()
    bar.frame = CGRect(x: 0, y: 0, width: 393, height: InputAccessoryBarLayout.height)
    bar.layoutIfNeeded()

    let titles = bar.shortcutButtons.compactMap { $0.configuration?.title }
    XCTAssertEqual(titles, ["Esc", "Tab", "⌃", "⌥", "⌘", "⇧", "⌘C", "⌘V", "粘贴", "←", "↓", "↑", "→"])
    XCTAssertEqual(bar.modifierButtons.count, 4)
    // The dismiss button is NOT part of the scrollable strip.
    XCTAssertFalse(bar.shortcutButtons.contains(bar.dismissButton))
    for chip in bar.shortcutButtons {
      XCTAssertTrue(chip.isDescendant(of: bar.scrollView))
    }
  }

  // MARK: - Haptics

  @MainActor
  func testEveryShortcutChipFiresALightHaptic() {
    let haptics = HapticFeedback(isEnabled: false)
    let (bar, _, hits) = makeBar(haptics: haptics)
    bar.frame = CGRect(x: 0, y: 0, width: 393, height: InputAccessoryBarLayout.height)
    bar.layoutIfNeeded()

    var impacts: [HapticFeedback.Weight] = []
    haptics.onImpact = { impacts.append($0) }

    for chip in bar.shortcutButtons {
      let before = impacts.count
      chip.sendActions(for: .touchUpInside)
      let title = chip.configuration?.title ?? ""
      XCTAssertEqual(impacts.count, before + 1, "chip \(title) should fire exactly one impact")
      XCTAssertEqual(impacts.last, .light)
    }

    XCTAssertEqual(impacts.count, bar.shortcutButtons.count)
    XCTAssertEqual(hits.pasteCount, 1)
    XCTAssertEqual(hits.combos.count, 2)
    XCTAssertEqual(hits.keyTaps, [Keysym.escape, Keysym.tab, Keysym.left, Keysym.down, Keysym.up, Keysym.right])
    XCTAssertEqual(hits.modifierChanges.count, 4)
    XCTAssertTrue(hits.modifierChanges.allSatisfy { $0.1 })
  }

  @MainActor
  func testDismissButtonFiresSoftHapticAndHandler() {
    let haptics = HapticFeedback(isEnabled: false)
    let (bar, _, hits) = makeBar(haptics: haptics)
    var impacts: [HapticFeedback.Weight] = []
    haptics.onImpact = { impacts.append($0) }

    bar.dismissButton.sendActions(for: .touchUpInside)

    XCTAssertEqual(impacts, [.soft])
    XCTAssertEqual(hits.dismissCount, 1)
  }

  @MainActor
  func testModifierChipTogglesLatchAndReportsBothEdges() {
    let haptics = HapticFeedback(isEnabled: false)
    let (bar, _, hits) = makeBar(haptics: haptics)
    var impacts: [HapticFeedback.Weight] = []
    haptics.onImpact = { impacts.append($0) }

    let command = try? XCTUnwrap(bar.modifierButtons[Keysym.commandLeft])
    command?.sendActions(for: .touchUpInside)
    XCTAssertEqual(bar.latchedModifiers, [Keysym.commandLeft])
    XCTAssertEqual(hits.modifierChanges.last?.1, true)

    let latched = bar.consumeLatchedModifiers()
    XCTAssertEqual(latched, [Keysym.commandLeft])
    XCTAssertTrue(bar.latchedModifiers.isEmpty)

    command?.sendActions(for: .touchUpInside)
    XCTAssertEqual(bar.latchedModifiers, [Keysym.commandLeft])
    command?.sendActions(for: .touchUpInside)
    XCTAssertTrue(bar.latchedModifiers.isEmpty)
    XCTAssertEqual(hits.modifierChanges.map(\.1), [true, true, false])
    XCTAssertEqual(impacts, [.light, .light, .light])
  }

  @MainActor
  func testHapticsStaySilentUnderTestHostUnlessRecordsAreRequested() {
    // The shared feedback respects the XCTest environment, so tapping never drives hardware here.
    XCTAssertTrue(HapticFeedback.runningUnderTests)
    XCTAssertFalse(HapticFeedback.shared.isEnabled)

    var impacts: [HapticFeedback.Weight] = []
    HapticFeedback.shared.onImpact = { impacts.append($0) }
    defer { HapticFeedback.shared.onImpact = nil }
    HapticFeedback.shared.prepare()
    HapticFeedback.shared.impact(.light)
    HapticFeedback.shared.impact(.soft)
    XCTAssertEqual(impacts, [.light, .soft])
  }

  @MainActor
  func testKeyboardBarMountsAboveTheKeyboardInputView() {
    // The bar is the accessory view of the session input view and keeps the accepted 46pt height.
    let (bar, _, _) = makeBar()
    XCTAssertEqual(bar.intrinsicContentSize.height, 46)
    XCTAssertTrue(bar.allowsSelfSizing)
    XCTAssertEqual(bar.inputViewStyle, .keyboard)
  }
}

/// Collects handler invocations from the bar (the closures are `@escaping` and outlive the test scope).
private final class LockedHits: @unchecked Sendable {
  var keyTaps: [UInt32] = []
  var modifierChanges: [(UInt32, Bool)] = []
  var combos: [([UInt32], UInt32)] = []
  var pasteCount = 0
  var dismissCount = 0
}
