import PinnaceProtocol
import SwiftUI
import UIKit

/// Active floating panel state above the bottom dock / alongside the landscape right rail. Strictly mutually exclusive.
public enum SessionBottomPopover: Equatable, Sendable {
  case none
  case menuBar
  case touchBar
  case controlCenter
}

/// Direction from which dock popovers emerge: `.bottom` (upward in portrait) vs `.trailing` (leftward in landscape).
public enum SessionPopoverAnchorDirection: Equatable, Sendable {
  case bottom
  case trailing
}

/// Ordered control slot inside the unified landscape right vertical rail.
public enum LandscapeRightRailSlot: Equatable, Sendable {
  case library
  case touchBar
  case keyboard
  case more
}

/// Pure vertical geometry for a landscape edge rail (centrally stacked along the right screen edge;
/// shifts inward on the trailing Dynamic Island edge so buttons never collide with expanded Live Activities).
public struct LandscapeRailGeometry: Equatable, Sendable {
  /// Physical Dynamic Island capsule height in landscape (`~126pt`, centered at `screenHeight / 2`).
  public static let physicalDynamicIslandHeight: CGFloat = 126
  /// Maximum vertical span reserved for dual-Live-Activity Dynamic Island (`midY ± 140pt = 280pt`).
  public static let maxExpandedDynamicIslandSpan: CGFloat = 280

  public let screenHeight: CGFloat
  public let slots: [LandscapeRightRailSlot]
  public let hiddenSlotIndices: Set<Int>
  public let buttonDiameter: CGFloat
  public let spacing: CGFloat
  public let edgeMargin: CGFloat
  public let avoidsCenteredCutout: Bool

  public init(
    screenHeight: CGFloat,
    slots: [LandscapeRightRailSlot],
    hiddenSlotIndices: Set<Int> = [],
    buttonDiameter: CGFloat = SessionBottomBarLayout.landscapeRailButtonDiameter,
    spacing: CGFloat = SessionBottomBarLayout.landscapeRailSpacing,
    edgeMargin: CGFloat = SessionBottomBarLayout.landscapeRailEdgeMargin,
    avoidsCenteredCutout: Bool = false
  ) {
    self.screenHeight = screenHeight
    self.slots = slots
    self.hiddenSlotIndices = hiddenSlotIndices
    self.buttonDiameter = buttonDiameter
    self.spacing = spacing
    self.edgeMargin = edgeMargin
    self.avoidsCenteredCutout = avoidsCenteredCutout
  }

  public init(
    screenHeight: CGFloat,
    buttonCount: Int,
    buttonDiameter: CGFloat = SessionBottomBarLayout.landscapeRailButtonDiameter,
    spacing: CGFloat = SessionBottomBarLayout.landscapeRailSpacing,
    edgeMargin: CGFloat = SessionBottomBarLayout.landscapeRailEdgeMargin,
    avoidsCenteredCutout: Bool = false
  ) {
    let clampedCount = max(0, buttonCount)
    let defaultSlots: [LandscapeRightRailSlot] = switch clampedCount {
    case 0: []
    case 1: [.more]
    case 2: [.library, .more]
    case 3: [.library, .keyboard, .more]
    default: [.library, .touchBar] + Array(repeating: .keyboard, count: max(0, clampedCount - 3)) + [.more]
    }
    self.init(
      screenHeight: screenHeight,
      slots: defaultSlots,
      hiddenSlotIndices: [],
      buttonDiameter: buttonDiameter,
      spacing: spacing,
      edgeMargin: edgeMargin,
      avoidsCenteredCutout: avoidsCenteredCutout
    )
  }

  public var buttonCount: Int {
    slots.count
  }

  public func isSlotVisible(at index: Int) -> Bool {
    slots.indices.contains(index) && !hiddenSlotIndices.contains(index)
  }

  public var visibleSlotIndices: [Int] {
    slots.indices.filter { !hiddenSlotIndices.contains($0) }
  }

  public func slotIndex(for target: LandscapeRightRailSlot) -> Int? {
    slots.firstIndex(of: target)
  }

  /// Right rail sits horizontally inside the cutout strip when `trailingCutoutInset > 0`, so it never needs vertical splitting.
  public var isVerticallySplit: Bool {
    false
  }

  public func slotHeight(at index: Int) -> CGFloat {
    buttonDiameter
  }

  public var totalHeight: CGFloat {
    guard !slots.isEmpty else { return 0 }
    let itemsHeight = slots.indices.reduce(CGFloat(0)) { $0 + slotHeight(at: $1) }
    return itemsHeight + CGFloat(max(0, slots.count - 1)) * spacing
  }

  public var topGroupOriginY: CGFloat {
    guard !slots.isEmpty else { return screenHeight * 0.5 }
    return max(0, (screenHeight - totalHeight) * 0.5)
  }

  public var topMargin: CGFloat {
    topGroupOriginY
  }

  public var bottomMargin: CGFloat {
    guard !slots.isEmpty else { return screenHeight * 0.5 }
    return max(0, screenHeight - (topGroupOriginY + totalHeight))
  }

  public func slotOriginY(at index: Int) -> CGFloat {
    guard !slots.isEmpty else { return screenHeight * 0.5 }
    let clamped = min(max(0, index), slots.count - 1)
    var y = topGroupOriginY
    for i in 0..<clamped {
      y += slotHeight(at: i) + spacing
    }
    return y
  }

  public func slotCenterY(at index: Int) -> CGFloat {
    guard !slots.isEmpty else { return screenHeight * 0.5 }
    let clamped = min(max(0, index), slots.count - 1)
    return slotOriginY(at: clamped) + slotHeight(at: clamped) * 0.5
  }

  public func buttonOriginY(at index: Int) -> CGFloat {
    slotOriginY(at: index)
  }

  public func buttonCenterY(at index: Int) -> CGFloat {
    slotCenterY(at: index)
  }

  public func buttonOriginX(inScreenWidth screenWidth: CGFloat, isLeading: Bool) -> CGFloat {
    isLeading ? edgeMargin : (screenWidth - edgeMargin - buttonDiameter)
  }

  public func slotFrame(at index: Int, inScreenWidth screenWidth: CGFloat, isLeading: Bool = false) -> CGRect {
    let clamped = min(max(0, index), max(0, slots.count - 1))
    return CGRect(
      x: buttonOriginX(inScreenWidth: screenWidth, isLeading: isLeading),
      y: slotOriginY(at: clamped),
      width: buttonDiameter,
      height: slots.isEmpty ? buttonDiameter : slotHeight(at: clamped)
    )
  }

  public func buttonFrame(at index: Int, inScreenWidth screenWidth: CGFloat, isLeading: Bool) -> CGRect {
    slotFrame(at: index, inScreenWidth: screenWidth, isLeading: isLeading)
  }

  /// Tight interactive hit-test rects covering contiguous visible slot runs and excluding hidden slots.
  public func interactiveGroupRects(inScreenWidth screenWidth: CGFloat, isLeading: Bool = false) -> [CGRect] {
    guard !slots.isEmpty else { return [] }
    let originX = buttonOriginX(inScreenWidth: screenWidth, isLeading: isLeading)
    var rects: [CGRect] = []
    var runStartIndex: Int?
    var runEndIndex: Int?

    func flushRun() {
      guard let start = runStartIndex, let end = runEndIndex else { return }
      let minY = slotOriginY(at: start)
      let maxY = slotOriginY(at: end) + slotHeight(at: end)
      rects.append(CGRect(x: originX, y: minY, width: buttonDiameter, height: maxY - minY))
      runStartIndex = nil
      runEndIndex = nil
    }

    for idx in slots.indices {
      if isSlotVisible(at: idx) {
        if runStartIndex == nil {
          runStartIndex = idx
        }
        runEndIndex = idx
      } else {
        flushRun()
      }
    }
    flushRun()
    return rects
  }
}

/// Deterministic island-adjacent slot geometry for configurable circular keycap shortcuts (2 or 4 slots) flanking
/// the hardware Dynamic Island capsule in iPhone landscape (`landscapeRight` = island left, `landscapeLeft` = island right).
/// With the landscape status bar hidden, the capsule stays centered on `midY` (`~126pt` tall: `[midY - 63, midY + 63]`).
/// The inner pair hugs the capsule top and bottom edges with a crisp `10pt` breathing gap (`146pt` center channel);
/// in 4-slot mode, the outer pair stacks outward with an `8pt` inter-slot gap, aligned horizontally on the cutout midline
/// across 375pt–440pt screens.
public struct LandscapeIslandShortcutGeometry: Equatable, Sendable {
  /// Physical Dynamic Island capsule height in landscape (`126pt`, centered at `screenSize.height / 2`).
  public static let physicalDynamicIslandSpan: CGFloat = LandscapeRailGeometry.physicalDynamicIslandHeight
  /// Visual breathing gap between each inner shortcut circle and the physical Dynamic Island capsule edge.
  public static let islandEdgeGap: CGFloat = 10
  /// Vertical spacing between inner and outer shortcut circles in 4-slot mode.
  public static let interSlotGap: CGFloat = 8
  /// Total vertical center channel between `topSlotFrame.maxY` and `bottomSlotFrame.minY` (`126 + 10 * 2 = 146pt`).
  public static let islandChannelClearance: CGFloat = physicalDynamicIslandSpan + islandEdgeGap * 2

  public let screenSize: CGSize
  public let cutoutSide: LandscapeCutoutSide
  public let cutoutInset: CGFloat
  public let buttonDiameter: CGFloat
  public let verticalEdgeInset: CGFloat
  public let islandEdgeGap: CGFloat
  public let interSlotGap: CGFloat
  public let topOuterSlotFrame: CGRect
  public let topSlotFrame: CGRect
  public let bottomSlotFrame: CGRect
  public let bottomOuterSlotFrame: CGRect

  public var centerReservedGap: CGFloat {
    bottomSlotFrame.minY - topSlotFrame.maxY
  }

  public var centerReservedRangeY: ClosedRange<CGFloat> {
    topSlotFrame.maxY...bottomSlotFrame.minY
  }

  public func frame(for slot: IslandShortcutSlot) -> CGRect {
    switch slot {
    case .topOuter: topOuterSlotFrame
    case .topInner: topSlotFrame
    case .bottomInner: bottomSlotFrame
    case .bottomOuter: bottomOuterSlotFrame
    }
  }

  public func slotFrames(for slotCount: IslandShortcutSlotCount) -> [CGRect] {
    switch slotCount {
    case .two:
      [topSlotFrame, bottomSlotFrame]
    case .four:
      [topOuterSlotFrame, topSlotFrame, bottomSlotFrame, bottomOuterSlotFrame]
    }
  }

  public func outerVerticalEdgeInset(for slotCount: IslandShortcutSlotCount) -> CGFloat {
    slotCount == .four ? topOuterSlotFrame.minY : topSlotFrame.minY
  }

  public static func resolve(
    screenSize: CGSize,
    leadingCutoutInset: CGFloat,
    trailingCutoutInset: CGFloat,
    isPad: Bool = false,
    isExternalDisplayTrackpadMode: Bool = false
  ) -> LandscapeIslandShortcutGeometry? {
    guard !isPad,
          !isExternalDisplayTrackpadMode,
          screenSize.width > screenSize.height,
          screenSize.height > 0
    else { return nil }

    let lead = max(0, leadingCutoutInset)
    let trail = max(0, trailingCutoutInset)
    guard lead > 0 || trail > 0 else { return nil }

    let side: LandscapeCutoutSide
    let cutout: CGFloat
    if trail > 0 && lead <= 0 {
      side = .trailing
      cutout = trail
    } else {
      side = .leading
      cutout = lead
    }

    let nominalDiameter: CGFloat
    if screenSize.height < 385 {
      // 375pt (mini / X): 38×38pt buttons flanking [midY - 63, midY + 63] with 10pt gap
      nominalDiameter = 38
    } else if screenSize.height < 425 {
      // 393pt / 402pt / 410pt: 40×40pt buttons flanking [midY - 63, midY + 63] with 10pt gap
      nominalDiameter = 40
    } else {
      // 430pt / 440pt (Pro Max): 42×42pt buttons flanking [midY - 63, midY + 63] with 10pt gap
      nominalDiameter = 42
    }

    let buttonDiameter = min(nominalDiameter, max(32, cutout - 4))
    let horizontalOffset = max(0, (cutout - buttonDiameter) * 0.5)
    let originX = (side == .leading) ? horizontalOffset : (screenSize.width - cutout + horizontalOffset)
    let midY = screenSize.height * 0.5
    let halfChannel = Self.islandChannelClearance * 0.5
    let minOuterEdgeInset: CGFloat = 8
    let topY = max(minOuterEdgeInset, midY - halfChannel - buttonDiameter)
    let bottomY = min(screenSize.height - minOuterEdgeInset - buttonDiameter, midY + halfChannel)
    let topOuterY = max(minOuterEdgeInset, topY - Self.interSlotGap - buttonDiameter)
    let bottomOuterY = min(
      screenSize.height - minOuterEdgeInset - buttonDiameter,
      bottomY + buttonDiameter + Self.interSlotGap
    )
    let topOuterSlotFrame = CGRect(
      x: originX,
      y: topOuterY,
      width: buttonDiameter,
      height: buttonDiameter
    )
    let topSlotFrame = CGRect(
      x: originX,
      y: topY,
      width: buttonDiameter,
      height: buttonDiameter
    )
    let bottomSlotFrame = CGRect(
      x: originX,
      y: bottomY,
      width: buttonDiameter,
      height: buttonDiameter
    )
    let bottomOuterSlotFrame = CGRect(
      x: originX,
      y: bottomOuterY,
      width: buttonDiameter,
      height: buttonDiameter
    )
    let resolvedIslandEdgeGap = max(0, (midY - Self.physicalDynamicIslandSpan * 0.5) - topSlotFrame.maxY)
    let resolvedInterSlotGap = max(0, topSlotFrame.minY - topOuterSlotFrame.maxY)

    return LandscapeIslandShortcutGeometry(
      screenSize: screenSize,
      cutoutSide: side,
      cutoutInset: cutout,
      buttonDiameter: buttonDiameter,
      verticalEdgeInset: topSlotFrame.minY,
      islandEdgeGap: resolvedIslandEdgeGap,
      interSlotGap: resolvedInterSlotGap,
      topOuterSlotFrame: topOuterSlotFrame,
      topSlotFrame: topSlotFrame,
      bottomSlotFrame: bottomSlotFrame,
      bottomOuterSlotFrame: bottomOuterSlotFrame
    )
  }

  public func interactiveRects(
    for shortcuts: HostIslandShortcuts,
    isDrawerPresented: Bool
  ) -> [CGRect] {
    guard !isDrawerPresented else { return [] }
    return shortcuts.visibleActiveSlots.map { frame(for: $0) }
  }
}

/// Builds the native pull-down `UIMenu` presented on long-pressing any Dynamic Island shortcut button.
@MainActor
public enum IslandShortcutMenuBuilder {
  public static func customEditorActionIdentifier(for slot: IslandShortcutSlot) -> UIAction.Identifier {
    UIAction.Identifier("veil.islandShortcut.\(slot.rawValue).customEditor")
  }

  public static func currentCustomActionIdentifier(for slot: IslandShortcutSlot) -> UIAction.Identifier {
    UIAction.Identifier("veil.islandShortcut.\(slot.rawValue).currentCustom")
  }

  public static func flattenedActions(in menu: UIMenu) -> [UIAction] {
    var result: [UIAction] = []
    for element in menu.children {
      if let action = element as? UIAction {
        result.append(action)
      } else if let submenu = element as? UIMenu {
        result.append(contentsOf: flattenedActions(in: submenu))
      }
    }
    return result
  }

  public static func buildMenu(
    slot: IslandShortcutSlot,
    slotCount: IslandShortcutSlotCount,
    currentAction: IslandShortcutAction,
    onSelect: @escaping @MainActor (IslandShortcutAction) -> Void,
    onRequestCustomEditor: (@MainActor () -> Void)? = nil
  ) -> UIMenu {
    var customChildren: [UIAction] = []
    if case .custom(let custom) = currentAction {
      customChildren.append(
        UIAction(
          title: custom.displayTitle,
          image: nil,
          identifier: currentCustomActionIdentifier(for: slot),
          attributes: [],
          state: .on
        ) { _ in
          MainActor.assumeIsolated {
            onSelect(currentAction)
          }
        }
      )
      customChildren.append(
        UIAction(
          title: "编辑自定义快捷键…",
          image: nil,
          identifier: customEditorActionIdentifier(for: slot),
          attributes: [],
          state: .off
        ) { _ in
          MainActor.assumeIsolated {
            onRequestCustomEditor?()
          }
        }
      )
    } else {
      customChildren.append(
        UIAction(
          title: "自定义快捷键…",
          image: nil,
          identifier: customEditorActionIdentifier(for: slot),
          attributes: [],
          state: .off
        ) { _ in
          MainActor.assumeIsolated {
            onRequestCustomEditor?()
          }
        }
      )
    }

    let customSection = UIMenu(
      title: "",
      options: .displayInline,
      children: customChildren
    )

    let presetActions: [UIAction] = IslandShortcutAction.presetCases.map { candidate in
      UIAction(
        title: candidate.title,
        image: nil,
        identifier: UIAction.Identifier("veil.islandShortcut.\(slot.rawValue).\(candidate.id)"),
        attributes: [],
        state: candidate == currentAction ? .on : .off
      ) { _ in
        MainActor.assumeIsolated {
          onSelect(candidate)
        }
      }
    }
    let presetSection = UIMenu(
      title: "",
      options: [.displayInline, .singleSelection],
      children: presetActions
    )

    return UIMenu(
      title: slot.displayTitle(for: slotCount),
      options: [],
      children: [customSection, presetSection]
    )
  }
}

/// Transparent UIKit `UIButton` that fires `onPrimaryTap` immediately on tap (zero long-press delay)
/// and presents Apple's compact native pull-down `UIMenu` on long-press (no full-screen blur or preview lift).
/// Integrates with `PassthroughHUDWindow.hasActivePopover` via `onMenuWillPresent` / `onMenuDidEnd`.
public final class NativeIslandShortcutControl: UIButton {
  public var slot: IslandShortcutSlot = .topInner
  public var slotCount: IslandShortcutSlotCount = .two
  public var currentAction: IslandShortcutAction = .copy
  public var isLongPressMenuEnabled: Bool = true {
    didSet {
      isContextMenuInteractionEnabled = isLongPressMenuEnabled
      if !isLongPressMenuEnabled && isMenuPresented {
        contextMenuInteraction?.dismissMenu()
      }
    }
  }
  public var onPrimaryTap: (() -> Void)?
  public var onSelectAction: ((IslandShortcutAction) -> Void)?
  public var onRequestCustomEditor: (() -> Void)?
  public var onHighlightChanged: ((Bool) -> Void)?
  public var onMenuWillPresent: (() -> Void)?
  public var onMenuDidEnd: (() -> Void)?
  public private(set) var isMenuPresented = false

  private var pendingMenu: UIMenu?
  private var didNotifyMenuPresentation = false

  public override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    overrideUserInterfaceStyle = .dark
    showsMenuAsPrimaryAction = false
    preferredMenuElementOrder = .fixed
    isContextMenuInteractionEnabled = true
    addTarget(self, action: #selector(handlePrimaryTap), for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      let pressed = isHighlighted && !isMenuPresented
      if pressed {
        HapticFeedback.shared.prepare()
      }
      onHighlightChanged?(pressed)
    }
  }

  public func configure(
    slot: IslandShortcutSlot,
    slotCount: IslandShortcutSlotCount,
    action: IslandShortcutAction,
    isLongPressMenuEnabled: Bool,
    onPrimaryTap: @escaping () -> Void,
    onSelectAction: @escaping (IslandShortcutAction) -> Void,
    onRequestCustomEditor: (() -> Void)? = nil,
    onHighlightChanged: @escaping (Bool) -> Void,
    onMenuWillPresent: @escaping () -> Void,
    onMenuDidEnd: @escaping () -> Void
  ) {
    let menuConfigChanged = (self.slot != slot || self.slotCount != slotCount || self.currentAction != action || self.menu == nil)
    self.slot = slot
    self.slotCount = slotCount
    self.currentAction = action
    self.onPrimaryTap = onPrimaryTap
    self.onSelectAction = onSelectAction
    self.onRequestCustomEditor = onRequestCustomEditor
    self.onHighlightChanged = onHighlightChanged
    self.onMenuWillPresent = onMenuWillPresent
    self.onMenuDidEnd = onMenuDidEnd
    if self.isLongPressMenuEnabled != isLongPressMenuEnabled {
      self.isLongPressMenuEnabled = isLongPressMenuEnabled
    }
    let nextLabel = action.accessibilityLabel
    if self.accessibilityLabel != nextLabel {
      self.accessibilityLabel = nextLabel
    }
    if self.accessibilityHint != "长按可更换快捷动作" {
      self.accessibilityHint = "长按可更换快捷动作"
    }
    let nextID = slot.buttonAccessibilityIdentifier
    if self.accessibilityIdentifier != nextID {
      self.accessibilityIdentifier = nextID
    }
    if menuConfigChanged {
      applyMenuSafely(buildCurrentMenu())
    }
  }

  private func buildCurrentMenu() -> UIMenu {
    IslandShortcutMenuBuilder.buildMenu(
      slot: slot,
      slotCount: slotCount,
      currentAction: currentAction,
      onSelect: { [weak self] selected in
        self?.onSelectAction?(selected)
      },
      onRequestCustomEditor: { [weak self] in
        self?.onRequestCustomEditor?()
      }
    )
  }

  private func applyMenuSafely(_ newMenu: UIMenu) {
    if isMenuPresented {
      pendingMenu = newMenu
    } else {
      pendingMenu = nil
      menu = newMenu
    }
  }

  @objc private func handlePrimaryTap() {
    guard !isMenuPresented else { return }
    onPrimaryTap?()
  }

  public override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      let wasPresentedOrNotified = isMenuPresented || didNotifyMenuPresentation
      let wasHighlighted = isHighlighted
      isMenuPresented = false
      didNotifyMenuPresentation = false
      if let deferred = pendingMenu {
        pendingMenu = nil
        menu = deferred
      }
      if wasHighlighted || wasPresentedOrNotified {
        let highlightCallback = onHighlightChanged
        let endCallback = onMenuDidEnd
        Task { @MainActor in
          if wasHighlighted {
            highlightCallback?(false)
          }
          if wasPresentedOrNotified {
            endCallback?()
          }
        }
      }
    }
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard isLongPressMenuEnabled else { return nil }
    onHighlightChanged?(false)
    self.menu = buildCurrentMenu()
    return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willDisplayMenuFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
    isMenuPresented = true
    didNotifyMenuPresentation = true
    onHighlightChanged?(false)
    onMenuWillPresent?()
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willEndFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
    let capturedOnMenuDidEnd = onMenuDidEnd
    let capturedOnHighlightChanged = onHighlightChanged
    let finish: @MainActor () -> Void = { [weak self] in
      if let self {
        self.finishMenuPresentationIfNeeded(rebuildMenu: self.window != nil)
      } else {
        capturedOnHighlightChanged?(false)
        capturedOnMenuDidEnd?()
      }
    }
    if let animator {
      animator.addCompletion {
        MainActor.assumeIsolated {
          finish()
        }
      }
    } else {
      finish()
    }
  }

  private func finishMenuPresentationIfNeeded(rebuildMenu: Bool = true) {
    let shouldNotify = isMenuPresented || didNotifyMenuPresentation
    isMenuPresented = false
    didNotifyMenuPresentation = false
    if let deferred = pendingMenu {
      pendingMenu = nil
      menu = deferred
    } else if rebuildMenu {
      menu = buildCurrentMenu()
    }
    onHighlightChanged?(false)
    if shouldNotify {
      onMenuDidEnd?()
    }
  }
}

public struct NativeIslandShortcutButtonRepresentable: UIViewRepresentable {
  public let slot: IslandShortcutSlot
  public let slotCount: IslandShortcutSlotCount
  public let action: IslandShortcutAction
  public let isLongPressMenuEnabled: Bool
  public let onPrimaryTap: () -> Void
  public let onSelectAction: (IslandShortcutAction) -> Void
  public let onRequestCustomEditor: (() -> Void)?
  public let onHighlightChanged: (Bool) -> Void
  public let onMenuWillPresent: () -> Void
  public let onMenuDidEnd: () -> Void

  public init(
    slot: IslandShortcutSlot,
    slotCount: IslandShortcutSlotCount,
    action: IslandShortcutAction,
    isLongPressMenuEnabled: Bool,
    onPrimaryTap: @escaping () -> Void,
    onSelectAction: @escaping (IslandShortcutAction) -> Void,
    onRequestCustomEditor: (() -> Void)? = nil,
    onHighlightChanged: @escaping (Bool) -> Void,
    onMenuWillPresent: @escaping () -> Void,
    onMenuDidEnd: @escaping () -> Void
  ) {
    self.slot = slot
    self.slotCount = slotCount
    self.action = action
    self.isLongPressMenuEnabled = isLongPressMenuEnabled
    self.onPrimaryTap = onPrimaryTap
    self.onSelectAction = onSelectAction
    self.onRequestCustomEditor = onRequestCustomEditor
    self.onHighlightChanged = onHighlightChanged
    self.onMenuWillPresent = onMenuWillPresent
    self.onMenuDidEnd = onMenuDidEnd
  }

  public func makeUIView(context: Context) -> NativeIslandShortcutControl {
    let control = NativeIslandShortcutControl(type: .custom)
    control.configure(
      slot: slot,
      slotCount: slotCount,
      action: action,
      isLongPressMenuEnabled: isLongPressMenuEnabled,
      onPrimaryTap: onPrimaryTap,
      onSelectAction: onSelectAction,
      onRequestCustomEditor: onRequestCustomEditor,
      onHighlightChanged: onHighlightChanged,
      onMenuWillPresent: onMenuWillPresent,
      onMenuDidEnd: onMenuDidEnd
    )
    return control
  }

  public func updateUIView(_ uiView: NativeIslandShortcutControl, context: Context) {
    uiView.configure(
      slot: slot,
      slotCount: slotCount,
      action: action,
      isLongPressMenuEnabled: isLongPressMenuEnabled,
      onPrimaryTap: onPrimaryTap,
      onSelectAction: onSelectAction,
      onRequestCustomEditor: onRequestCustomEditor,
      onHighlightChanged: onHighlightChanged,
      onMenuWillPresent: onMenuWillPresent,
      onMenuDidEnd: onMenuDidEnd
    )
  }
}

/// Pure keycap presentation metrics for Dynamic Island shortcut buttons (zero pictorial SF Symbols).
public struct LandscapeIslandShortcutButtonPresentation: Equatable, Sendable {
  public let label: String
  public let fontSize: CGFloat
  public let minimumScaleFactor: CGFloat
  public let usesPictorialSymbol: Bool

  public static func resolve(
    for action: IslandShortcutAction,
    diameter: CGFloat,
    muteHostAudio: Bool
  ) -> LandscapeIslandShortcutButtonPresentation {
    let label = action.keycapLabel(muteHostAudio: muteHostAudio)
    let fontSize: CGFloat
    switch action {
    case .copy, .paste, .undo, .appSwitch, .spotlight:
      fontSize = diameter <= 38 ? 13.0 : (diameter <= 40 ? 13.5 : 14.0)
    case .escape:
      fontSize = diameter <= 38 ? 12.0 : (diameter <= 40 ? 12.5 : 13.0)
    case .screenshot, .keyboard, .appLibrary, .disconnect, .toggleHostMute, .none:
      fontSize = diameter <= 38 ? 11.5 : (diameter <= 40 ? 12.0 : 12.5)
    case .custom:
      let count = label.count
      if count <= 2 {
        fontSize = diameter <= 38 ? 13.0 : (diameter <= 40 ? 13.5 : 14.0)
      } else if count == 3 {
        fontSize = diameter <= 38 ? 11.5 : (diameter <= 40 ? 12.0 : 12.5)
      } else if count == 4 {
        fontSize = diameter <= 38 ? 10.2 : (diameter <= 40 ? 10.8 : 11.2)
      } else {
        fontSize = diameter <= 38 ? 9.2 : (diameter <= 40 ? 9.6 : 10.2)
      }
    }
    return LandscapeIslandShortcutButtonPresentation(
      label: label,
      fontSize: fontSize,
      minimumScaleFactor: 0.62,
      usesPictorialSymbol: false
    )
  }
}

/// Shared action dispatcher for Dynamic Island adjacent shortcuts (kept pure/testable for all presets & custom combos).
public enum IslandShortcutDispatcher {
  @MainActor
  public static func perform(
    _ action: IslandShortcutAction,
    dismissActivePopover: () -> Void,
    sendKeyCombo: ([UInt32], UInt32) -> Void,
    sendKeyTap: (UInt32) -> Void,
    toggleKeyboard: () -> Void,
    requestScreenshotShare: () -> Void,
    requestDisconnect: () -> Void,
    openLibrary: () -> Void,
    toggleHostMute: () -> Void
  ) {
    guard action.isVisible else { return }
    dismissActivePopover()
    if let combo = action.keyCombo {
      sendKeyCombo(combo.modifiers, combo.keysym)
      return
    }
    if let keysym = action.singleKeyTap {
      sendKeyTap(keysym)
      return
    }
    switch action {
    case .none, .copy, .paste, .undo, .appSwitch, .spotlight, .escape, .custom:
      break
    case .keyboard:
      toggleKeyboard()
    case .screenshot:
      requestScreenshotShare()
    case .disconnect:
      requestDisconnect()
    case .appLibrary:
      openLibrary()
    case .toggleHostMute:
      toggleHostMute()
    }
  }
}

/// Exact iPhone 17 (`402pt` portrait / `874×402` landscape) dock geometry, rail metrics, and Touch Bar visibility rules.
public enum SessionBottomBarLayout {
  public static let horizontalMargin: CGFloat = 16
  public static let elementSpacing: CGFloat = 12
  public static let barHeight: CGFloat = 52
  public static let cornerRadius: CGFloat = 26
  public static let moreButtonDiameter: CGFloat = 52
  public static let touchBarButtonWidth: CGFloat = 84
  public static let bottomClearanceAboveHomeIndicator: CGFloat = 12
  public static let landscapeBottomPadding: CGFloat = 8
  public static let portraitVideoGapAboveBar: CGFloat = 12
  public static let landscapeVideoGapAboveBar: CGFloat = 8
  public static let landscapeMinSideSafeArea: CGFloat = 44
  public static let popoverVerticalSpacing: CGFloat = 10
  /// Keep GlassEffectContainer union threshold (`8pt`) strictly below `elementSpacing` (`12pt`)
  /// so resting 12pt-spaced elements never union into a single connected glass blob.
  public static let glassContainerSpacing: CGFloat = 8

  // Landscape vertical edge rail constants:
  // - Regular / iPad (`>= 500pt` height): `8pt` edge + `48pt` circle + `8pt` video gap = `64pt` strip.
  // - Compact iPhone (`< 500pt` height): `44pt` circular buttons (`10pt` gap),
  //   shifting strictly inside the hardware Dynamic Island / notch cutout (`edgeMargin = cutout + 4pt`) when on the trailing edge.
  public static let landscapeRailButtonDiameter: CGFloat = 48
  public static let landscapeCompactRailButtonDiameter: CGFloat = 44
  public static let landscapeRailSpacing: CGFloat = 12
  public static let landscapeCompactRailSpacing: CGFloat = 10
  public static let landscapeRailEdgeMargin: CGFloat = 8
  public static let landscapeRailCutoutGap: CGFloat = 4
  public static let landscapeRailVideoClearance: CGFloat = 8
  public static let landscapeCompactHeightBreakpoint: CGFloat = 500
  public static let landscapeRailReservedWidth: CGFloat =
    landscapeRailButtonDiameter + landscapeRailEdgeMargin + landscapeRailVideoClearance
  public static let landscapePopoverHorizontalGap: CGFloat = 10
  public static let landscapePopoverTrailingInset: CGFloat =
    landscapeRailEdgeMargin + landscapeRailButtonDiameter + landscapePopoverHorizontalGap
  public static let landscapePopoverMaxHeightRatio: CGFloat = 0.60

  /// Symmetric horizontal clearance reserved on each landscape edge (`64pt`, expanding only if a device safe area exceeds `64pt`).
  public static func landscapeSideReservedWidth(forCutoutInset cutoutInset: CGFloat) -> CGFloat {
    max(landscapeRailReservedWidth, max(0, cutoutInset))
  }

  /// Trailing horizontal clearance reserved for the video canvas so it sits strictly clear of the right rail
  /// (and, when `trailingCutoutInset > 0`, places the right rail cleanly to the left of the Dynamic Island cutout).
  public static func landscapeTrailingReservedWidth(
    forTrailingCutoutInset trailingCutoutInset: CGFloat,
    screenHeight: CGFloat = 402
  ) -> CGFloat {
    let cutout = max(0, trailingCutoutInset)
    guard cutout > 0 else { return landscapeRailReservedWidth }
    let diameter = screenHeight < landscapeCompactHeightBreakpoint
      ? landscapeCompactRailButtonDiameter
      : landscapeRailButtonDiameter
    let edgeMargin = max(landscapeRailEdgeMargin, cutout + landscapeRailCutoutGap)
    return edgeMargin + diameter + landscapeRailVideoClearance
  }

  /// Outer horizontal margin positioning the right rail inside the safe strip (or cleanly inside the trailing Dynamic Island cutout).
  public static func landscapeRailEdgeMargin(
    forCutoutInset cutoutInset: CGFloat = 0,
    buttonDiameter: CGFloat = landscapeRailButtonDiameter
  ) -> CGFloat {
    let cutout = max(0, cutoutInset)
    if cutout > 0 {
      return max(landscapeRailEdgeMargin, cutout + landscapeRailCutoutGap)
    }
    return max(landscapeRailEdgeMargin, (landscapeRailReservedWidth - buttonDiameter) * 0.5)
  }

  /// Trailing inset from the right screen edge to the right edge of a landscape popover anchored leftward from the right rail.
  public static func landscapePopoverTrailingInset(
    forTrailingCutoutInset trailingCutoutInset: CGFloat,
    screenHeight: CGFloat = 402
  ) -> CGFloat {
    let cutout = max(0, trailingCutoutInset)
    guard cutout > 0 else {
      return max(landscapePopoverTrailingInset, landscapeRailReservedWidth + 2)
    }
    let diameter = screenHeight < landscapeCompactHeightBreakpoint
      ? landscapeCompactRailButtonDiameter
      : landscapeRailButtonDiameter
    let edgeMargin = landscapeRailEdgeMargin(forCutoutInset: cutout, buttonDiameter: diameter)
    return edgeMargin + diameter + landscapePopoverHorizontalGap
  }

  /// Popover anchor direction: `.bottom` in portrait (pops upward), `.trailing` in landscape (pops leftward from right rail).
  public static func popoverAnchorDirection(isLandscape: Bool) -> SessionPopoverAnchorDirection {
    isLandscape ? .trailing : .bottom
  }

  public static func popoverAnchorDirection(screenSize: CGSize) -> SessionPopoverAnchorDirection {
    popoverAnchorDirection(isLandscape: screenSize.width > screenSize.height)
  }

  /// Geometry for the unified landscape right vertical rail (资源库, optional `操作`, 键盘, `•••`).
  /// When `trailingCutoutInset > 0` (Dynamic Island on right), the entire rail sits strictly inside the hardware cutout strip
  /// (`edgeMargin = cutout + 4pt`) with zero vertical split and zero overlap against even 280pt expanded Live Activities.
  public static func rightRailGeometry(
    screenHeight: CGFloat,
    showsTouchBar: Bool,
    trailingCutoutInset: CGFloat = 0,
    isDrawerPresented: Bool = false
  ) -> LandscapeRailGeometry {
    let isCompact = screenHeight < landscapeCompactHeightBreakpoint
    let diameter = isCompact ? landscapeCompactRailButtonDiameter : landscapeRailButtonDiameter
    let spacing = isCompact ? landscapeCompactRailSpacing : landscapeRailSpacing
    let edgeMargin = landscapeRailEdgeMargin(forCutoutInset: trailingCutoutInset, buttonDiameter: diameter)
    var slots: [LandscapeRightRailSlot] = [.library]
    var hiddenIndices: Set<Int> = []
    if showsTouchBar {
      if isDrawerPresented {
        hiddenIndices.insert(slots.count)
      }
      slots.append(.touchBar)
    }
    slots.append(.keyboard)
    slots.append(.more)
    return LandscapeRailGeometry(
      screenHeight: screenHeight,
      slots: slots,
      hiddenSlotIndices: hiddenIndices,
      buttonDiameter: diameter,
      spacing: spacing,
      edgeMargin: edgeMargin,
      avoidsCenteredCutout: false
    )
  }

  /// Button index in the landscape right rail to which a given popover anchors.
  public static func landscapePopoverAnchorIndex(
    for popover: SessionBottomPopover,
    showsTouchBar: Bool
  ) -> Int {
    switch popover {
    case .none, .menuBar:
      return 0
    case .touchBar:
      return showsTouchBar ? 1 : 0
    case .controlCenter:
      return 2 + (showsTouchBar ? 1 : 0)
    }
  }

  /// Maximum landscape popover height (`60%` of screen height, scrollable when exceeded).
  public static func landscapeMaxPopoverHeight(screenHeight: CGFloat) -> CGFloat {
    max(160, floor(screenHeight * landscapePopoverMaxHeightRatio))
  }

  /// Maximum landscape height for the vertical single-column Touch Bar (`操作`) popover within top/bottom safe margins.
  public static func landscapeTouchBarMaxHeight(
    screenHeight: CGFloat,
    topMargin: CGFloat = 12,
    bottomMargin: CGFloat = 21
  ) -> CGFloat {
    max(160, floor(screenHeight - topMargin - bottomMargin))
  }

  /// Vertically centers a leftward landscape popover on `anchorCenterY` while clamping within top/bottom safe margins.
  public static func clampedLandscapePopoverOriginY(
    popoverHeight: CGFloat,
    anchorCenterY: CGFloat,
    screenHeight: CGFloat,
    topMargin: CGFloat = 12,
    bottomMargin: CGFloat = 21
  ) -> CGFloat {
    let idealY = anchorCenterY - popoverHeight * 0.5
    let maxY = max(topMargin, screenHeight - bottomMargin - popoverHeight)
    return min(max(topMargin, idealY), maxY)
  }

  /// Distance from physical screen bottom edge to the bottom of the 52pt portrait dock elements.
  public static func bottomPaddingFromScreenEdge(safeAreaBottom: CGFloat, isLandscape: Bool = false) -> CGFloat {
    if isLandscape {
      return landscapeBottomPadding
    }
    guard safeAreaBottom > 0 else {
      return bottomClearanceAboveHomeIndicator
    }
    return SessionSafeAreaMetrics.homeIndicatorTopFromBottom + bottomClearanceAboveHomeIndicator
  }

  /// Effective outer dock container width (`402pt` full-bleed in portrait; centered `<= 402pt` inside left/right safe areas).
  public static func effectiveDockContainerWidth(
    screenWidth: CGFloat,
    screenHeight: CGFloat,
    safeAreaLeading: CGFloat = 0,
    safeAreaTrailing: CGFloat = 0
  ) -> CGFloat {
    guard screenWidth > screenHeight else {
      return screenWidth
    }
    let leftSafe = max(safeAreaLeading, landscapeMinSideSafeArea)
    let rightSafe = max(safeAreaTrailing, landscapeMinSideSafeArea)
    let available = max(260, screenWidth - leftSafe - rightSafe)
    return min(402, available)
  }

  private static var currentMainThreadIsPad: Bool {
    guard Thread.isMainThread else { return false }
    return MainActor.assumeIsolated {
      UIDevice.current.userInterfaceIdiom == .pad
    }
  }

  /// Extra bottom height deducted from `safeAreaLayoutGuide.layoutFrame` so the portrait video container sits `12pt`
  /// above the bottom dock. In landscape (`screenWidth > screenHeight`) or on iPad (floating side rail),
  /// bottom dock reservation is `0pt` so the remote Mac canvas fills the available height.
  public static func reservedBottomViewportHeight(
    screenSize: CGSize,
    safeAreaBottom: CGFloat,
    isPad: Bool? = nil
  ) -> CGFloat {
    if isPad ?? currentMainThreadIsPad {
      return 0
    }
    guard screenSize.width > 0, screenSize.height > 0 else { return 0 }
    let isLandscape = screenSize.width > screenSize.height
    if isLandscape {
      return 0
    }
    let bottomPad = bottomPaddingFromScreenEdge(safeAreaBottom: safeAreaBottom, isLandscape: false)
    let totalFromBottom = bottomPad + barHeight + portraitVideoGapAboveBar
    return max(0, totalFromBottom - max(0, safeAreaBottom))
  }

  /// Whether the `操作` (Touch Bar) capsule should appear in the bottom bar.
  public static func shouldShowTouchBarButton(hostFeatures: [HostFeature], touchBarItems: [TouchBarItem]) -> Bool {
    hostFeatures.contains(.touchBar) && !touchBarItems.isEmpty
  }

  /// M5-11 / M5-16: Session bottom bar hides in portrait whenever the App Library drawer is open (`0.45` peek or `.large` full-screen)
  /// or when the soft/system keyboard is visible over the session canvas. In landscape (`isLandscape == true`), the outer HUD window
  /// remains mounted during `.trailing` App Library drawer presentation so the exact same right-rail Liquid Glass buttons stay reused
  /// (`×`, `🔍`, `•••`), even while typing into the drawer's landscape search field.
  public static func isSessionBottomBarVisible(
    isStreaming: Bool,
    isPresentationSettled: Bool,
    isScreenLocked: Bool,
    hasModalSheet: Bool,
    isLibraryDrawerPresented: Bool,
    isKeyboardVisible: Bool = false,
    isLandscape: Bool = false
  ) -> Bool {
    guard isStreaming, isPresentationSettled, !isScreenLocked, !hasModalSheet else {
      return false
    }
    if isLibraryDrawerPresented {
      return isLandscape
    }
    return !isKeyboardVisible
  }

  /// Exact left `[App … ^]` capsule width:
  /// - 2-piece mode (`showsTouchBar == false`) on `402pt`: `402 - 16*2 - 52 - 12 = 306pt`
  /// - 3-piece mode (`showsTouchBar == true`)  on `402pt`: `306 - 84 - 12 = 210pt`
  public static func leftCapsuleWidth(containerWidth: CGFloat, showsTouchBar: Bool) -> CGFloat {
    let innerWidth = containerWidth - horizontalMargin * 2
    let twoPieceWidth = innerWidth - moreButtonDiameter - elementSpacing
    if showsTouchBar {
      return max(120, twoPieceWidth - touchBarButtonWidth - elementSpacing)
    }
    return max(120, twoPieceWidth)
  }

  /// Width of the `•••` Control Center floating popover card (`<= 300pt`).
  public static func controlCenterWidth(containerWidth: CGFloat) -> CGFloat {
    ControlCenterLayout.resolvedPanelWidth(containerWidth: containerWidth)
  }

  /// Deterministic dock/rail interactive bounds in window coordinates before async SwiftUI geometry preference fires.
  /// Returns the single tight right-rail rect in landscape so left/center/bottom canvas stays 100% passthrough.
  public static func fallbackInteractiveRects(
    screenSize: CGSize,
    safeAreaBottom: CGFloat,
    showsTouchBar: Bool,
    leadingCutoutInset: CGFloat = 0,
    trailingCutoutInset: CGFloat = 0,
    isDrawerPresented: Bool = false,
    islandShortcuts: HostIslandShortcuts = .disabled,
    isExternalDisplayTrackpadMode: Bool = false
  ) -> [CGRect] {
    guard screenSize.width > 0, screenSize.height > 0 else { return [] }
    if screenSize.width > screenSize.height {
      let rightRail = rightRailGeometry(
        screenHeight: screenSize.height,
        showsTouchBar: showsTouchBar,
        trailingCutoutInset: trailingCutoutInset,
        isDrawerPresented: isDrawerPresented
      )
      var rects = rightRail.interactiveGroupRects(inScreenWidth: screenSize.width, isLeading: false)
      if let islandGeo = LandscapeIslandShortcutGeometry.resolve(
        screenSize: screenSize,
        leadingCutoutInset: leadingCutoutInset,
        trailingCutoutInset: trailingCutoutInset,
        isPad: false,
        isExternalDisplayTrackpadMode: isExternalDisplayTrackpadMode
      ) {
        rects.append(contentsOf: islandGeo.interactiveRects(for: islandShortcuts, isDrawerPresented: isDrawerPresented))
      }
      return rects
    } else {
      let bottomPad = bottomPaddingFromScreenEdge(safeAreaBottom: safeAreaBottom, isLandscape: false)
      let innerWidth = max(180, screenSize.width - horizontalMargin * 2)
      return [
        CGRect(
          x: horizontalMargin,
          y: screenSize.height - bottomPad - barHeight,
          width: innerWidth,
          height: barHeight
        ),
      ]
    }
  }

  /// Mutually exclusive toggle resolver when one of the bottom bar triggers is tapped.
  public static func nextPopover(current: SessionBottomPopover, tapped: SessionBottomPopover) -> SessionBottomPopover {
    current == tapped ? .none : tapped
  }
}

/// Single-pass SwiftUI `Layout` that anchors a landscape popover `10pt` to the left of the right vertical rail,
/// vertically centered on the tapped rail circle (`anchorCenterY`) and clamped within top/bottom screen margins.
struct LandscapeRailAnchoredPopoverLayout: Layout {
  let anchorCenterY: CGFloat
  let trailingInset: CGFloat
  let leadingClearance: CGFloat
  let topMargin: CGFloat
  let bottomMargin: CGFloat
  let maxPopoverHeight: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions(by: CGSize(width: 874, height: 402))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let subview = subviews.first else { return }
    let maxAvailableWidth = max(180, bounds.width - trailingInset - leadingClearance)
    let childProposal = ProposedViewSize(width: maxAvailableWidth, height: maxPopoverHeight)
    let measured = subview.sizeThatFits(childProposal)
    let finalWidth = min(measured.width, maxAvailableWidth)
    let finalHeight = min(measured.height, maxPopoverHeight)

    let originX = max(bounds.minX + leadingClearance, bounds.maxX - trailingInset - finalWidth)
    let localClampedY = SessionBottomBarLayout.clampedLandscapePopoverOriginY(
      popoverHeight: finalHeight,
      anchorCenterY: anchorCenterY,
      screenHeight: bounds.height,
      topMargin: topMargin,
      bottomMargin: bottomMargin
    )
    let originY = bounds.minY + localClampedY

    subview.place(
      at: CGPoint(x: originX, y: originY),
      anchor: .topLeading,
      proposal: ProposedViewSize(width: finalWidth, height: finalHeight)
    )
  }
}

struct HUDInteractiveRectEntry: Equatable, Sendable {
  enum Group: String, Equatable, Sendable {
    case portraitBar
    case portraitGrabber
    case leadingRail
    case trailingRail
    case islandShortcut
    case zoomResetPill
  }
  let group: Group
  let rect: CGRect
}

struct HUDInteractiveRectsPreferenceKey: PreferenceKey {
  static let defaultValue: [HUDInteractiveRectEntry] = []
  static func reduce(value: inout [HUDInteractiveRectEntry], nextValue: () -> [HUDInteractiveRectEntry]) {
    value.append(contentsOf: nextValue())
  }
}

extension View {
  func reportHUDInteractiveRect(
    _ group: HUDInteractiveRectEntry.Group,
    isActive: Bool = true
  ) -> some View {
    background {
      if isActive {
        GeometryReader { proxy in
          Color.clear.preference(
            key: HUDInteractiveRectsPreferenceKey.self,
            value: [HUDInteractiveRectEntry(group: group, rect: proxy.frame(in: .global))]
          )
        }
        .allowsHitTesting(false)
      }
    }
  }
}

private extension View {
  @ViewBuilder
  func systemGlassIdentityTransition() -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffectTransition(.identity)
    } else {
      self
    }
  }
}

/// Native iOS 26 Liquid Glass dock:
/// - Portrait: bottom horizontal dock (`[App … ^]` + optional Touch Bar `[操作]` + `[•••]`), popovers open upward (`.bottom`).
/// - Landscape: unified right vertical edge rail (`资源库`, optional `操作`, `键盘`, `•••`),
///   leaving the left/center/bottom Mac canvas completely unobstructed.
///   When the Dynamic Island is on the trailing edge (`landscapeLeft`), the entire rail shifts cleanly inside the cutout (`edgeMargin = cutout + 4pt`).
public struct SessionBottomBarView: View {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  public let session: PinnaceSessionClient
  @Bindable public var settings: AppSettings
  @Binding public var activePopover: SessionBottomPopover
  @Binding public var controlCenterSubpage: ControlCenterSubpage
  @Binding public var menuNavState: MenuBarNavigationState
  @Binding public var isKeyboardVisible: Bool
  @Binding public var isNativeMenuPresented: Bool
  @Binding public var isPadFloatingRailCollapsed: Bool
  public let videoDimensions: CGSize
  public let screenSize: CGSize
  public let safeAreaTop: CGFloat
  public let safeAreaBottom: CGFloat
  public let safeAreaLeading: CGFloat
  public let safeAreaTrailing: CGFloat
  public let interfaceOrientation: UIInterfaceOrientation
  public let suppressDockTap: Bool
  public let isDrawerPresented: Bool
  public let isTrailingDrawerAxis: Bool?
  public let isLandscapeSearchActive: Bool
  public let hasDrawerSearchText: Bool
  public let isExternalDisplayTrackpadMode: Bool
  public let viewportZoomScale: CGFloat
  public let isViewportZoomed: Bool
  public let onResetViewportZoom: (() -> Void)?
  public let onZoomResetPillRectChanged: ((CGRect) -> Void)?
  public let onSwitchInteractionMode: (InteractionMode) -> Void
  public let onOpenLibrary: () -> Void
  public let onToggleLandscapeSearch: () -> Void
  public let onDismissDrawerSearchKeyboard: () -> Void
  public let onOpenClipboard: () -> Void
  public let onOpenSettings: () -> Void
  public let onOpenDiagnostics: () -> Void
  public let onRequestScreenSize: (DisplayPreset) -> Void
  public let onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)?
  public let onWillDisconnect: (() -> Void)?
  public let onRequestScreenshotShare: (() -> Void)?
  public let onRequestDisconnectConfirm: (() -> Void)?
  public let onIslandShortcutsChanged: ((String, HostIslandShortcuts) -> Void)?
  public let onRequestCustomIslandShortcut: ((IslandShortcutSlot) -> Void)?
  public let onPopoverRectChanged: (CGRect) -> Void
  public let onBarRectChanged: (CGRect) -> Void
  public let onLeadingRailRectChanged: (CGRect) -> Void
  public let onInteractiveRectsChanged: ([CGRect]) -> Void
  public let onMoreButtonRectChanged: ((CGRect) -> Void)?

  @Namespace private var appIdentityNamespace
  @Namespace private var popoverMorphNamespace
  @AppStorage(AudioJitterStats.liveOverlayDefaultsKey) private var showAudioDiagnosticsStrip = false
  @State private var suppressNextLibraryTap = false
  @State private var isLandscapeLibraryPressed = false
  @State private var isAppMenuBarPresented = false
  @State private var activeIslandShortcutMenuSlot: IslandShortcutSlot? = nil
  @State private var pressedIslandSlots: Set<IslandShortcutSlot> = []

  private let dockGlassTint = Color(white: 0.24, opacity: 0.50)
  private let dockCharcoalWash = Color(white: 0.16, opacity: 0.34)
  private let activeAccentColor = Color(red: 0.42, green: 0.74, blue: 1.0)

  public init(
    session: PinnaceSessionClient,
    settings: AppSettings,
    activePopover: Binding<SessionBottomPopover>,
    controlCenterSubpage: Binding<ControlCenterSubpage> = .constant(.root),
    menuNavState: Binding<MenuBarNavigationState> = .constant(MenuBarNavigationState()),
    isKeyboardVisible: Binding<Bool>,
    isNativeMenuPresented: Binding<Bool> = .constant(false),
    isPadFloatingRailCollapsed: Binding<Bool> = .constant(false),
    videoDimensions: CGSize = .zero,
    screenSize: CGSize = CGSize(width: 402, height: 874),
    safeAreaTop: CGFloat = 0,
    safeAreaBottom: CGFloat = 34,
    safeAreaLeading: CGFloat = 0,
    safeAreaTrailing: CGFloat = 0,
    interfaceOrientation: UIInterfaceOrientation = .unknown,
    suppressDockTap: Bool = false,
    isDrawerPresented: Bool = false,
    isTrailingDrawerAxis: Bool? = nil,
    isLandscapeSearchActive: Bool = false,
    hasDrawerSearchText: Bool = false,
    isExternalDisplayTrackpadMode: Bool = false,
    viewportZoomScale: CGFloat = 1.0,
    isViewportZoomed: Bool = false,
    onResetViewportZoom: (() -> Void)? = nil,
    onZoomResetPillRectChanged: ((CGRect) -> Void)? = nil,
    onSwitchInteractionMode: @escaping (InteractionMode) -> Void,
    onOpenLibrary: @escaping () -> Void,
    onToggleLandscapeSearch: @escaping () -> Void = {},
    onDismissDrawerSearchKeyboard: @escaping () -> Void = {},
    onOpenClipboard: @escaping () -> Void,
    onOpenSettings: @escaping () -> Void,
    onOpenDiagnostics: @escaping () -> Void,
    onRequestScreenSize: @escaping (DisplayPreset) -> Void,
    onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)? = nil,
    onWillDisconnect: (() -> Void)? = nil,
    onRequestScreenshotShare: (() -> Void)? = nil,
    onRequestDisconnectConfirm: (() -> Void)? = nil,
    onIslandShortcutsChanged: ((String, HostIslandShortcuts) -> Void)? = nil,
    onRequestCustomIslandShortcut: ((IslandShortcutSlot) -> Void)? = nil,
    onPopoverRectChanged: @escaping (CGRect) -> Void,
    onBarRectChanged: @escaping (CGRect) -> Void,
    onLeadingRailRectChanged: @escaping (CGRect) -> Void = { _ in },
    onInteractiveRectsChanged: @escaping ([CGRect]) -> Void = { _ in },
    onMoreButtonRectChanged: ((CGRect) -> Void)? = nil
  ) {
    self.session = session
    self.settings = settings
    self._activePopover = activePopover
    self._controlCenterSubpage = controlCenterSubpage
    self._menuNavState = menuNavState
    self._isKeyboardVisible = isKeyboardVisible
    self._isNativeMenuPresented = isNativeMenuPresented
    self._isPadFloatingRailCollapsed = isPadFloatingRailCollapsed
    self.videoDimensions = videoDimensions
    self.screenSize = screenSize
    self.safeAreaTop = safeAreaTop
    self.safeAreaBottom = safeAreaBottom
    self.safeAreaLeading = safeAreaLeading
    self.safeAreaTrailing = safeAreaTrailing
    self.interfaceOrientation = interfaceOrientation
    self.suppressDockTap = suppressDockTap
    self.isDrawerPresented = isDrawerPresented
    self.isTrailingDrawerAxis = isTrailingDrawerAxis
    self.isLandscapeSearchActive = isLandscapeSearchActive
    self.hasDrawerSearchText = hasDrawerSearchText
    self.isExternalDisplayTrackpadMode = isExternalDisplayTrackpadMode
    self.viewportZoomScale = viewportZoomScale
    self.isViewportZoomed = isViewportZoomed
    self.onResetViewportZoom = onResetViewportZoom
    self.onZoomResetPillRectChanged = onZoomResetPillRectChanged
    self.onSwitchInteractionMode = onSwitchInteractionMode
    self.onOpenLibrary = onOpenLibrary
    self.onToggleLandscapeSearch = onToggleLandscapeSearch
    self.onDismissDrawerSearchKeyboard = onDismissDrawerSearchKeyboard
    self.onOpenClipboard = onOpenClipboard
    self.onOpenSettings = onOpenSettings
    self.onOpenDiagnostics = onOpenDiagnostics
    self.onRequestScreenSize = onRequestScreenSize
    self.onSwitchBuiltInDesktopMode = onSwitchBuiltInDesktopMode
    self.onWillDisconnect = onWillDisconnect
    self.onRequestScreenshotShare = onRequestScreenshotShare
    self.onRequestDisconnectConfirm = onRequestDisconnectConfirm
    self.onIslandShortcutsChanged = onIslandShortcutsChanged
    self.onRequestCustomIslandShortcut = onRequestCustomIslandShortcut
    self.onPopoverRectChanged = onPopoverRectChanged
    self.onBarRectChanged = onBarRectChanged
    self.onLeadingRailRectChanged = onLeadingRailRectChanged
    self.onInteractiveRectsChanged = onInteractiveRectsChanged
    self.onMoreButtonRectChanged = onMoreButtonRectChanged
  }

  private var isLaunchingApp: Bool {
    if case .launching = session.launchState { return true }
    return session.awaitingWindowAppName != nil
  }

  public var body: some View {
    let appInfo = session.currentAppDisplayInfo
    let hostKey = session.activeHostKey ?? ""
    let showsTouchBar = session.hasActiveTouchBar
    let isPad = UIDevice.current.userInterfaceIdiom == .pad

    GeometryReader { proxy in
      let effectiveScreenWidth = proxy.size.width > 10 ? proxy.size.width : (screenSize.width > 0 ? screenSize.width : 402)
      let effectiveScreenHeight = proxy.size.height > 10 ? proxy.size.height : (screenSize.height > 0 ? screenSize.height : 874)
      let isLandscape = effectiveScreenWidth > effectiveScreenHeight
      let resolvedTrailingDrawerAxis = isTrailingDrawerAxis
        ?? (isLandscape && (horizontalSizeClass == .regular || effectiveScreenWidth > effectiveScreenHeight))

      ZStack {
        if isPad {
          PadFloatingRailView(
            session: session,
            settings: settings,
            activePopover: $activePopover,
            controlCenterSubpage: $controlCenterSubpage,
            menuNavState: $menuNavState,
            isKeyboardVisible: $isKeyboardVisible,
            isNativeMenuPresented: $isNativeMenuPresented,
            isCollapsed: $isPadFloatingRailCollapsed,
            popoverMorphNamespace: popoverMorphNamespace,
            videoDimensions: videoDimensions,
            screenWidth: effectiveScreenWidth,
            screenHeight: effectiveScreenHeight,
            safeAreaTop: safeAreaTop,
            safeAreaBottom: safeAreaBottom,
            safeAreaLeading: safeAreaLeading,
            safeAreaTrailing: safeAreaTrailing,
            showsTouchBar: showsTouchBar,
            isLaunchingApp: isLaunchingApp,
            isDrawerPresented: isDrawerPresented,
            isTrailingDrawerAxis: resolvedTrailingDrawerAxis,
            isLandscapeSearchActive: isLandscapeSearchActive,
            hasDrawerSearchText: hasDrawerSearchText,
            onSwitchInteractionMode: onSwitchInteractionMode,
            onOpenLibrary: onOpenLibrary,
            onToggleLandscapeSearch: onToggleLandscapeSearch,
            onDismissDrawerSearchKeyboard: onDismissDrawerSearchKeyboard,
            onOpenClipboard: onOpenClipboard,
            onOpenSettings: onOpenSettings,
            onOpenDiagnostics: onOpenDiagnostics,
            onRequestScreenSize: onRequestScreenSize,
            isExternalDisplayOutputting: isExternalDisplayTrackpadMode,
            onSwitchBuiltInDesktopMode: onSwitchBuiltInDesktopMode,
            onWillDisconnect: onWillDisconnect,
            onPopoverRectChanged: onPopoverRectChanged,
            onMoreButtonRectChanged: onMoreButtonRectChanged
          )
        } else if isLandscape {
          landscapeRailsAndPopovers(
            showsTouchBar: showsTouchBar,
            effectiveScreenWidth: effectiveScreenWidth,
            effectiveScreenHeight: effectiveScreenHeight
          )
        } else {
          portraitBottomDockAndPopovers(
            appInfo: appInfo,
            hostKey: hostKey,
            showsTouchBar: showsTouchBar,
            effectiveScreenWidth: effectiveScreenWidth,
            effectiveScreenHeight: effectiveScreenHeight
          )
        }

        let shouldShowAudioStrip = showAudioDiagnosticsStrip
          && !isDrawerPresented
          && activePopover == .none
          && !isKeyboardVisible
          && session.isAudioActivelyPlaying
          && session.liveAudioJitterStats != nil
        let useEdgePadding = isPad || isLandscape
        let audioPillBottomPadding: CGFloat = useEdgePadding
          ? (safeAreaBottom > 0 ? max(16, safeAreaBottom - 4) : 10)
          : (SessionBottomBarLayout.bottomPaddingFromScreenEdge(safeAreaBottom: safeAreaBottom, isLandscape: false)
             + SessionBottomBarLayout.barHeight
             + 16)

        VStack(spacing: 0) {
          Spacer(minLength: 0)
          if shouldShowAudioStrip, let audioStats = session.liveAudioJitterStats {
            audioDiagnosticsFloatingPill(stats: audioStats)
              .padding(.bottom, audioPillBottomPadding)
              .padding(.horizontal, useEdgePadding ? 80 : 16)
              .transition(.opacity)
          }
        }
        .frame(width: effectiveScreenWidth, height: effectiveScreenHeight)
        .allowsHitTesting(false)
        .animation(shouldShowAudioStrip ? VeilMotion.control : VeilMotion.dismiss, value: shouldShowAudioStrip)

        let shouldShowZoomResetPill = isViewportZoomed
          && viewportZoomScale > LocalViewportZoomState.activeZoomThreshold
          && !isDrawerPresented
          && activePopover == .none
          && !isKeyboardVisible
          && !isExternalDisplayTrackpadMode
          && session.activeDesktopMode == .fullDesktop
        let cutoutForZoomPill = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
          interfaceOrientation: interfaceOrientation,
          safeAreaLeading: safeAreaLeading,
          safeAreaTrailing: safeAreaTrailing
        )
        let zoomPillTopPad: CGFloat = if isPad {
          max(36, safeAreaTop + 12)
        } else if isLandscape {
          max(12, safeAreaTop + 10)
        } else {
          max(10, safeAreaTop + 8)
        }
        let zoomPillLeadingPad: CGFloat = (!isPad && isLandscape)
          ? SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutoutForZoomPill.leading)
          : 0
        let zoomPillTrailingPad: CGFloat = (!isPad && isLandscape)
          ? SessionBottomBarLayout.landscapeTrailingReservedWidth(
            forTrailingCutoutInset: cutoutForZoomPill.trailing,
            screenHeight: effectiveScreenHeight
          )
          : 0

        VStack(spacing: 0) {
          if shouldShowZoomResetPill {
            viewportZoomResetPill
              .padding(.top, zoomPillTopPad)
              .padding(.leading, zoomPillLeadingPad)
              .padding(.trailing, zoomPillTrailingPad)
              .transition(.opacity.combined(with: .scale(0.92)))
          }
          Spacer(minLength: 0)
        }
        .frame(width: effectiveScreenWidth, height: effectiveScreenHeight)
        .animation(shouldShowZoomResetPill ? VeilMotion.control : VeilMotion.dismiss, value: shouldShowZoomResetPill)
      }
      .frame(width: effectiveScreenWidth, height: effectiveScreenHeight)
      .onAppear {
        if isPad {
          onLeadingRailRectChanged(.zero)
        }
      }
      .onChange(of: isLandscape) { _, nowLandscape in
        if !nowLandscape {
          onLeadingRailRectChanged(.zero)
        }
      }
    }
    .ignoresSafeArea(.container, edges: .all)
    .onChange(of: showsTouchBar) { _, hasTouchBar in
      if !hasTouchBar, activePopover == .touchBar {
        withAnimation(VeilMotion.dismiss) {
          activePopover = .none
        }
      }
    }
    .onChange(of: isDrawerPresented) { _, presented in
      if presented {
        pressedIslandSlots.removeAll()
        activeIslandShortcutMenuSlot = nil
        syncNativeMenuPresentedState()
        onLeadingRailRectChanged(.zero)
        if activePopover == .touchBar || activePopover == .menuBar {
          withAnimation(VeilMotion.dismiss) {
            activePopover = .none
          }
        }
      }
    }
    .onChange(of: isKeyboardVisible) { _, visible in
      if visible {
        pressedIslandSlots.removeAll()
        activeIslandShortcutMenuSlot = nil
        syncNativeMenuPresentedState()
      }
    }
    .onChange(of: isNativeMenuPresented) { _, presented in
      if !presented {
        isAppMenuBarPresented = false
        activeIslandShortcutMenuSlot = nil
        pressedIslandSlots.removeAll()
      }
    }
    .onChange(of: session.activeHostKey) { _, _ in
      pressedIslandSlots.removeAll()
      activeIslandShortcutMenuSlot = nil
      syncNativeMenuPresentedState()
    }
    .onDisappear {
      pressedIslandSlots.removeAll()
      activeIslandShortcutMenuSlot = nil
      isAppMenuBarPresented = false
      isNativeMenuPresented = false
    }
    .onChange(of: activePopover) { _, newValue in
      if newValue == .none {
        onPopoverRectChanged(.zero)
      }
      if newValue != .controlCenter {
        controlCenterSubpage = .root
      }
    }
    .onPreferenceChange(HUDInteractiveRectsPreferenceKey.self) { entries in
      let validEntries = entries.filter { !$0.rect.isEmpty && $0.rect.width > 1 && $0.rect.height > 1 }
      let allRects = validEntries.map(\.rect)
      onInteractiveRectsChanged(allRects)

      let leadingRects = validEntries.filter { $0.group == .leadingRail }.map(\.rect)
      if let first = leadingRects.first {
        onLeadingRailRectChanged(leadingRects.dropFirst().reduce(first) { $0.union($1) })
      } else {
        onLeadingRailRectChanged(.zero)
      }

      let primaryRects = validEntries.filter { $0.group == .trailingRail || $0.group == .portraitBar }.map(\.rect)
      if let first = primaryRects.first {
        onBarRectChanged(primaryRects.dropFirst().reduce(first) { $0.union($1) })
      } else {
        onBarRectChanged(.zero)
      }

      let zoomPillRect = validEntries.first(where: { $0.group == .zoomResetPill })?.rect ?? .zero
      onZoomResetPillRectChanged?(zoomPillRect)
    }
    .preferredColorScheme(.dark)
  }

  // MARK: - Portrait Horizontal Bottom Dock

  private func portraitBottomDockAndPopovers(
    appInfo: (name: String, path: String?),
    hostKey: String,
    showsTouchBar: Bool,
    effectiveScreenWidth: CGFloat,
    effectiveScreenHeight: CGFloat
  ) -> some View {
    let dockContainerWidth = SessionBottomBarLayout.effectiveDockContainerWidth(
      screenWidth: effectiveScreenWidth,
      screenHeight: effectiveScreenHeight,
      safeAreaLeading: safeAreaLeading,
      safeAreaTrailing: safeAreaTrailing
    )
    let innerWidth = max(180, dockContainerWidth - SessionBottomBarLayout.horizontalMargin * 2)
    let leftWidth = SessionBottomBarLayout.leftCapsuleWidth(
      containerWidth: dockContainerWidth,
      showsTouchBar: showsTouchBar
    )
    let bottomPad = SessionBottomBarLayout.bottomPaddingFromScreenEdge(
      safeAreaBottom: safeAreaBottom,
      isLandscape: false
    )

    let titles = session.menuBar?.titles ?? []
    let menuPopoverWidth = MenuBarPopoverLayout.totalPopoverWidth(
      isRegularWidth: horizontalSizeClass == .regular,
      screenWidth: dockContainerWidth,
      navState: menuNavState,
      titles: titles,
      fetchedMenus: session.fetchedMenus
    )
    let menuLeadingOffset = MenuBarPopoverLayout.clampedLeadingOffset(
      popoverWidth: menuPopoverWidth,
      anchorTrailingX: leftWidth,
      containerInnerWidth: innerWidth
    )
    let maxPopoverVerticalSpace = max(170, effectiveScreenHeight - bottomPad - SessionBottomBarLayout.barHeight - 28)
    let maxMenuHeight = min(MenuBarPopoverLayout.maxHeight(screenHeight: effectiveScreenHeight), maxPopoverVerticalSpace)
    let maxPortraitCCHeight = min(
      ControlCenterLayout.maxPanelHeight(screenHeight: effectiveScreenHeight),
      max(180, effectiveScreenHeight - bottomPad - SessionBottomBarLayout.barHeight - SessionBottomBarLayout.popoverVerticalSpacing - 28)
    )
    let ccPanelWidth = SessionBottomBarLayout.controlCenterWidth(containerWidth: dockContainerWidth)

    let showsPortraitGrabber = (activePopover == .none)
    let isControlCenterOpen = (activePopover == .controlCenter)
    let hasTopRowPopover = (activePopover == .menuBar || activePopover == .touchBar)

    return SystemGlassContainer(spacing: SessionBottomBarLayout.glassContainerSpacing) {
      ZStack(alignment: .bottomTrailing) {
        VStack(spacing: 0) {
          if hasTopRowPopover {
            portraitPopoverOverlayRow(
              showsTouchBar: showsTouchBar,
              effectiveScreenWidth: dockContainerWidth,
              innerWidth: innerWidth,
              menuLeadingOffset: menuLeadingOffset,
              menuPopoverWidth: menuPopoverWidth,
              maxMenuHeight: maxMenuHeight
            )
            .padding(.bottom, SessionBottomBarLayout.popoverVerticalSpacing)
          }

          if showsPortraitGrabber {
            portraitDockGrabberHitTarget
              .padding(.top, -4)
          }

          HStack(spacing: SessionBottomBarLayout.elementSpacing) {
            ZStack {
              Color.clear
                .frame(width: leftWidth, height: SessionBottomBarLayout.barHeight)
                .allowsHitTesting(false)

              if activePopover != .menuBar {
                leftAppMenuCapsule(appInfo: appInfo, hostKey: hostKey, width: leftWidth)
                  .systemGlassMorph(id: "menuBarMorph", in: popoverMorphNamespace)
              }
            }

            if showsTouchBar {
              ZStack {
                Color.clear
                  .frame(
                    width: SessionBottomBarLayout.touchBarButtonWidth,
                    height: SessionBottomBarLayout.barHeight
                  )
                  .allowsHitTesting(false)

                if activePopover != .touchBar {
                  middleTouchBarCapsule
                    .systemGlassMorph(id: "touchBarMorph", in: popoverMorphNamespace)
                }
              }
              .transition(.scale(scale: 0.82).combined(with: .opacity))
            }

            Color.clear
              .frame(
                width: SessionBottomBarLayout.moreButtonDiameter,
                height: SessionBottomBarLayout.moreButtonDiameter
              )
              .allowsHitTesting(false)
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                if rect.width > 1, rect.height > 1 {
                  onMoreButtonRectChanged?(rect)
                }
              }
          }
          .frame(width: innerWidth, height: SessionBottomBarLayout.barHeight)
          .animation(VeilMotion.control, value: showsTouchBar)
          .reportHUDInteractiveRect(.portraitBar)
        }

        if isControlCenterOpen {
          SessionControlCenterPopoverView(
            session: session,
            settings: settings,
            subpage: $controlCenterSubpage,
            isKeyboardVisible: $isKeyboardVisible,
            videoDimensions: videoDimensions,
            panelWidth: ccPanelWidth,
            maxPanelHeight: maxPortraitCCHeight,
            onSwitchInteractionMode: onSwitchInteractionMode,
            onOpenClipboard: onOpenClipboard,
            onOpenLibrary: onOpenLibrary,
            onOpenSettings: onOpenSettings,
            onRequestScreenSize: onRequestScreenSize,
            onWillDisconnect: onWillDisconnect,
            onDismiss: {
              withAnimation(VeilMotion.dismiss) {
                activePopover = .none
              }
            },
            isExternalDisplayOutputting: isExternalDisplayTrackpadMode,
            onSwitchBuiltInDesktopMode: onSwitchBuiltInDesktopMode
          )
          .systemGlassMorph(
            id: "controlCenterMorph",
            in: popoverMorphNamespace,
            fallbackTransitionAnchor: .bottomTrailing
          )
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            onPopoverRectChanged(rect)
          }
          .padding(.bottom, SessionBottomBarLayout.barHeight + SessionBottomBarLayout.popoverVerticalSpacing)
        } else {
          rightMoreCircleButton(diameter: SessionBottomBarLayout.moreButtonDiameter)
            .systemGlassMorph(id: "controlCenterMorph", in: popoverMorphNamespace)
        }
      }
      .frame(width: innerWidth, alignment: .bottomTrailing)
    }
    .padding(.horizontal, SessionBottomBarLayout.horizontalMargin)
    .padding(.bottom, bottomPad)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
  }

  private var portraitDockGrabberHitTarget: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      Capsule()
        .fill(Color.white.opacity(0.60))
        .frame(width: 38, height: 4.5)
        .padding(.bottom, 3.5)
    }
    .frame(width: 136, height: 16)
    .contentShape(Rectangle())
    .accessibilityIdentifier("portraitDockGrabber")
    .reportHUDInteractiveRect(.portraitGrabber)
  }

  // MARK: - Landscape Unified Right Vertical Edge Rail + Leftward Popovers

  private func landscapeRailsAndPopovers(
    showsTouchBar: Bool,
    effectiveScreenWidth: CGFloat,
    effectiveScreenHeight: CGFloat
  ) -> some View {
    let cutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: interfaceOrientation,
      safeAreaLeading: safeAreaLeading,
      safeAreaTrailing: safeAreaTrailing
    )
    let leadingReservedWidth = SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutout.leading)
    let trailingReservedWidth = SessionBottomBarLayout.landscapeTrailingReservedWidth(
      forTrailingCutoutInset: cutout.trailing,
      screenHeight: effectiveScreenHeight
    )
    let popoverTrailingInset = SessionBottomBarLayout.landscapePopoverTrailingInset(
      forTrailingCutoutInset: cutout.trailing,
      screenHeight: effectiveScreenHeight
    )

    let hasTouchBarSlot = showsTouchBar
    let isTouchBarVisible = hasTouchBarSlot && !isDrawerPresented
    let rightRail = SessionBottomBarLayout.rightRailGeometry(
      screenHeight: effectiveScreenHeight,
      showsTouchBar: hasTouchBarSlot,
      trailingCutoutInset: cutout.trailing,
      isDrawerPresented: isDrawerPresented
    )

    let anchorIndex = SessionBottomBarLayout.landscapePopoverAnchorIndex(
      for: activePopover,
      showsTouchBar: hasTouchBarSlot
    )
    let anchorCenterY = rightRail.buttonCenterY(at: anchorIndex)
    let landscapeBottomMargin = max(12, safeAreaBottom)
    let maxLandscapePopoverHeight: CGFloat = switch activePopover {
    case .controlCenter:
      ControlCenterLayout.landscapeMaxPanelHeight(
        screenHeight: effectiveScreenHeight,
        topMargin: 12,
        bottomMargin: landscapeBottomMargin
      )
    case .touchBar:
      SessionBottomBarLayout.landscapeTouchBarMaxHeight(
        screenHeight: effectiveScreenHeight,
        topMargin: 12,
        bottomMargin: landscapeBottomMargin
      )
    case .none, .menuBar:
      SessionBottomBarLayout.landscapeMaxPopoverHeight(screenHeight: effectiveScreenHeight)
    }
    let landscapeCCWidth = SessionBottomBarLayout.controlCenterWidth(
      containerWidth: min(402, effectiveScreenWidth - leadingReservedWidth - trailingReservedWidth)
    )

    let islandShortcuts = settings.islandShortcuts(for: session.activeHostKey)
    let islandGeometry = LandscapeIslandShortcutGeometry.resolve(
      screenSize: CGSize(width: effectiveScreenWidth, height: effectiveScreenHeight),
      leadingCutoutInset: cutout.leading,
      trailingCutoutInset: cutout.trailing,
      isPad: false,
      isExternalDisplayTrackpadMode: isExternalDisplayTrackpadMode
    )

    return ZStack {
      SystemGlassContainer(spacing: 6) {
        ZStack {
          // 1. Leftward Popover Layer anchored to the tapped right-rail circle
          if activePopover != .none {
            LandscapeRailAnchoredPopoverLayout(
              anchorCenterY: anchorCenterY,
              trailingInset: popoverTrailingInset,
              leadingClearance: leadingReservedWidth + 8,
              topMargin: 12,
              bottomMargin: landscapeBottomMargin,
              maxPopoverHeight: maxLandscapePopoverHeight
            ) {
              landscapePopoverContent(
                showsTouchBar: isTouchBarVisible,
                effectiveScreenWidth: effectiveScreenWidth,
                popoverTrailingInset: popoverTrailingInset,
                leadingReservedWidth: leadingReservedWidth,
                maxPopoverHeight: maxLandscapePopoverHeight,
                ccPanelWidth: landscapeCCWidth
              )
            }
            .animation(VeilMotion.panel, value: anchorCenterY)
          }

          // 2. Unified Right Vertical Rail (`⊞`/`×`, optional `操作`, `⌨️`/`🔍`, `•••`):
          //    - Keeps the left/center/bottom Mac canvas 100% unobstructed.
          //    - When Dynamic Island is on the right (`landscapeLeft`), shifts strictly inward (`edgeMargin = cutout + 4pt`)
          //      so all controls stay completely clear of even maximum dual-Live-Activity Dynamic Island expansions.
          //    - Reuses the exact same fixed slot anchors across drawer open/close so zero reflow or overlap occurs.
          HStack(spacing: 0) {
            Spacer(minLength: 0)

            landscapeRightRailPrimaryGlassStack(
              rail: rightRail,
              hasTouchBarSlot: hasTouchBarSlot,
              isTouchBarVisible: isTouchBarVisible
            )
            .animation(VeilMotion.control, value: hasTouchBarSlot)
            .padding(.trailing, rightRail.edgeMargin)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
      }

      // 3. Isolated Dynamic Island top/bottom adjacent shortcut keycaps:
      //    Strictly OUTSIDE the right-rail `GlassEffectContainer` so zero stretching/morph coupling occurs.
      if let islandGeometry, islandShortcuts.hasAnyVisibleSlot {
        landscapeIslandShortcutSlotsLayer(
          geometry: islandGeometry,
          shortcuts: islandShortcuts
        )
      }
    }
    .environment(\.layoutDirection, .leftToRight)
    .frame(width: effectiveScreenWidth, height: effectiveScreenHeight)
  }

  private func landscapeIslandShortcutSlotsLayer(
    geometry: LandscapeIslandShortcutGeometry,
    shortcuts: HostIslandShortcuts
  ) -> some View {
    let isSlotInteractive = !isDrawerPresented

    return ZStack {
      ForEach(shortcuts.visibleActiveSlots) { slot in
        let slotFrame = geometry.frame(for: slot)
        landscapeIslandShortcutButton(
          slot: slot,
          slotCount: shortcuts.slotCount,
          action: shortcuts.action(for: slot),
          diameter: geometry.buttonDiameter,
          isInteractive: isSlotInteractive
        )
        .position(x: slotFrame.midX, y: slotFrame.midY)
      }
    }
    .frame(width: geometry.screenSize.width, height: geometry.screenSize.height)
    .allowsHitTesting(isSlotInteractive)
  }

  private func landscapeIslandShortcutButton(
    slot: IslandShortcutSlot,
    slotCount: IslandShortcutSlotCount,
    action: IslandShortcutAction,
    diameter: CGFloat,
    isInteractive: Bool
  ) -> some View {
    let isActiveMuteState = action == .toggleHostMute && !settings.muteHostAudio
    let labelColor: Color = if action == .disconnect {
      Color(red: 1.0, green: 0.33, blue: 0.29)
    } else if isActiveMuteState {
      activeAccentColor
    } else {
      Color.white
    }
    let presentation = LandscapeIslandShortcutButtonPresentation.resolve(
      for: action,
      diameter: diameter,
      muteHostAudio: settings.muteHostAudio
    )
    let isPressed = pressedIslandSlots.contains(slot) && isInteractive

    return ZStack {
      Text(presentation.label)
        .font(.system(size: presentation.fontSize, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(presentation.minimumScaleFactor)
        .allowsTightening(true)
        .foregroundStyle(labelColor)
        .padding(.horizontal, presentation.label.count >= 4 ? 2 : 3)
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)

      NativeIslandShortcutButtonRepresentable(
        slot: slot,
        slotCount: slotCount,
        action: action,
        isLongPressMenuEnabled: isInteractive,
        onPrimaryTap: {
          performIslandShortcut(action)
        },
        onSelectAction: { newAction in
          replaceIslandShortcut(slot: slot, with: newAction)
        },
        onRequestCustomEditor: {
          pressedIslandSlots.remove(slot)
          if activeIslandShortcutMenuSlot == slot {
            activeIslandShortcutMenuSlot = nil
          }
          syncNativeMenuPresentedState()
          onRequestCustomIslandShortcut?(slot)
        },
        onHighlightChanged: { pressed in
          if pressed && isInteractive {
            pressedIslandSlots.insert(slot)
          } else {
            pressedIslandSlots.remove(slot)
          }
        },
        onMenuWillPresent: {
          pressedIslandSlots.remove(slot)
          if activePopover != .none {
            withAnimation(VeilMotion.dismiss) {
              activePopover = .none
            }
          }
          activeIslandShortcutMenuSlot = slot
          syncNativeMenuPresentedState()
        },
        onMenuDidEnd: {
          pressedIslandSlots.remove(slot)
          if activeIslandShortcutMenuSlot == slot {
            activeIslandShortcutMenuSlot = nil
          }
          syncNativeMenuPresentedState()
        }
      )
      .frame(width: diameter, height: diameter)
    }
    .frame(width: diameter, height: diameter)
    .background(dockCharcoalWash, in: Circle())
    .contentShape(Circle())
    .scaleEffect(isPressed ? 0.96 : 1.0)
    .opacity(isPressed ? 0.88 : 1.0)
    .animation(VeilMotion.micro, value: isPressed)
    .systemGlassCircle(interactive: true, tint: dockGlassTint)
    .systemGlassIdentityTransition()
    .frame(width: diameter, height: diameter)
    .fixedSize()
    .opacity(isInteractive ? 1 : 0)
    .allowsHitTesting(isInteractive)
    .accessibilityHidden(!isInteractive)
    .reportHUDInteractiveRect(.islandShortcut, isActive: isInteractive)
    .animation(VeilMotion.control, value: presentation.label)
    .animation(isInteractive ? VeilMotion.control : VeilMotion.dismiss, value: isInteractive)
    .onDisappear {
      pressedIslandSlots.remove(slot)
      if activeIslandShortcutMenuSlot == slot {
        activeIslandShortcutMenuSlot = nil
        syncNativeMenuPresentedState()
      }
    }
  }

  private func syncNativeMenuPresentedState() {
    let next = isAppMenuBarPresented || activeIslandShortcutMenuSlot != nil
    if isNativeMenuPresented != next {
      isNativeMenuPresented = next
    }
  }

  private func replaceIslandShortcut(slot: IslandShortcutSlot, with newAction: IslandShortcutAction) {
    HapticFeedback.shared.impact(.light)
    if let hostKey = session.activeHostKey, !hostKey.isEmpty {
      if let updated = settings.updateIslandShortcut(slot: slot, to: newAction, for: hostKey) {
        onIslandShortcutsChanged?(hostKey, updated)
      }
    }
    if newAction == .none {
      pressedIslandSlots.remove(slot)
      if activeIslandShortcutMenuSlot == slot {
        activeIslandShortcutMenuSlot = nil
      }
      syncNativeMenuPresentedState()
    }
  }

  private func performIslandShortcut(_ action: IslandShortcutAction) {
    HapticFeedback.shared.impact(action == .disconnect ? .medium : .light)
    IslandShortcutDispatcher.perform(
      action,
      dismissActivePopover: {
        if activePopover != .none {
          withAnimation(VeilMotion.dismiss) {
            activePopover = .none
          }
        }
      },
      sendKeyCombo: { modifiers, keysym in
        session.sendKeyCombo(modifiers: modifiers, keysym: keysym)
      },
      sendKeyTap: { keysym in
        session.sendKeyTap(keysym: keysym)
      },
      toggleKeyboard: {
        isKeyboardVisible.toggle()
      },
      requestScreenshotShare: {
        if let onRequestScreenshotShare {
          onRequestScreenshotShare()
        } else {
          ScreenshotShareCoordinator.shared.requestCapture()
        }
      },
      requestDisconnect: {
        if let onRequestDisconnectConfirm {
          onRequestDisconnectConfirm()
        } else {
          onWillDisconnect?()
          session.disconnect()
        }
      },
      openLibrary: {
        onOpenLibrary()
      },
      toggleHostMute: {
        let nextMuted = !settings.muteHostAudio
        withAnimation(VeilMotion.control) {
          settings.muteHostAudio = nextMuted
        }
        _ = session.setAudioConfig(muteHostAudio: nextMuted)
        session.emitToast(
          nextMuted ? "远程时已静音 Mac" : "已开启 Mac 同响",
          systemImage: nextMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        )
      }
    )
  }

  private func landscapeRightRailPrimaryGlassStack(
    rail: LandscapeRailGeometry,
    hasTouchBarSlot: Bool,
    isTouchBarVisible: Bool
  ) -> some View {
    let diameter = rail.buttonDiameter
    return VStack(spacing: rail.spacing) {
      landscapeMenuBarMorphSlot(diameter: diameter)
        .frame(width: diameter, height: diameter)
        .fixedSize()
        .reportHUDInteractiveRect(.trailingRail)

      if hasTouchBarSlot {
        landscapeTouchBarMorphSlot(diameter: diameter)
          .frame(width: diameter, height: diameter)
          .fixedSize()
          .opacity(isTouchBarVisible ? 1 : 0)
          .allowsHitTesting(isTouchBarVisible)
          .accessibilityHidden(!isTouchBarVisible)
          .reportHUDInteractiveRect(.trailingRail, isActive: isTouchBarVisible)
          .animation(isTouchBarVisible ? VeilMotion.control : VeilMotion.dismiss, value: isTouchBarVisible)
          .transition(.opacity)
      }

      landscapeKeyboardOrSearchCircleButton(diameter: diameter)
        .frame(width: diameter, height: diameter)
        .fixedSize()
        .reportHUDInteractiveRect(.trailingRail)

      landscapeMoreMorphSlot(diameter: diameter)
        .frame(width: diameter, height: diameter)
        .fixedSize()
        .reportHUDInteractiveRect(.trailingRail)
    }
  }

  private func landscapeMenuBarMorphSlot(diameter: CGFloat) -> some View {
    ZStack {
      Color.clear
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)

      if activePopover != .menuBar {
        landscapeLibraryCircleButton(diameter: diameter)
          .systemGlassMorph(id: "menuBarMorph", in: popoverMorphNamespace)
      }
    }
  }

  private func landscapeTouchBarMorphSlot(diameter: CGFloat) -> some View {
    ZStack {
      Color.clear
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)

      if activePopover != .touchBar {
        landscapeTouchBarCircleButton(diameter: diameter)
          .systemGlassMorph(id: "touchBarMorph", in: popoverMorphNamespace)
      }
    }
  }

  private func landscapeMoreMorphSlot(diameter: CGFloat) -> some View {
    ZStack {
      Color.clear
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)

      if activePopover != .controlCenter {
        rightMoreCircleButton(diameter: diameter)
          .systemGlassMorph(id: "controlCenterMorph", in: popoverMorphNamespace)
      }
    }
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
      if rect.width > 1, rect.height > 1 {
        onMoreButtonRectChanged?(rect)
      }
    }
  }

  @ViewBuilder
  private func landscapePopoverContent(
    showsTouchBar: Bool,
    effectiveScreenWidth: CGFloat,
    popoverTrailingInset: CGFloat,
    leadingReservedWidth: CGFloat,
    maxPopoverHeight: CGFloat,
    ccPanelWidth: CGFloat
  ) -> some View {
    let maxAvailableHorizontal = max(220, effectiveScreenWidth - popoverTrailingInset - leadingReservedWidth - 8)

    switch activePopover {
    case .none:
      EmptyView()

    case .menuBar:
      NativeMenuBarPopoverView(
        session: session,
        navState: $menuNavState,
        screenWidth: min(402, maxAvailableHorizontal),
        maxHeight: maxPopoverHeight,
        onDismiss: {
          withAnimation(VeilMotion.dismiss) {
            activePopover = .none
          }
        }
      )
      .systemGlassMorph(id: "menuBarMorph", in: popoverMorphNamespace, fallbackTransitionAnchor: .trailing)
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
        onPopoverRectChanged(rect)
      }

    case .touchBar:
      if showsTouchBar {
        SessionTouchBarPopoverView(
          items: session.touchBarItems,
          axis: .vertical,
          maxWidth: min(240, maxAvailableHorizontal),
          maxHeight: maxPopoverHeight,
          onPressButton: { path in
            session.pressTouchBarItem(path: path)
          },
          onChangeSlider: { path, val in
            session.setTouchBarValue(path: path, value: val)
          }
        )
        .systemGlassMorph(id: "touchBarMorph", in: popoverMorphNamespace, fallbackTransitionAnchor: .trailing)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
          onPopoverRectChanged(rect)
        }
      }

    case .controlCenter:
      SessionControlCenterPopoverView(
        session: session,
        settings: settings,
        subpage: $controlCenterSubpage,
        isKeyboardVisible: $isKeyboardVisible,
        videoDimensions: videoDimensions,
        panelWidth: min(ccPanelWidth, maxAvailableHorizontal),
        maxPanelHeight: maxPopoverHeight,
        onSwitchInteractionMode: onSwitchInteractionMode,
        onOpenClipboard: onOpenClipboard,
        onOpenLibrary: onOpenLibrary,
        onOpenSettings: onOpenSettings,
        onRequestScreenSize: onRequestScreenSize,
        onWillDisconnect: onWillDisconnect,
        onDismiss: {
          withAnimation(VeilMotion.dismiss) {
            activePopover = .none
          }
        },
        isExternalDisplayOutputting: isExternalDisplayTrackpadMode,
        onSwitchBuiltInDesktopMode: onSwitchBuiltInDesktopMode
      )
      .systemGlassMorph(id: "controlCenterMorph", in: popoverMorphNamespace, fallbackTransitionAnchor: .trailing)
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
        onPopoverRectChanged(rect)
      }
    }
  }

  // MARK: - Mutually Exclusive Portrait Popovers (`^`, `操作`)

  @ViewBuilder
  private func portraitPopoverOverlayRow(
    showsTouchBar: Bool,
    effectiveScreenWidth: CGFloat,
    innerWidth: CGFloat,
    menuLeadingOffset: CGFloat,
    menuPopoverWidth: CGFloat,
    maxMenuHeight: CGFloat
  ) -> some View {
    switch activePopover {
    case .none, .controlCenter:
      EmptyView()

    case .menuBar:
      HStack(spacing: 0) {
        Color.clear
          .frame(width: menuLeadingOffset, height: 1)

        NativeMenuBarPopoverView(
          session: session,
          navState: $menuNavState,
          screenWidth: effectiveScreenWidth,
          maxHeight: maxMenuHeight,
          onDismiss: {
            withAnimation(VeilMotion.dismiss) {
              activePopover = .none
            }
          }
        )
        .systemGlassMorph(id: "menuBarMorph", in: popoverMorphNamespace, fallbackTransitionAnchor: .bottomLeading)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
          onPopoverRectChanged(rect)
        }

        Spacer(minLength: 0)
      }
      .frame(width: innerWidth, alignment: .leading)
      .animation(VeilMotion.control, value: menuPopoverWidth)
      .animation(VeilMotion.control, value: menuLeadingOffset)

    case .touchBar:
      if showsTouchBar {
        HStack(spacing: 0) {
          Spacer(minLength: 0)

          SessionTouchBarPopoverView(
            items: session.touchBarItems,
            maxWidth: innerWidth,
            onPressButton: { path in
              session.pressTouchBarItem(path: path)
            },
            onChangeSlider: { path, val in
              session.setTouchBarValue(path: path, value: val)
            }
          )
          .systemGlassMorph(id: "touchBarMorph", in: popoverMorphNamespace, fallbackTransitionAnchor: .bottom)
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            onPopoverRectChanged(rect)
          }

          Spacer(minLength: 0)
        }
        .frame(width: innerWidth)
      }
    }
  }

  // MARK: - Landscape Right Rail Glass Elements

  private func landscapeLibraryCircleButton(
    diameter: CGFloat = SessionBottomBarLayout.landscapeRailButtonDiameter
  ) -> some View {
    let isMenuOpen = isAppMenuBarPresented || activePopover == .menuBar

    return ZStack {
      ZStack {
        if isLaunchingApp, !isDrawerPresented {
          ProgressView()
            .controlSize(.mini)
            .tint(.white)
        } else {
          Image(systemName: isDrawerPresented ? "xmark" : "square.grid.2x2")
            .font(.system(size: diameter < 46 ? 16 : 17, weight: .semibold))
            .foregroundStyle((isMenuOpen && !isDrawerPresented) ? activeAccentColor : Color.white)
            .contentTransition(.symbolEffect(.replace))
            .animation(VeilMotion.control, value: isMenuOpen)
            .animation(VeilMotion.control, value: isDrawerPresented)
        }
      }
      .frame(width: diameter, height: diameter)
      .allowsHitTesting(false)

      NativeLongPressMenuBarRepresentable(
        accessibilityIdentifier: isDrawerPresented ? "landscapeDrawerCloseButton" : "bottomBarLibraryButton",
        session: session,
        isLongPressMenuEnabled: !isDrawerPresented,
        onPrimaryTap: {
          if activePopover != .none {
            withAnimation(VeilMotion.dismiss) {
              activePopover = .none
            }
          }
          onOpenLibrary()
        },
        onPressMenuItem: { path in
          session.pressMenuItem(path: path)
        },
        onHighlightChanged: { pressed in
          isLandscapeLibraryPressed = pressed
        },
        onMenuWillPresent: {
          isLandscapeLibraryPressed = false
          if activePopover != .none {
            withAnimation(VeilMotion.dismiss) {
              activePopover = .none
            }
          }
          isAppMenuBarPresented = true
          syncNativeMenuPresentedState()
        },
        onMenuDidEnd: {
          isLandscapeLibraryPressed = false
          isAppMenuBarPresented = false
          syncNativeMenuPresentedState()
        }
      )
      .frame(width: diameter, height: diameter)
    }
    .frame(width: diameter, height: diameter)
    .background(dockCharcoalWash, in: Circle())
    .scaleEffect(isLandscapeLibraryPressed ? 0.96 : 1.0)
    .opacity(isLandscapeLibraryPressed ? 0.88 : 1.0)
    .animation(VeilMotion.micro, value: isLandscapeLibraryPressed)
    .systemGlassCircle(interactive: true, tint: dockGlassTint)
    .accessibilityLabel(isDrawerPresented ? "关闭资源库" : "打开 App 资源库")
  }

  private func landscapeTouchBarCircleButton(
    diameter: CGFloat = SessionBottomBarLayout.landscapeRailButtonDiameter
  ) -> some View {
    let isExpanded = activePopover == .touchBar

    return Button {
      HapticFeedback.shared.impact(.light)
      let next = SessionBottomBarLayout.nextPopover(current: activePopover, tapped: .touchBar)
      withAnimation(next == .none ? VeilMotion.dismiss : VeilMotion.panel) {
        activePopover = next
      }
    } label: {
      Text("操作")
        .font(.system(size: diameter < 46 ? 12.5 : 13.5, weight: .semibold))
        .lineLimit(1)
        .foregroundStyle(isExpanded ? activeAccentColor : Color.white)
        .animation(VeilMotion.control, value: isExpanded)
        .frame(width: diameter, height: diameter)
        .background(dockCharcoalWash, in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.veilControl)
    .systemGlassCircle(interactive: true, tint: dockGlassTint)
    .accessibilityIdentifier("bottomBarOpsButton")
  }

  private func landscapeKeyboardOrSearchCircleButton(
    diameter: CGFloat = SessionBottomBarLayout.landscapeRailButtonDiameter
  ) -> some View {
    let symbolName = isDrawerPresented ? "magnifyingglass" : "keyboard"
    let isHighlighted = isDrawerPresented
      ? (isLandscapeSearchActive || hasDrawerSearchText)
      : isKeyboardVisible

    return Button {
      HapticFeedback.shared.impact(.light)
      if activePopover != .none {
        withAnimation(VeilMotion.dismiss) {
          activePopover = .none
        }
      }
      if isDrawerPresented {
        onToggleLandscapeSearch()
      } else {
        isKeyboardVisible.toggle()
      }
    } label: {
      Image(systemName: symbolName)
        .font(.system(size: diameter < 46 ? 16 : 17, weight: .semibold))
        .foregroundStyle(isHighlighted ? activeAccentColor : Color.white)
        .contentTransition(.symbolEffect(.replace))
        .animation(VeilMotion.control, value: symbolName)
        .animation(VeilMotion.control, value: isHighlighted)
        .frame(width: diameter, height: diameter)
        .background(dockCharcoalWash, in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.veilControl)
    .systemGlassCircle(interactive: true, tint: dockGlassTint)
    .systemGlassIdentityTransition()
    .accessibilityIdentifier(isDrawerPresented ? "landscapeDrawerSearchButton" : "landscapeRailKeyboardButton")
    .accessibilityLabel(isDrawerPresented ? "搜索应用和窗口" : "键盘")
  }

  // MARK: - Portrait Bottom Dock Independent Glass Elements

  private func leftAppMenuCapsule(
    appInfo: (name: String, path: String?),
    hostKey: String,
    width: CGFloat
  ) -> some View {
    let isMenuOpen = activePopover == .menuBar

    return HStack(spacing: 4) {
      Button {
        guard !suppressDockTap, !suppressNextLibraryTap else { return }
        HapticFeedback.shared.impact(.light)
        if activePopover != .none {
          withAnimation(VeilMotion.dismiss) {
            activePopover = .none
          }
        }
        onOpenLibrary()
      } label: {
        HStack(spacing: 9) {
          if let appPath = appInfo.path, !appPath.isEmpty {
            CachedAppIconView(
              path: appPath,
              hostKey: hostKey,
              iconCache: session.iconCache,
              size: 26,
              cornerRadius: 6.5,
              fallbackGlyph: String(appInfo.name.prefix(1))
            )
          } else {
            Image(systemName: session.activeDesktopMode == .fullDesktop ? "desktopcomputer" : "macwindow")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(.white)
              .frame(width: 26, height: 26)
          }

          Text(appInfo.name)
            .font(.system(size: 15.5, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)

          Spacer(minLength: 2)
        }
        .animation(VeilMotion.control, value: appInfo.name)
        .padding(.leading, 14)
        .frame(maxWidth: .infinity, minHeight: SessionBottomBarLayout.barHeight, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.veilControl)
      .matchedGeometryEffect(id: "activeAppHeader", in: appIdentityNamespace)
      .accessibilityIdentifier("bottomBarLibraryButton")

      if isLaunchingApp {
        ProgressView()
          .controlSize(.mini)
          .tint(.white)
          .transition(.opacity.combined(with: .scale(0.98)))
      }

      ZStack {
        Image(systemName: "chevron.up")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle((isMenuOpen || isAppMenuBarPresented) ? activeAccentColor : Color.white.opacity(0.76))
          .animation(VeilMotion.control, value: isMenuOpen || isAppMenuBarPresented)
          .allowsHitTesting(false)

        NativeMenuButtonRepresentable(
          accessibilityIdentifier: "bottomBarAppButton",
          menuBuilder: { scope in
            NativeAppMenuBuilder.buildRootMenu(
              session: session,
              scope: scope
            ) { path in
              session.pressMenuItem(path: path)
            }
          },
          onPressMenuItem: { path in
            session.pressMenuItem(path: path)
          },
          onMenuWillPresent: {
            if activePopover != .none {
              withAnimation(VeilMotion.dismiss) {
                activePopover = .none
              }
            }
            isAppMenuBarPresented = true
            syncNativeMenuPresentedState()
          },
          onMenuDidEnd: {
            isAppMenuBarPresented = false
            syncNativeMenuPresentedState()
          }
        )
      }
      .frame(width: 44, height: SessionBottomBarLayout.barHeight)
    }
    .padding(.trailing, 4)
    .frame(width: width, height: SessionBottomBarLayout.barHeight)
    .background(dockCharcoalWash, in: Capsule())
    .systemGlassCapsule(interactive: true, tint: dockGlassTint)
  }

  private var middleTouchBarCapsule: some View {
    let isExpanded = activePopover == .touchBar

    return Button {
      guard !suppressDockTap, !suppressNextLibraryTap else { return }
      HapticFeedback.shared.impact(.light)
      let next = SessionBottomBarLayout.nextPopover(current: activePopover, tapped: .touchBar)
      withAnimation(next == .none ? VeilMotion.dismiss : VeilMotion.panel) {
        activePopover = next
      }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "slider.horizontal.below.rectangle")
          .font(.system(size: 14, weight: .semibold))
        Text("操作")
          .font(.system(size: 14.5, weight: .medium))
          .lineLimit(1)
      }
      .foregroundStyle(isExpanded ? activeAccentColor : Color.white)
      .animation(VeilMotion.control, value: isExpanded)
      .frame(
        width: SessionBottomBarLayout.touchBarButtonWidth,
        height: SessionBottomBarLayout.barHeight
      )
      .background(dockCharcoalWash, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.veilControl)
    .systemGlassCapsule(interactive: true, tint: dockGlassTint)
    .accessibilityIdentifier("bottomBarOpsButton")
  }

  private var viewportZoomResetPill: some View {
    let label = String(format: "%.1f×", Double(viewportZoomScale))
    return Button {
      HapticFeedback.shared.impact(.light)
      onResetViewportZoom?()
    } label: {
      HStack(spacing: 4) {
        Text(label)
          .font(.system(size: 13, weight: .semibold, design: .rounded))
          .monospacedDigit()
          .foregroundStyle(Color.white)
        Image(systemName: "arrow.counterclockwise")
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.76))
      }
      .padding(.horizontal, 12)
      .frame(height: 32)
      .background(dockCharcoalWash, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.veilControl)
    .systemGlassCapsule(interactive: true, tint: dockGlassTint)
    .systemGlassIdentityTransition()
    .fixedSize()
    .accessibilityLabel("重置画面缩放")
    .accessibilityValue(String(format: "%.1f倍", Double(viewportZoomScale)))
    .accessibilityHint("轻点恢复 1.0 倍画面")
    .accessibilityIdentifier("viewportZoomResetPill")
    .reportHUDInteractiveRect(.zoomResetPill)
  }

  private func audioDiagnosticsFloatingPill(stats: AudioJitterStats) -> some View {
    let hasRateMismatch = stats.isHardwareSampleRateMismatched || stats.isCaptureSourceRateMismatched
    let dotColor: Color = if stats.isConcealing || stats.recentUnderrunCount > 0 || hasRateMismatch {
      .orange
    } else if stats.isPrebuffering {
      activeAccentColor
    } else {
      Color(red: 0.36, green: 0.90, blue: 0.52)
    }
    let captureLine = stats.compactCaptureOverlayLine
    let pillContent = HStack(spacing: 6) {
      Circle()
        .fill(dotColor)
        .frame(width: 5.5, height: 5.5)

      VStack(alignment: .leading, spacing: 2) {
        Text(stats.compactPrimaryOverlayLine)
          .font(.system(size: 10, weight: .medium).monospacedDigit())
          .foregroundStyle(stats.isHardwareSampleRateMismatched ? .orange : Color.white.opacity(0.94))
          .lineLimit(1)
          .minimumScaleFactor(0.75)

        if let captureLine {
          Text(captureLine)
            .font(.system(size: 9.5, weight: .regular).monospacedDigit())
            .foregroundStyle(stats.isCaptureSourceRateMismatched ? .orange : Color.white.opacity(0.76))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, captureLine == nil ? 3.5 : 4.5)

    return Group {
      if captureLine == nil {
        pillContent
          .background(Color(red: 18 / 255, green: 20 / 255, blue: 24 / 255).opacity(0.78), in: Capsule())
      } else {
        pillContent
          .background(
            Color(red: 18 / 255, green: 20 / 255, blue: 24 / 255).opacity(0.78),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
          )
      }
    }
    .allowsHitTesting(false)
    .accessibilityIdentifier("audioDiagnosticsFloatingPill")
  }

  private func rightMoreCircleButton(diameter: CGFloat) -> some View {
    let isExpanded = activePopover == .controlCenter

    return Button {
      guard !suppressDockTap, !suppressNextLibraryTap else { return }
      HapticFeedback.shared.impact(.light)
      let next = SessionBottomBarLayout.nextPopover(current: activePopover, tapped: .controlCenter)
      if next == .controlCenter {
        controlCenterSubpage = .root
        if isDrawerPresented {
          onDismissDrawerSearchKeyboard()
        }
      }
      withAnimation(next == .none ? VeilMotion.dismiss : VeilMotion.panel) {
        activePopover = next
      }
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 17, weight: .bold))
        .foregroundStyle(isExpanded ? activeAccentColor : Color.white)
        .animation(VeilMotion.control, value: isExpanded)
        .frame(width: diameter, height: diameter)
        .background(dockCharcoalWash, in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.veilControl)
    .systemGlassCircle(interactive: true, tint: dockGlassTint)
    .accessibilityIdentifier(isDrawerPresented ? "landscapeDrawerMoreButton" : "bottomBarMoreButton")
  }
}

/// Real-time telemetry & connection diagnostics sheet retained for deep-link / settings inspection.
public struct SessionDiagnosticsSheet: View {
  @Environment(\.dismiss) private var dismiss
  public let session: PinnaceSessionClient
  public let videoDimensions: CGSize
  @Bindable public var settings: AppSettings
  @AppStorage(AudioJitterStats.liveOverlayDefaultsKey) private var showAudioDiagnosticsStrip = false
  @State private var pendingRestartService: ManagedServiceKind? = nil
  @State private var externalDisplayCoordinator = ExternalDisplayCoordinator.shared

  public var body: some View {
    ZStack(alignment: .bottom) {
      NavigationStack {
        TimelineView(.periodic(from: .now, by: 1.0)) { timeline in
        let _ = externalDisplayCoordinator.liveStatusRevision
        let snap = session.telemetry.snapshot()
        let audioStats = session.liveAudioJitterStats ?? session.audioJitterStatsProvider?()
        let extDiag = externalDisplayCoordinator.diagnosticsSnapshot(
          liveDecodeFPS: session.liveDecodeFPS,
          liveDisplayFPS: session.liveDisplayFPS,
          now: timeline.date
        )
        List {
          Section("连接") {
            let baseRoute = session.routeSource?.displayName
              ?? (session.pathKind != .unknown ? session.pathKind.displayName : "直连")
            let routeValue = session.isSameTailnetUser ? "\(baseRoute) · 同账号 Tailnet" : baseRoute
            LabeledContent("主机", value: session.hostInfo?.computerName ?? session.activeEndpoint?.host ?? "Mac")
            LabeledContent("当前线路", value: routeValue)
            LabeledContent("命中地址", value: session.resolvedWinningAddressDisplay)
            LabeledContent("传输", value: session.carrier?.displayName ?? "—")
            LabeledContent("RTT 延迟", value: session.rttMs > 0 ? "\(session.rttMs) ms" : "—")
            LabeledContent("控制权", value: controllerDescription)
          }

          Section("画面与性能") {
            LabeledContent("视频尺寸", value: videoDimensions.width > 0 ? "\(Int(videoDimensions.width)) × \(Int(videoDimensions.height))" : "—")
            LabeledContent("编解码", value: session.videoCodec == .hevc ? "HEVC (H.265)" : "H.264")
            LabeledContent("缩放适配", value: settings.videoScaleMode.title)
            LabeledContent("解码帧率", value: session.liveDecodeFPS > 0 ? String(format: "%.1f fps", session.liveDecodeFPS) : "—")
            LabeledContent("屏幕刷新", value: session.liveDisplayFPS > 0 ? String(format: "%.1f fps", session.liveDisplayFPS) : "—")
            LabeledContent("实时码率", value: session.liveBitrateKbps > 0 ? String(format: "%.0f kbps", session.liveBitrateKbps) : "—")
            LabeledContent("首帧 TTFF", value: session.ttffMs.map { "\($0) ms" } ?? "—")
            LabeledContent("本次接收视频流", value: Self.formatByteCount(snap.totalVideoBytes))
          }

          Section("外接显示器") {
            LabeledContent("UIScreen 数量", value: "\(extDiag.screenCount)")
            LabeledContent(
              "已连接 Scene 角色",
              value: extDiag.connectedSceneRoles.isEmpty ? "—" : extDiag.connectedSceneRoles.joined(separator: ", ")
            )
            LabeledContent("SceneDelegate 接管", value: extDiag.isSceneDelegateAttached ? "已接管" : "未接管")
            LabeledContent("iOS 27 场景配件", value: extDiag.sceneAccessoryStatusLabel)
            LabeledContent("外接屏分辨率", value: extDiag.externalResolutionLabel)
            LabeledContent("当前渲染目标", value: extDiag.renderTargetLabel)
            LabeledContent(
              "桌面模式",
              value: session.activeDesktopMode == .fullDesktop
                ? "完整 Mac 桌面"
                : (session.supportsFullDesktop ? "单应用窗口（支持全桌面）" : "单应用窗口")
            )
            LabeledContent(
              "外接窗口",
              value: "\(extDiag.externalWindowFrameLabel) · \(extDiag.isExternalWindowHidden ? "隐藏" : "可见")"
            )
            LabeledContent(
              "视频层挂载",
              value: "\(extDiag.isVideoMountedOnExternalHost ? "已挂载" : "未挂载") · \(extDiag.videoViewBoundsLabel)"
            )
            LabeledContent(
              "DisplayLayer",
              value: "\(extDiag.displayLayerStatusLabel) · flush=\(extDiag.displayLayerRequiresFlush ? "是" : "否")\(extDiag.displayLayerReadyForDisplay ? " · 就绪" : "")"
            )
            if let layerErr = extDiag.displayLayerErrorLabel {
              LabeledContent("DisplayLayer 错误", value: layerErr)
            }
            LabeledContent(
              "入队帧 / 帧率",
              value: "\(extDiag.enqueuedFrames) 帧 (外接 \(extDiag.externalSwapchainEnqueuedFrames)) · \(String(format: "%.1f", extDiag.liveDecodeFPS)) fps"
            )
            LabeledContent(
              "最近一帧",
              value: "\(extDiag.lastFrameResolutionLabel) · \(extDiag.lastFrameAgeLabel)"
            )
            LabeledContent("最近 resizeDisplay", value: extDiag.lastRequestedResizeLabel)
            if extDiag.isExternalDisplayConnected {
              Button {
                HapticFeedback.shared.impact(.light)
                externalDisplayCoordinator.refreshExternalDisplayOutput()
              } label: {
                Label("刷新外接显示器画面", systemImage: "arrow.clockwise")
              }
              .accessibilityIdentifier("diagRefreshExternalDisplayButton")
            }
          }

        Section("音频缓冲与抖动") {
          if let audioStats {
            LabeledContent("播放状态", value: audioStatusDescription(audioStats))
            LabeledContent(
              "编码与档位",
              value: audioStats.isFramedStream
                ? "\(audioStats.codecDisplayLabel) · \(audioStats.profileDisplayLabel) (gen \(audioStats.generation))"
                : "\(audioStats.codecDisplayLabel) · 兼容模式"
            )
            LabeledContent("传输模式", value: audioStats.deliveryModeDetailLabel)
            if let path = audioStats.capturePath, !path.isEmpty {
              LabeledContent("采集路径", value: path)
            }
            if let srcRate = audioStats.captureSourceRateDisplayLabel {
              LabeledContent("源采样率") {
                Text(audioStats.isCaptureSourceRateMismatched ? "\(srcRate)（非 48k）" : srcRate)
                  .foregroundStyle(audioStats.isCaptureSourceRateMismatched ? Color.orange : Color.secondary)
              }
            }
            if let muteLabel = audioStats.muteHostAudioDisplayLabel {
              LabeledContent("Mac 出声状态", value: muteLabel)
            }
            LabeledContent(
              "实测音频码率",
              value: audioStats.measuredBitrateKbps >= 1
                ? "\(Int(audioStats.measuredBitrateKbps.rounded())) kbps"
                : "0 kbps"
            )
            LabeledContent("硬件输出采样率") {
              let rateKhz = String(format: "%.1f kHz", audioStats.hardwareSampleRateHz / 1000.0)
              Text(audioStats.isHardwareSampleRateMismatched ? "\(rateKhz)（非 48k 重采样）" : rateKhz)
                .foregroundStyle(audioStats.isHardwareSampleRateMismatched ? Color.orange : Color.secondary)
            }
            LabeledContent(
              "端到端音频延迟",
              value: "\(Int(audioStats.endToEndLatencyMs.rounded())) ms · 输出 \(Self.formatMs1(audioStats.hardwareOutputLatencyMs)) ms"
            )
            LabeledContent(
              "音画同步偏移 (A/V Δ)",
              value: audioStats.avSyncOffsetMs.map { String(format: "%+.0f ms", $0) } ?? "—"
            )
            LabeledContent(
              "当前 / 目标水位",
              value: "\(Int(audioStats.bufferedMs.rounded())) / \(Int(audioStats.targetLevelMs.rounded())) ms"
            )
            LabeledContent(
              "过去 1 秒水位范围",
              value: "\(Int(audioStats.minBufferedMs.rounded())) – \(Int(audioStats.maxBufferedMs.rounded())) ms"
            )
            LabeledContent(
              "断粮次数 (累计 / 近10s)",
              value: "\(audioStats.underrunCount) / \(audioStats.recentUnderrunCount) 次"
            )
            LabeledContent(
              "应急重定位 (次数 / 丢帧)",
              value: "\(audioStats.overflowTrimCount) 次 · \(audioStats.overflowFramesDropped) 帧"
            )
            LabeledContent(
              "丢包补偿 PLC (累计 / 近10s)",
              value: "\(Int(audioStats.plcFramesMs.rounded())) / \(Int(audioStats.recentPlcFramesMs.rounded())) ms"
            )
            if audioStats.isFramedStream {
              LabeledContent(
                "真实序列丢包 / 乱序",
                value: "\(String(format: "%.1f", audioStats.sequenceLossPct))% · \(audioStats.outOfOrderPacketCount) 包"
              )
            } else {
              LabeledContent(
                "突发跨度 / 估算丢包",
                value: "\(Int(audioStats.burstSpanMs.rounded())) ms · \(String(format: "%.1f", audioStats.gapLossPct))%"
              )
            }
            LabeledContent(
              "到达间隔 (P50 / P95 / Max)",
              value: "\(Self.formatMs1(audioStats.arrivalIntervalP50Ms)) / \(Self.formatMs1(audioStats.arrivalIntervalP95Ms)) / \(Self.formatMs1(audioStats.arrivalIntervalMaxMs)) ms"
            )
            LabeledContent(
              "时钟漂移 / 微重采样",
              value: "\(Int(audioStats.estimatedDriftPpm.rounded())) ppm · \(String(format: "%.4fx", audioStats.resampleRatio))\(audioStats.isUnityPassthrough ? "（直通）" : "")"
            )
            LabeledContent(
              "宿主静音重置 / 渲染块",
              value: "\(audioStats.hostSilenceMarkerCount) 次 · \(audioStats.renderQuantumFrames) 帧"
            )
          } else {
            LabeledContent("播放状态", value: session.audioMuted ? "已静音" : "尚未启动")
            if let cfg = session.activeAudioConfig {
              if let mode = cfg.deliveryMode {
                LabeledContent("传输模式", value: mode.displayTitle)
              }
              if let path = cfg.capturePath, !path.isEmpty {
                LabeledContent("采集路径", value: path)
              }
              if let rate = cfg.captureSourceRate, rate > 0 {
                LabeledContent("源采样率", value: String(format: "%.1f kHz", Double(rate) / 1000.0))
              }
              if let muteHost = cfg.muteHostAudio {
                LabeledContent("Mac 出声状态", value: muteHost ? "Mac 静音" : "Mac 同响")
              }
            }
          }

          Toggle("悬浮音频诊断条", isOn: $showAudioDiagnosticsStrip)
        }

        TailscaleDiagnosticsSectionView(session: session)

        if session.supportsProcessRecovery {
          let isActionable = session.isActiveStreamingSession
            && session.controller == .you
            && session.restartingManagedService == nil

          Section {
            Button {
              HapticFeedback.shared.impact(.light)
              pendingRestartService = .pinnaceHostSelf
            } label: {
              HStack(spacing: 10) {
                Label("重启 Mac 宿主", systemImage: "arrow.clockwise.circle")
                  .foregroundStyle(.primary)
                Spacer()
                if session.restartingManagedService == .pinnaceHostSelf {
                  ProgressView()
                    .controlSize(.small)
                }
              }
            }
            .disabled(!isActionable)
            .accessibilityIdentifier("diagRestartHostButton")
          } header: {
            Text("恢复控制")
          } footer: {
            Text(
              session.controller == .you
                ? "仅支持安全重启 Mac 宿主。重启宿主期间会话将短暂中断并自动重连。"
                : "当前为观察模式，接管控制权后可使用恢复控制。"
            )
          }
        }
        }
      }
      .navigationTitle("调试信息")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button {
            dismiss()
          } label: {
            Image(systemName: "checkmark")
          }
          .accessibilityLabel("完成")
        }
      }
      .veilLiquidGlassSheetCanvas()
      }

      if let target = pendingRestartService {
        VeilBottomCardModalOverlay(
          isDark: true,
          isInsideSheet: true,
          accessibilityIdentifier: "restartServiceConfirmBottomCard",
          onDismissBackdrop: {
            withAnimation(VeilMotion.emphasis) {
              pendingRestartService = nil
            }
          }
        ) { isCompactLandscapeCard in
          VeilActionBottomCardContent(
            symbolName: "arrow.clockwise",
            symbolTint: VeilSurface.errorRed,
            title: "确认重启 Mac 宿主？",
            message: "Mac 端 VeilHost 将安全重启并重新拉起，画面会短暂中断并自动恢复。",
            actions: [
              VeilBottomCardAction(
                title: "确认重启",
                role: .destructive,
                accessibilityIdentifier: "confirmRestartServiceButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  pendingRestartService = nil
                }
                if session.restartManagedService(target), target == .pinnaceHostSelf {
                  dismiss()
                }
              },
              VeilBottomCardAction(
                title: "取消",
                role: .cancel,
                accessibilityIdentifier: "cancelRestartServiceButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  pendingRestartService = nil
                }
              },
            ],
            isDark: true,
            isCompactLandscape: isCompactLandscapeCard
          )
        }
        .zIndex(10)
      }
    }
    .animation(VeilMotion.emphasis, value: pendingRestartService != nil)
    .preferredColorScheme(.dark)
  }

  private func audioStatusDescription(_ stats: AudioJitterStats) -> String {
    if session.audioMuted { return "已静音" }
    if !stats.isAudioActivelyPlaying { return "空闲静音" }
    if stats.isConcealing { return "PLC 丢包补偿中" }
    if stats.isPrebuffering { return "预缓冲中" }
    return "正常播放"
  }

  private static func formatMs1(_ value: Double) -> String {
    String(format: "%.1f", value)
  }

  private var controllerDescription: String {
    switch session.controller {
    case .you: "本机"
    case .other(let name): name
    case .nobody: "无人"
    }
  }

  private static func formatByteCount(_ bytes: Int) -> String {
    guard bytes > 0 else { return "0 KB" }
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: Int64(bytes))
  }
}
