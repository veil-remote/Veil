import PinnaceProtocol
import SwiftUI
import UIKit

/// Pure navigation state machine for hierarchical macOS menu bar index-path resolution.
public struct MenuBarNavigationState: Equatable, Sendable {
  public private(set) var selectedTopIndex: Int?
  public private(set) var submenuPath: [Int] = []

  public init(selectedTopIndex: Int? = nil, submenuPath: [Int] = []) {
    self.selectedTopIndex = selectedTopIndex
    self.submenuPath = submenuPath
  }

  public var isAtRoot: Bool {
    selectedTopIndex == nil
  }

  public var depth: Int {
    selectedTopIndex == nil ? 0 : (1 + submenuPath.count)
  }

  public mutating func pushTopMenu(index: Int) {
    selectedTopIndex = index
    submenuPath = []
  }

  public mutating func pushSubmenu(index: Int) {
    guard selectedTopIndex != nil else { return }
    submenuPath.append(index)
  }

  public mutating func pop() {
    if !submenuPath.isEmpty {
      submenuPath.removeLast()
    } else {
      selectedTopIndex = nil
    }
  }

  public mutating func reset() {
    selectedTopIndex = nil
    submenuPath = []
  }

  public func currentItems(fetchedMenus: [Int: [MenuItem]]) -> [MenuItem]? {
    guard let topIndex = selectedTopIndex, var items = fetchedMenus[topIndex] else {
      return nil
    }
    for subIdx in submenuPath {
      guard items.indices.contains(subIdx), let nested = items[subIdx].submenu else {
        return []
      }
      items = nested
    }
    return items
  }

  public func fullPressPath(itemIndex: Int) -> [Int]? {
    guard let topIndex = selectedTopIndex else { return nil }
    return [topIndex] + submenuPath + [itemIndex]
  }

  public func breadcrumbTitle(titles: [String], fetchedMenus: [Int: [MenuItem]]) -> String {
    guard let topIndex = selectedTopIndex, titles.indices.contains(topIndex) else {
      return "菜单栏"
    }
    var currentTitle = titles[topIndex]
    guard !submenuPath.isEmpty, var items = fetchedMenus[topIndex] else {
      return currentTitle
    }
    for subIdx in submenuPath {
      guard items.indices.contains(subIdx) else { break }
      currentTitle = items[subIdx].title
      guard let nested = items[subIdx].submenu else { break }
      items = nested
    }
    return currentTitle
  }
}

/// Pure recursive navigation state machine for macOS Dock tile context menus (`fetchDockMenu` / `pressDockMenuItem`),
/// supporting arbitrary submenu depth (`>= 2` levels) while preserving exact separator-aware `[Int]` index paths.
public struct DockMenuNavigationState: Equatable, Sendable {
  public private(set) var submenuPath: [Int] = []

  public init(submenuPath: [Int] = []) {
    self.submenuPath = submenuPath
  }

  public var isAtRoot: Bool {
    submenuPath.isEmpty
  }

  public var depth: Int {
    submenuPath.count
  }

  public mutating func pushSubmenu(index: Int) {
    submenuPath.append(index)
  }

  public mutating func pop() {
    if !submenuPath.isEmpty {
      submenuPath.removeLast()
    }
  }

  public mutating func reset() {
    submenuPath.removeAll()
  }

  public func currentItems(in rootItems: [MenuItem]) -> [MenuItem] {
    var items = rootItems
    for subIdx in submenuPath {
      guard items.indices.contains(subIdx), let nested = items[subIdx].submenu else {
        return []
      }
      items = nested
    }
    return items
  }

  public func currentHeaderTitle(appName: String, in rootItems: [MenuItem]) -> String {
    guard !submenuPath.isEmpty else { return appName }
    var items = rootItems
    var title = appName
    for subIdx in submenuPath {
      guard items.indices.contains(subIdx) else { break }
      title = items[subIdx].title
      guard let nested = items[subIdx].submenu else { break }
      items = nested
    }
    return title
  }

  public func fullPressPath(itemIndex: Int) -> [Int] {
    submenuPath + [itemIndex]
  }

  public func itemAccessibilityIdentifier(itemIndex: Int) -> String {
    let pathSegment = fullPressPath(itemIndex: itemIndex).map(String.init).joined(separator: "_")
    return "dockMenuItem_\(pathSegment)"
  }

  /// Computes maximum recursive `[MenuItem]` tree depth (`1` = root items only, `2` = 1 submenu level, `3+` = multi-level submenus).
  public static func maxTreeDepth(of items: [MenuItem]) -> Int {
    guard !items.isEmpty else { return 0 }
    var deepest = 1
    for item in items {
      if let nested = item.submenu, !nested.isEmpty {
        deepest = max(deepest, 1 + maxTreeDepth(of: nested))
      }
    }
    return deepest
  }

  /// Splits `[MenuItem]` into `.displayInline` separator-delimited groups while preserving each item's original protocol index.
  public static func inlineGroups(from items: [MenuItem]) -> [[(index: Int, item: MenuItem)]] {
    var groups: [[(index: Int, item: MenuItem)]] = []
    var current: [(index: Int, item: MenuItem)] = []
    for (idx, item) in items.enumerated() {
      if item.isSeparator {
        if !current.isEmpty {
          groups.append(current)
          current = []
        }
      } else {
        current.append((index: idx, item: item))
      }
    }
    if !current.isEmpty {
      groups.append(current)
    }
    return groups
  }
}

// MARK: - Compact Anchored Menu Bar Popover Layout & View

/// Pure geometry and content-driven width calculations for the compact glass menu bar popover anchored to `^`.
public enum MenuBarPopoverLayout {
  public static let horizontalMargin: CGFloat = 14
  public static let bottomSpacingToCapsule: CGFloat = 8
  public static let rowHeight: CGFloat = 44
  public static let cornerRadius: CGFloat = 20
  public static let minRootWidth: CGFloat = 198
  public static let maxRootCap: CGFloat = 214

  /// Maximum popover height is strictly 55% of screen height.
  public static func maxHeight(screenHeight: CGFloat) -> CGFloat {
    max(180, floor(screenHeight * 0.55))
  }

  /// Whether iPad wide-screen two-column layout (`root column 214pt + submenu column`) is active.
  public static func usesTwoColumns(
    isRegularWidth: Bool,
    screenWidth: CGFloat,
    isAtRoot: Bool
  ) -> Bool {
    isRegularWidth && screenWidth >= 600 && !isAtRoot
  }

  /// Measures the compact root column width (`<= min(214, screenWidth - 28)`), keeping short macOS titles around ~198–214pt.
  public static func rootColumnWidth(titles: [String], screenWidth: CGFloat) -> CGFloat {
    let available = max(160, screenWidth - horizontalMargin * 2)
    let cap = min(maxRootCap, available)
    guard !titles.isEmpty else { return cap }

    let font = UIFont.systemFont(ofSize: 17, weight: .regular)
    var widestRow: CGFloat = 0
    for (idx, title) in titles.enumerated() {
      let textW = ceil((title as NSString).size(withAttributes: [.font: font]).width)
      let iconW: CGFloat = (idx == 0 && title == "Apple") ? 28 : 0
      // 14pt leading + optional icon + title + 22pt gap + 14pt chevron + 14pt trailing
      let rowW = 14 + iconW + textW + 22 + 14 + 14
      widestRow = max(widestRow, rowW)
    }

    let floorW = min(minRootWidth, cap)
    return min(max(widestRow, floorW), cap)
  }

  /// Measures the submenu column width from the header and visible `[MenuItem]` rows (including shortcut glyphs),
  /// bounded by `screenWidth - 28` (and `340pt` per column on wide displays so it stays compact).
  public static func submenuColumnWidth(
    headerTitle: String,
    isAppleHeader: Bool,
    items: [MenuItem]?,
    screenWidth: CGFloat
  ) -> CGFloat {
    let available = max(160, screenWidth - horizontalMargin * 2)
    let singleColumnCap = min(340, available)
    let floorW = min(maxRootCap, singleColumnCap)

    let headerFont = UIFont.systemFont(ofSize: 17, weight: .semibold)
    let headerTextW = ceil((headerTitle as NSString).size(withAttributes: [.font: headerFont]).width)
    let headerIconW: CGFloat = isAppleHeader ? 26 : 0
    // 14pt leading + 18pt back chevron + optional icon + header title + 20pt trailing
    var widest: CGFloat = 14 + 18 + headerIconW + headerTextW + 24

    guard let items, !items.isEmpty else {
      let loadingText = "正在读取「\(headerTitle)」…"
      let loadingFont = UIFont.systemFont(ofSize: 15, weight: .regular)
      let loadingW = ceil((loadingText as NSString).size(withAttributes: [.font: loadingFont]).width) + 58
      return min(max(max(widest, loadingW), floorW), singleColumnCap)
    }

    let hasAnyMark = items.contains { !($0.mark?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    let markW: CGFloat = hasAnyMark ? 24 : 0
    let titleFont = UIFont.systemFont(ofSize: 17, weight: .regular)
    let shortcutFont = UIFont.systemFont(ofSize: 15, weight: .regular)

    for item in items where !item.isSeparator {
      let titleW = ceil((item.title as NSString).size(withAttributes: [.font: titleFont]).width)
      let accessoryW: CGFloat
      if item.submenu != nil {
        accessoryW = 22
      } else if let shortcut = item.shortcut?.trimmingCharacters(in: .whitespacesAndNewlines), !shortcut.isEmpty {
        accessoryW = ceil((shortcut as NSString).size(withAttributes: [.font: shortcutFont]).width) + 18
      } else {
        accessoryW = 0
      }
      // 14pt leading + mark + title + gap + accessory + 14pt trailing
      let rowW = 14 + markW + titleW + (accessoryW > 0 ? 16 : 0) + accessoryW + 14
      widest = max(widest, rowW)
    }

    return min(max(widest, floorW), singleColumnCap)
  }

  /// Total popover width for the current navigation state (single column on iPhone/root, two columns on iPad submenu).
  public static func totalPopoverWidth(
    isRegularWidth: Bool,
    screenWidth: CGFloat,
    navState: MenuBarNavigationState,
    titles: [String],
    fetchedMenus: [Int: [MenuItem]]
  ) -> CGFloat {
    let available = max(160, screenWidth - horizontalMargin * 2)
    let rootW = rootColumnWidth(titles: titles, screenWidth: screenWidth)
    guard !navState.isAtRoot else {
      return min(rootW, available)
    }

    let headerTitle = navState.breadcrumbTitle(titles: titles, fetchedMenus: fetchedMenus)
    let isAppleHeader = navState.depth == 1
      && navState.selectedTopIndex.map { titles.indices.contains($0) && titles[$0] == "Apple" } == true
    let items = navState.currentItems(fetchedMenus: fetchedMenus)
    let subW = submenuColumnWidth(
      headerTitle: headerTitle,
      isAppleHeader: isAppleHeader,
      items: items,
      screenWidth: screenWidth
    )

    if usesTwoColumns(isRegularWidth: isRegularWidth, screenWidth: screenWidth, isAtRoot: false) {
      let twoColRoot = min(maxRootCap, available)
      return min(twoColRoot + 1 + subW, available)
    }
    return min(subW, available)
  }

  /// Computes leading offset inside the `screenWidth - 28` inner dock container so the popover's right edge
  /// pins to `anchorTrailingX` (`^` button right edge) while clamping the left screen boundary to `>= 14pt`.
  public static func clampedLeadingOffset(
    popoverWidth: CGFloat,
    anchorTrailingX: CGFloat,
    containerInnerWidth: CGFloat
  ) -> CGFloat {
    let safeContainer = max(popoverWidth, containerInnerWidth)
    let idealLeading = anchorTrailingX - popoverWidth
    return min(max(0, idealLeading), max(0, safeContainer - popoverWidth))
  }
}

/// Compact anchored Liquid Glass popover presenting macOS menu bar items (`fetchMenuBar` / `fetchMenu` / `pressMenuItem`)
/// right-aligned to the bottom `^` button inside the shared `GlassEffectContainer`.
public struct NativeMenuBarPopoverView: View {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  public let session: PinnaceSessionClient
  @Binding public var navState: MenuBarNavigationState
  public let screenWidth: CGFloat
  public let maxHeight: CGFloat
  public let onDismiss: () -> Void

  @State private var dismissDragOffsetY: CGFloat = 0
  @State private var isDismissDragging = false

  public init(
    session: PinnaceSessionClient,
    navState: Binding<MenuBarNavigationState>,
    screenWidth: CGFloat,
    maxHeight: CGFloat,
    onDismiss: @escaping () -> Void
  ) {
    self.session = session
    self._navState = navState
    self.screenWidth = screenWidth
    self.maxHeight = maxHeight
    self.onDismiss = onDismiss
  }

  public var body: some View {
    let titles = session.menuBar?.titles ?? []
    let isRegular = horizontalSizeClass == .regular
    let twoColumns = MenuBarPopoverLayout.usesTwoColumns(
      isRegularWidth: isRegular,
      screenWidth: screenWidth,
      isAtRoot: navState.isAtRoot
    )
    let totalWidth = MenuBarPopoverLayout.totalPopoverWidth(
      isRegularWidth: isRegular,
      screenWidth: screenWidth,
      navState: navState,
      titles: titles,
      fetchedMenus: session.fetchedMenus
    )

    Group {
      if !session.supportsMenuBar {
        unsupportedHostView
      } else if twoColumns {
        let leftWidth = min(MenuBarPopoverLayout.maxRootCap, max(160, totalWidth * 0.45))
        let rightWidth = max(160, totalWidth - leftWidth - 1)
        HStack(alignment: .top, spacing: 0) {
          rootMenuList(titles: titles, highlightSelection: true)
            .frame(width: leftWidth)

          Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.5)

          submenuColumnView(titles: titles, showBackForRootLevel: false)
            .frame(width: rightWidth)
        }
      } else if navState.isAtRoot {
        rootMenuList(titles: titles, highlightSelection: false)
      } else {
        submenuColumnView(titles: titles, showBackForRootLevel: true)
      }
    }
    .frame(width: totalWidth, alignment: .leading)
    .clipShape(RoundedRectangle(cornerRadius: MenuBarPopoverLayout.cornerRadius, style: .continuous))
    .systemGlassPanel(cornerRadius: MenuBarPopoverLayout.cornerRadius)
    .offset(y: dismissDragOffsetY)
    .accessibilityIdentifier("nativeMenuBarPopover")
    .onAppear {
      HapticFeedback.shared.prepare()
      if session.supportsMenuBar, session.menuBar == nil {
        session.fetchMenuBarIfSupported()
      }
    }
  }

  private var unsupportedHostView: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("当前宿主不支持菜单栏", systemImage: "menubar.rectangle")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.primary)
      Text("Mac 宿主未声明菜单栏能力。")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
    }
    .padding(14)
    .gesture(downwardDismissGesture)
  }

  @ViewBuilder
  private func rootMenuList(titles: [String], highlightSelection: Bool) -> some View {
    if let err = session.menuError, titles.isEmpty {
      menuErrorView(err) {
        session.fetchMenuBarIfSupported()
      }
      .gesture(downwardDismissGesture)
    } else if titles.isEmpty {
      HStack(spacing: 10) {
        ProgressView()
          .controlSize(.small)
        Text("正在获取菜单栏…")
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 14)
      .frame(minHeight: 52)
      .gesture(downwardDismissGesture)
    } else {
      ViewThatFits(in: .vertical) {
        rootRowsStack(titles: titles, highlightSelection: highlightSelection)
          .fixedSize(horizontal: false, vertical: true)
          .gesture(downwardDismissGesture)

        ScrollView(showsIndicators: true) {
          rootRowsStack(titles: titles, highlightSelection: highlightSelection)
        }
        .frame(height: maxHeight)
      }
      .frame(maxHeight: maxHeight)
    }
  }

  private func rootRowsStack(titles: [String], highlightSelection: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(titles.enumerated()), id: \.offset) { idx, title in
        let isSelected = highlightSelection && navState.selectedTopIndex == idx
        Button {
          HapticFeedback.shared.impact(.light)
          session.fetchMenu(index: idx)
          withAnimation(VeilMotion.panel) {
            navState.pushTopMenu(index: idx)
          }
        } label: {
          HStack(spacing: 10) {
            if idx == 0 && title == "Apple" {
              Image(systemName: "apple.logo")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 18, alignment: .center)
            }

            Text(title)
              .font(.system(size: 17, weight: .regular))
              .foregroundStyle(.primary)
              .lineLimit(1)

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.secondary)
          }
          .padding(.horizontal, 14)
          .frame(height: MenuBarPopoverLayout.rowHeight)
          .background {
            if isSelected {
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.14))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.veilRow)
        .accessibilityIdentifier("menuBarTopItem_\(idx)")

        if idx == 0, titles.count > 1 {
          Divider()
            .overlay(Color.white.opacity(0.16))
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
        }
      }
    }
    .padding(.vertical, 6)
  }

  @ViewBuilder
  private func submenuColumnView(titles: [String], showBackForRootLevel: Bool) -> some View {
    let headerTitle = navState.breadcrumbTitle(titles: titles, fetchedMenus: session.fetchedMenus)
    let isAppleHeader = navState.depth == 1
      && navState.selectedTopIndex.map { titles.indices.contains($0) && titles[$0] == "Apple" } == true
    let topIndex = navState.selectedTopIndex ?? 0
    let items = navState.currentItems(fetchedMenus: session.fetchedMenus)
    let isLoading = session.loadingMenuIndices.contains(topIndex) && items == nil
    let canGoBack = showBackForRootLevel || navState.depth > 1

    VStack(alignment: .leading, spacing: 0) {
      if canGoBack {
        Button {
          HapticFeedback.shared.impact(.light)
          withAnimation(VeilMotion.panel) {
            navState.pop()
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.left")
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(.secondary)

            if isAppleHeader {
              Image(systemName: "apple.logo")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
            }

            Text(headerTitle)
              .font(.system(size: 17, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)

            Spacer(minLength: 8)
          }
          .padding(.horizontal, 14)
          .frame(height: MenuBarPopoverLayout.rowHeight)
          .contentShape(Rectangle())
        }
        .buttonStyle(.veilRow)
        .gesture(downwardDismissGesture)
        .accessibilityIdentifier("menuBarBackButton")

        Divider()
          .overlay(Color.white.opacity(0.16))
      }

      let remainingHeight = max(120, maxHeight - (canGoBack ? (MenuBarPopoverLayout.rowHeight + 1) : 0))

      if let err = session.menuError, items == nil {
        menuErrorView(err) {
          session.fetchMenu(index: topIndex)
        }
        .gesture(downwardDismissGesture)
      } else if isLoading || items == nil {
        HStack(spacing: 10) {
          ProgressView()
            .controlSize(.small)
          Text("正在读取「\(headerTitle)」…")
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .gesture(downwardDismissGesture)
      } else if let items, items.isEmpty {
        Text("此菜单暂无可用项")
          .font(.system(size: 15))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 14)
          .frame(minHeight: 48)
          .gesture(downwardDismissGesture)
      } else if let items {
        let hasAnyMark = items.contains { !($0.mark?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
        ViewThatFits(in: .vertical) {
          submenuRowsStack(items: items, hasAnyMark: hasAnyMark)
            .fixedSize(horizontal: false, vertical: true)
            .gesture(downwardDismissGesture)

          ScrollView(showsIndicators: true) {
            submenuRowsStack(items: items, hasAnyMark: hasAnyMark)
          }
          .frame(height: remainingHeight)
        }
        .frame(maxHeight: remainingHeight)
      }
    }
  }

  private func submenuRowsStack(items: [MenuItem], hasAnyMark: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.offset) { itemIdx, item in
        if item.isSeparator {
          Divider()
            .overlay(Color.white.opacity(0.16))
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
        } else {
          menuItemRow(item: item, itemIdx: itemIdx, reserveMarkColumn: hasAnyMark)
        }
      }
    }
    .padding(.vertical, 6)
  }

  private func menuItemRow(item: MenuItem, itemIdx: Int, reserveMarkColumn: Bool) -> some View {
    let hasSubmenu = item.submenu != nil
    let canDrill = hasSubmenu && !(item.submenu?.isEmpty ?? true)
    let isInteractive = item.isEnabled && (!hasSubmenu || canDrill)
    let trimmedMark = item.mark?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    return Button {
      HapticFeedback.shared.impact(.light)
      if canDrill {
        withAnimation(VeilMotion.panel) {
          navState.pushSubmenu(index: itemIdx)
        }
      } else if !hasSubmenu, item.isEnabled, let path = navState.fullPressPath(itemIndex: itemIdx) {
        session.pressMenuItem(path: path)
        onDismiss()
      }
    } label: {
      HStack(spacing: 8) {
        if reserveMarkColumn {
          Group {
            if trimmedMark == "✓" || trimmedMark == "✔" {
              Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .semibold))
            } else if !trimmedMark.isEmpty {
              Text(trimmedMark)
                .font(.system(size: 14, weight: .semibold))
            } else {
              Color.clear
            }
          }
          .foregroundStyle(item.isEnabled ? Color.primary : Color.white.opacity(0.32))
          .frame(width: 16, alignment: .center)
        }

        Text(item.title)
          .font(.system(size: 17, weight: .regular))
          .foregroundStyle(item.isEnabled ? Color.primary : Color.white.opacity(0.35))
          .lineLimit(1)
          .truncationMode(.tail)

        Spacer(minLength: 12)

        if hasSubmenu {
          Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(item.isEnabled ? Color.secondary : Color.white.opacity(0.24))
        } else if let shortcut = item.shortcut, !shortcut.isEmpty {
          Text(shortcut)
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(item.isEnabled ? Color.secondary : Color.white.opacity(0.28))
            .fixedSize(horizontal: true, vertical: false)
        }
      }
      .padding(.horizontal, 14)
      .frame(height: MenuBarPopoverLayout.rowHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.veilRow)
    .disabled(!isInteractive)
    .accessibilityIdentifier("menuBarItem_\(itemIdx)")
  }

  private func menuErrorView(_ message: String, onRetry: @escaping () -> Void) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(message)
        .font(.system(size: 14))
        .foregroundStyle(.orange)
      Button("重试", action: onRetry)
        .font(.system(size: 14, weight: .semibold))
        .buttonStyle(.bordered)
    }
    .padding(14)
  }

  private var downwardDismissGesture: some Gesture {
    DragGesture(minimumDistance: 12)
      .onChanged { value in
        let t = value.translation
        if !isDismissDragging {
          guard abs(t.height) > abs(t.width) * 1.15 else { return }
          isDismissDragging = true
          HapticFeedback.shared.prepare()
        }
        dismissDragOffsetY = t.height >= 0
          ? t.height
          : DrawerAxis.rubberBand(offset: t.height, dimension: 48)
      }
      .onEnded { value in
        defer { isDismissDragging = false }
        guard isDismissDragging else {
          withAnimation(VeilMotion.control) {
            dismissDragOffsetY = 0
          }
          return
        }
        let projectedY = DrawerAxis.projectedOffset(
          current: dismissDragOffsetY,
          velocity: value.velocity.height
        )
        if projectedY > 56 || dismissDragOffsetY > 44 {
          HapticFeedback.shared.impact(.light)
          onDismiss()
        } else {
          withAnimation(VeilMotion.control) {
            dismissDragOffsetY = 0
          }
        }
      }
  }
}

// MARK: - Anchored Native Dock Menu Popover View (M5-10)

/// Anchored Liquid Glass Dock context menu sharing `NativeMenuBarPopoverView`'s exact `20pt` corner radius,
/// `44pt` row height, `17pt` typography, `.displayInline` separator grouping, disabled-item dimming,
/// and multi-level in-place submenu navigation (`‹` back header).
public struct NativeDockMenuPopoverView: View {
  public let appName: String
  public let rootItems: [MenuItem]
  @Binding public var navState: DockMenuNavigationState
  public let containerWidth: CGFloat
  public let maxHeight: CGFloat
  public let onSelectItem: ([Int]) -> Void
  public let onDismiss: () -> Void

  public init(
    appName: String,
    rootItems: [MenuItem],
    navState: Binding<DockMenuNavigationState>,
    containerWidth: CGFloat,
    maxHeight: CGFloat,
    onSelectItem: @escaping ([Int]) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.appName = appName
    self.rootItems = rootItems
    self._navState = navState
    self.containerWidth = containerWidth
    self.maxHeight = maxHeight
    self.onSelectItem = onSelectItem
    self.onDismiss = onDismiss
  }

  public var body: some View {
    let items = navState.currentItems(in: rootItems)
    let headerTitle = navState.currentHeaderTitle(appName: appName, in: rootItems)
    let canGoBack = !navState.isAtRoot
    let columnWidth = MenuBarPopoverLayout.submenuColumnWidth(
      headerTitle: headerTitle,
      isAppleHeader: false,
      items: items,
      screenWidth: containerWidth
    )
    let remainingHeight = max(120, maxHeight - (canGoBack ? (MenuBarPopoverLayout.rowHeight + 1) : 0))
    let hasAnyMark = items.contains { !($0.mark?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    let groups = DockMenuNavigationState.inlineGroups(from: items)

    VStack(alignment: .leading, spacing: 0) {
      if canGoBack {
        Button {
          HapticFeedback.shared.impact(.light)
          withAnimation(VeilMotion.panel) {
            navState.pop()
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.left")
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(.secondary)

            Text(headerTitle)
              .font(.system(size: 17, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)

            Spacer(minLength: 8)
          }
          .padding(.horizontal, 14)
          .frame(height: MenuBarPopoverLayout.rowHeight)
          .contentShape(Rectangle())
        }
        .buttonStyle(.veilRow)
        .accessibilityIdentifier("dockMenuBackButton")

        Divider()
          .overlay(Color.white.opacity(0.16))
      }

      ViewThatFits(in: .vertical) {
        dockMenuGroupsStack(groups: groups, hasAnyMark: hasAnyMark)
          .fixedSize(horizontal: false, vertical: true)

        ScrollView(showsIndicators: true) {
          dockMenuGroupsStack(groups: groups, hasAnyMark: hasAnyMark)
        }
        .frame(maxHeight: remainingHeight)
      }
    }
    .frame(width: columnWidth, alignment: .leading)
    .clipShape(RoundedRectangle(cornerRadius: MenuBarPopoverLayout.cornerRadius, style: .continuous))
    .systemGlassPanel(cornerRadius: MenuBarPopoverLayout.cornerRadius, tint: Color.black.opacity(0.42))
    .accessibilityIdentifier("nativeDockMenuPopover")
  }

  private func dockMenuGroupsStack(
    groups: [[(index: Int, item: MenuItem)]],
    hasAnyMark: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(groups.enumerated()), id: \.offset) { groupIdx, group in
        ForEach(group, id: \.index) { entry in
          dockMenuItemRow(item: entry.item, itemIdx: entry.index, reserveMarkColumn: hasAnyMark)
        }

        if groupIdx < groups.count - 1 {
          Divider()
            .overlay(Color.white.opacity(0.16))
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
        }
      }
    }
    .padding(.vertical, 6)
  }

  private func dockMenuItemRow(item: MenuItem, itemIdx: Int, reserveMarkColumn: Bool) -> some View {
    let hasSubmenu = item.submenu != nil
    let canDrill = hasSubmenu && !(item.submenu?.isEmpty ?? true)
    let isInteractive = item.isEnabled && (!hasSubmenu || canDrill)
    let trimmedMark = item.mark?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    return Button {
      if canDrill {
        HapticFeedback.shared.impact(.light)
        withAnimation(VeilMotion.panel) {
          navState.pushSubmenu(index: itemIdx)
        }
      } else if !hasSubmenu, item.isEnabled {
        HapticFeedback.shared.impact(.light)
        let fullPath = navState.fullPressPath(itemIndex: itemIdx)
        onSelectItem(fullPath)
      }
    } label: {
      HStack(spacing: 8) {
        if reserveMarkColumn {
          Group {
            if trimmedMark == "✓" || trimmedMark == "✔" {
              Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .semibold))
            } else if !trimmedMark.isEmpty {
              Text(trimmedMark)
                .font(.system(size: 14, weight: .semibold))
            } else {
              Color.clear
            }
          }
          .foregroundStyle(item.isEnabled ? Color.primary : Color.white.opacity(0.32))
          .frame(width: 16, alignment: .center)
        }

        Text(item.title)
          .font(.system(size: 17, weight: .regular))
          .foregroundStyle(item.isEnabled ? Color.primary : Color.white.opacity(0.35))
          .lineLimit(1)
          .truncationMode(.tail)

        Spacer(minLength: 12)

        if hasSubmenu {
          Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(item.isEnabled ? Color.secondary : Color.white.opacity(0.24))
        } else if let shortcut = item.shortcut, !shortcut.isEmpty {
          Text(shortcut)
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(item.isEnabled ? Color.secondary : Color.white.opacity(0.28))
            .fixedSize(horizontal: true, vertical: false)
        }
      }
      .padding(.horizontal, 14)
      .frame(height: MenuBarPopoverLayout.rowHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.veilRow)
    .disabled(!isInteractive)
    .accessibilityIdentifier(navState.itemAccessibilityIdentifier(itemIndex: itemIdx))
  }
}

// MARK: - macOS Key Equivalent Parser for Right-Aligned UIKeyCommand Display

public enum MacShortcutParser {
  public struct ParsedShortcut: Equatable, Sendable {
    public let input: String
    public let modifiers: UIKeyModifierFlags

    public init(input: String, modifiers: UIKeyModifierFlags) {
      self.input = input
      self.modifiers = modifiers
    }
  }

  /// Parses macOS menu shortcut glyphs (e.g. `"⌘N"`, `"⇧⌘N"`, `"⌥⌘S"`, `"⌃⌘F"`) into UIKit `UIKeyCommand` components.
  public static func parse(_ raw: String?) -> ParsedShortcut? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }

    var modifiers: UIKeyModifierFlags = []
    var remaining = ""

    for ch in trimmed {
      switch ch {
      case "⌃":
        modifiers.insert(.control)
      case "⌥":
        modifiers.insert(.alternate)
      case "⇧":
        modifiers.insert(.shift)
      case "⌘":
        modifiers.insert(.command)
      case "🌐":
        continue
      default:
        remaining.append(ch)
      }
    }

    let keyToken = remaining.trimmingCharacters(in: .whitespaces)
    guard !keyToken.isEmpty else { return nil }

    let mappedInput: String? = switch keyToken {
    case "⌫", "⌦": "\u{8}"
    case "⎋", "Esc": UIKeyCommand.inputEscape
    case "↑": UIKeyCommand.inputUpArrow
    case "↓": UIKeyCommand.inputDownArrow
    case "←": UIKeyCommand.inputLeftArrow
    case "→": UIKeyCommand.inputRightArrow
    case "⇥", "Tab": "\t"
    case "↩", "⌅", "Return": "\r"
    case "␣", "Space": " "
    default:
      keyToken.count == 1 ? keyToken.uppercased() : nil
    }

    guard let input = mappedInput, !input.isEmpty else {
      return nil
    }
    return ParsedShortcut(input: input, modifiers: modifiers)
  }
}

// MARK: - Cancellation-Safe UIDeferredMenuElement Presentation Scope (M5-12)

/// Tracks a single live `UIContextMenuInteraction` presentation generation so closing a menu mid-flight
/// immediately cancels in-flight async fetches and prevents stale `UIDeferredMenuElement` completion callbacks
/// from triggering UIKit `setNeedsUpdate` after menu teardown.
@MainActor
public final class DeferredMenuPresentationScope {
  public private(set) var activeGeneration: UInt64 = 0
  public private(set) var isPresenting: Bool = false
  public private(set) var suppressedLateCompletionCount: Int = 0
  private var inFlightTasks: [UUID: Task<Void, Never>] = [:]

  public init() {}

  @discardableResult
  public func beginPresentation() -> UInt64 {
    cancelTasksOnly()
    activeGeneration &+= 1
    isPresenting = true
    return activeGeneration
  }

  public func endPresentation() {
    isPresenting = false
    activeGeneration &+= 1
    cancelTasksOnly()
  }

  public func isGenerationActive(_ generation: UInt64) -> Bool {
    isPresenting && activeGeneration == generation
  }

  public func registerTask(_ task: Task<Void, Never>) {
    let id = UUID()
    inFlightTasks[id] = task
  }

  public func makeGate(
    generation: UInt64? = nil,
    rawCompletion: @escaping ([UIMenuElement]) -> Void
  ) -> DeferredMenuCompletionGate {
    let resolvedGeneration: UInt64
    if let generation {
      resolvedGeneration = generation
    } else if isPresenting {
      resolvedGeneration = activeGeneration
    } else {
      resolvedGeneration = beginPresentation()
    }
    return DeferredMenuCompletionGate(
      scope: self,
      generation: resolvedGeneration,
      rawCompletion: rawCompletion
    )
  }

  fileprivate func recordSuppressedLateCompletion() {
    suppressedLateCompletionCount &+= 1
  }

  private func cancelTasksOnly() {
    let tasks = inFlightTasks
    inFlightTasks.removeAll()
    for (_, task) in tasks {
      task.cancel()
    }
  }
}

/// One-shot guard around UIKit's `UIDeferredMenuElement` completion handler.
@MainActor
public final class DeferredMenuCompletionGate {
  private weak var scope: DeferredMenuPresentationScope?
  public let generation: UInt64
  public private(set) var didComplete = false
  private let rawCompletion: ([UIMenuElement]) -> Void

  fileprivate init(
    scope: DeferredMenuPresentationScope,
    generation: UInt64,
    rawCompletion: @escaping ([UIMenuElement]) -> Void
  ) {
    self.scope = scope
    self.generation = generation
    self.rawCompletion = rawCompletion
  }

  /// Invokes UIKit's deferred menu completion iff this presentation generation is still actively visible.
  @discardableResult
  public func complete(_ elements: [UIMenuElement]) -> Bool {
    guard !didComplete else { return false }
    guard let scope, scope.isGenerationActive(generation) else {
      scope?.recordSuppressedLateCompletion()
      return false
    }
    didComplete = true
    rawCompletion(elements)
    return true
  }
}

// MARK: - UIKit Primary-Action Menu Host Button

/// Transparent `UIButton` with `showsMenuAsPrimaryAction = true` that anchors native iOS Liquid Glass `UIMenu`
/// and handles responder-chain `UIKeyCommand` selections for right-aligned keyboard shortcut rows.
public final class NativeMenuHostButton: UIButton {
  public static weak var activePresentedButton: NativeMenuHostButton?

  public let presentationScope = DeferredMenuPresentationScope()
  public var menuBuilder: ((DeferredMenuPresentationScope) -> UIMenu)?
  public var onPressMenuItem: (([Int]) -> Void)?
  public var onMenuWillPresent: (() -> Void)?
  public var onMenuDidEnd: (() -> Void)?
  public private(set) var isMenuPresented = false

  private var pendingMenu: UIMenu?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    showsMenuAsPrimaryAction = true
    backgroundColor = .clear
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public func applyMenuSafely(_ newMenu: UIMenu) {
    if isMenuPresented {
      pendingMenu = newMenu
    } else {
      pendingMenu = nil
      menu = newMenu
    }
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    presentationScope.beginPresentation()
    if let menuBuilder {
      self.menu = menuBuilder(presentationScope)
    }
    return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willDisplayMenuFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
    if !presentationScope.isPresenting {
      presentationScope.beginPresentation()
    }
    Self.activePresentedButton = self
    isMenuPresented = true
    HapticFeedback.shared.impact(.light)
    onMenuWillPresent?()
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willEndFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    // Cancel in-flight UIDeferredMenuElement tasks immediately before teardown so no late setNeedsUpdate fires.
    presentationScope.endPresentation()
    super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
    let applyDeferred: @MainActor () -> Void = { [weak self] in
      guard let self else { return }
      if Self.activePresentedButton === self {
        Self.activePresentedButton = nil
      }
      self.isMenuPresented = false
      if let deferred = self.pendingMenu {
        self.pendingMenu = nil
        self.menu = deferred
      } else if let builder = self.menuBuilder {
        self.menu = builder(self.presentationScope)
      }
      self.onMenuDidEnd?()
    }
    if let animator {
      animator.addCompletion {
        MainActor.assumeIsolated {
          applyDeferred()
        }
      }
    } else {
      applyDeferred()
    }
  }

  public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(performRemoteMenuKeyCommand(_:)) {
      if let command = sender as? UICommand, command.attributes.contains(.disabled) {
        return false
      }
      return true
    }
    return super.canPerformAction(action, withSender: sender)
  }

  @objc public func performRemoteMenuKeyCommand(_ sender: UICommand) {
    let path: [Int]? = if let numbers = sender.propertyList as? [NSNumber] {
      numbers.map(\.intValue)
    } else if let ints = sender.propertyList as? [Int] {
      ints
    } else {
      nil
    }
    guard let path, !path.isEmpty else { return }
    HapticFeedback.shared.impact(.light)
    onPressMenuItem?(path)
  }
}

/// Bridges `NativeMenuHostButton` (`showsMenuAsPrimaryAction = true`) into SwiftUI while letting SwiftUI render the pill chrome.
public struct NativeMenuButtonRepresentable: UIViewRepresentable {
  public let accessibilityIdentifier: String
  public let menu: UIMenu?
  public var menuBuilder: ((DeferredMenuPresentationScope) -> UIMenu)? = nil
  public var onPressMenuItem: (([Int]) -> Void)? = nil
  public var onMenuWillPresent: (() -> Void)? = nil
  public var onMenuDidEnd: (() -> Void)? = nil

  public init(
    accessibilityIdentifier: String,
    menu: UIMenu,
    onPressMenuItem: (([Int]) -> Void)? = nil,
    onMenuWillPresent: (() -> Void)? = nil,
    onMenuDidEnd: (() -> Void)? = nil
  ) {
    self.accessibilityIdentifier = accessibilityIdentifier
    self.menu = menu
    self.menuBuilder = nil
    self.onPressMenuItem = onPressMenuItem
    self.onMenuWillPresent = onMenuWillPresent
    self.onMenuDidEnd = onMenuDidEnd
  }

  public init(
    accessibilityIdentifier: String,
    menuBuilder: @escaping (DeferredMenuPresentationScope) -> UIMenu,
    onPressMenuItem: (([Int]) -> Void)? = nil,
    onMenuWillPresent: (() -> Void)? = nil,
    onMenuDidEnd: (() -> Void)? = nil
  ) {
    self.accessibilityIdentifier = accessibilityIdentifier
    self.menu = nil
    self.menuBuilder = menuBuilder
    self.onPressMenuItem = onPressMenuItem
    self.onMenuWillPresent = onMenuWillPresent
    self.onMenuDidEnd = onMenuDidEnd
  }

  public func makeUIView(context: Context) -> NativeMenuHostButton {
    let button = NativeMenuHostButton(type: .system)
    button.accessibilityIdentifier = accessibilityIdentifier
    button.menuBuilder = menuBuilder
    button.onPressMenuItem = onPressMenuItem
    button.onMenuWillPresent = onMenuWillPresent
    button.onMenuDidEnd = onMenuDidEnd
    if let menuBuilder {
      button.menu = menuBuilder(button.presentationScope)
    } else if let menu {
      button.menu = menu
    }
    return button
  }

  public func updateUIView(_ uiView: NativeMenuHostButton, context: Context) {
    uiView.accessibilityIdentifier = accessibilityIdentifier
    uiView.menuBuilder = menuBuilder
    uiView.onPressMenuItem = onPressMenuItem
    uiView.onMenuWillPresent = onMenuWillPresent
    uiView.onMenuDidEnd = onMenuDidEnd
    if let menu {
      uiView.applyMenuSafely(menu)
    }
  }
}

// MARK: - Native UIMenu Builders (App Menu Bar `^`, Dock Context Menu, & More Menu `•••`)

@MainActor
public enum NativeAppMenuBuilder {
  /// Builds the live macOS menu bar `UIMenu` backed by `fetchMenuBar` / `fetchMenu` and `pressMenuItem`,
  /// displaying Apple's built-in `UIDeferredMenuElement` spinner in-place while loading and cancelling cleanly if closed mid-flight.
  public static func buildRootMenu(
    session: PinnaceSessionClient,
    scope: DeferredMenuPresentationScope? = nil,
    onPressMenuItem: @escaping ([Int]) -> Void
  ) -> UIMenu {
    let capturedGeneration = scope?.isPresenting == true ? scope?.activeGeneration : nil
    let deferredRoot = UIDeferredMenuElement.uncached { completion in
      let gate = scope?.makeGate(generation: capturedGeneration, rawCompletion: completion)
      let deliver: ([UIMenuElement]) -> Void = { elements in
        if let gate {
          _ = gate.complete(elements)
        } else {
          completion(elements)
        }
      }

      if !session.supportsMenuBar {
        let unsupported = UIAction(
          title: "当前宿主不支持应用菜单栏",
          image: UIImage(systemName: "menubar.rectangle"),
          attributes: [.disabled]
        ) { _ in }
        deliver([unsupported])
        return
      }

      let task = Task { @MainActor in
        let bar = await session.ensureMenuBarLoaded(forceRefresh: true, timeout: .milliseconds(1600))
        guard !Task.isCancelled else { return }
        if let bar, !bar.titles.isEmpty {
          deliver(
            buildTopLevelElements(
              bar: bar,
              session: session,
              scope: scope,
              generation: gate?.generation,
              onPressMenuItem: onPressMenuItem
            )
          )
        } else {
          let errTitle = session.menuError ?? "暂时无法获取应用菜单栏"
          let retry = UIAction(
            title: errTitle,
            subtitle: "轻点重试",
            image: UIImage(systemName: "arrow.clockwise")
          ) { _ in
            session.fetchMenuBarIfSupported()
          }
          deliver([retry])
        }
      }
      scope?.registerTask(task)
    }
    return UIMenu(title: "", children: [deferredRoot])
  }

  public static func buildTopLevelElements(
    bar: MenuBar,
    session: PinnaceSessionClient,
    scope: DeferredMenuPresentationScope? = nil,
    generation: UInt64? = nil,
    onPressMenuItem: @escaping ([Int]) -> Void
  ) -> [UIMenuElement] {
    var appleMenus: [UIMenuElement] = []
    var appMenus: [UIMenuElement] = []

    for (topIndex, title) in bar.titles.enumerated() {
      let icon: UIImage? = (topIndex == 0 && title == "Apple") ? UIImage(systemName: "apple.logo") : nil
      let submenuChildren: [UIMenuElement]
      if let cached = session.fetchedMenus[topIndex] {
        submenuChildren = buildMenuElements(
          from: cached,
          prefixPath: [topIndex],
          onPressMenuItem: onPressMenuItem
        )
      } else {
        let deferredSubmenu = UIDeferredMenuElement.uncached { completion in
          let gate = scope?.makeGate(generation: generation, rawCompletion: completion)
          let deliver: ([UIMenuElement]) -> Void = { elements in
            if let gate {
              _ = gate.complete(elements)
            } else {
              completion(elements)
            }
          }
          if let ready = session.fetchedMenus[topIndex] {
            deliver(
              buildMenuElements(
                from: ready,
                prefixPath: [topIndex],
                onPressMenuItem: onPressMenuItem
              )
            )
            return
          }
          let task = Task { @MainActor in
            let loaded = await session.loadMenuItems(index: topIndex)
            guard !Task.isCancelled else { return }
            if let loaded {
              deliver(
                buildMenuElements(
                  from: loaded,
                  prefixPath: [topIndex],
                  onPressMenuItem: onPressMenuItem
                )
              )
            } else {
              let msg = session.menuError ?? "此菜单暂无可用项"
              let empty = UIAction(title: msg, attributes: [.disabled]) { _ in }
              deliver([empty])
            }
          }
          scope?.registerTask(task)
        }
        submenuChildren = [deferredSubmenu]
      }

      let submenu = UIMenu(title: title, image: icon, children: submenuChildren)
      if topIndex == 0 && title == "Apple" {
        appleMenus.append(submenu)
      } else {
        appMenus.append(submenu)
      }
    }

    var sections: [UIMenuElement] = []
    if !appleMenus.isEmpty {
      sections.append(UIMenu(title: "", options: .displayInline, children: appleMenus))
    }
    if !appMenus.isEmpty {
      sections.append(UIMenu(title: "", options: .displayInline, children: appMenus))
    }
    return sections
  }

  /// Converts `[MenuItem]` into `UIMenuElement` children, grouping separator runs via `UIMenu(options: .displayInline)`
  /// while preserving exact original item offsets for `pressMenuItem(path:)`.
  public static func buildMenuElements(
    from items: [MenuItem],
    prefixPath: [Int],
    onPressMenuItem: @escaping ([Int]) -> Void
  ) -> [UIMenuElement] {
    guard !items.isEmpty else {
      return [UIAction(title: "此菜单暂无可用项", attributes: [.disabled]) { _ in }]
    }

    var groups: [[UIMenuElement]] = []
    var currentGroup: [UIMenuElement] = []

    for (offset, item) in items.enumerated() {
      if item.isSeparator {
        if !currentGroup.isEmpty {
          groups.append(currentGroup)
          currentGroup = []
        }
        continue
      }

      let fullPath = prefixPath + [offset]
      let element = buildSingleElement(item: item, fullPath: fullPath, onPressMenuItem: onPressMenuItem)
      currentGroup.append(element)
    }

    if !currentGroup.isEmpty {
      groups.append(currentGroup)
    }

    guard !groups.isEmpty else {
      return [UIAction(title: "此菜单暂无可用项", attributes: [.disabled]) { _ in }]
    }

    if groups.count == 1 {
      return [UIMenu(title: "", options: .displayInline, children: groups[0])]
    }
    return groups.map { group in
      UIMenu(title: "", options: .displayInline, children: group)
    }
  }

  private static func buildSingleElement(
    item: MenuItem,
    fullPath: [Int],
    onPressMenuItem: @escaping ([Int]) -> Void
  ) -> UIMenuElement {
    let state = menuState(for: item.mark)
    let attributes: UIMenuElement.Attributes = item.isEnabled ? [] : [.disabled]

    if let nested = item.submenu {
      if !item.isEnabled || nested.isEmpty {
        return UIAction(title: item.title, attributes: [.disabled], state: state) { _ in }
      }
      let nestedChildren = buildMenuElements(
        from: nested,
        prefixPath: fullPath,
        onPressMenuItem: onPressMenuItem
      )
      return UIMenu(title: item.title, children: nestedChildren)
    }

    if let parsed = MacShortcutParser.parse(item.shortcut) {
      let keyCmd = UIKeyCommand(
        title: item.title,
        image: nil,
        action: #selector(NativeMenuHostButton.performRemoteMenuKeyCommand(_:)),
        input: parsed.input,
        modifierFlags: parsed.modifiers,
        propertyList: fullPath.map { NSNumber(value: $0) },
        attributes: attributes,
        state: state
      )
      keyCmd.allowsAutomaticLocalization = false
      keyCmd.allowsAutomaticMirroring = false
      return keyCmd
    }

    return UIAction(
      title: item.title,
      attributes: attributes,
      state: state
    ) { _ in
      onPressMenuItem(fullPath)
    }
  }

  public static func menuState(for mark: String?) -> UIMenuElement.State {
    guard let trimmed = mark?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return .off
    }
    if trimmed == "✓" || trimmed == "✔" {
      return .on
    }
    if trimmed == "•" || trimmed == "-" {
      return .mixed
    }
    return .on
  }
}

@MainActor
public enum NativeMoreMenuBuilder {
  public struct Actions {
    public var onSelectWindow: (LauncherWindow) -> Void
    public var onOpenLibrary: () -> Void
    public var onToggleKeyboard: () -> Void
    public var onOpenClipboard: () -> Void
    public var onToggleScaleMode: () -> Void
    public var onRequestScreenSize: (DisplayPreset) -> Void
    public var onTakeControl: () -> Void
    public var onOpenDiagnostics: () -> Void
    public var onOpenSettings: () -> Void
    public var onDisconnect: () -> Void

    public init(
      onSelectWindow: @escaping (LauncherWindow) -> Void,
      onOpenLibrary: @escaping () -> Void,
      onToggleKeyboard: @escaping () -> Void,
      onOpenClipboard: @escaping () -> Void,
      onToggleScaleMode: @escaping () -> Void,
      onRequestScreenSize: @escaping (DisplayPreset) -> Void,
      onTakeControl: @escaping () -> Void,
      onOpenDiagnostics: @escaping () -> Void,
      onOpenSettings: @escaping () -> Void,
      onDisconnect: @escaping () -> Void
    ) {
      self.onSelectWindow = onSelectWindow
      self.onOpenLibrary = onOpenLibrary
      self.onToggleKeyboard = onToggleKeyboard
      self.onOpenClipboard = onOpenClipboard
      self.onToggleScaleMode = onToggleScaleMode
      self.onRequestScreenSize = onRequestScreenSize
      self.onTakeControl = onTakeControl
      self.onOpenDiagnostics = onOpenDiagnostics
      self.onOpenSettings = onOpenSettings
      self.onDisconnect = onDisconnect
    }
  }

  /// Builds the native `•••` `UIMenu` (including `切换窗口` and destructive `断开连接`).
  public static func buildMenu(
    session: PinnaceSessionClient,
    settings: AppSettings,
    isKeyboardVisible: Bool,
    actions: Actions
  ) -> UIMenu {
    let deferred = UIDeferredMenuElement.uncached { completion in
      completion(
        buildImmediateElements(
          session: session,
          settings: settings,
          isKeyboardVisible: isKeyboardVisible,
          actions: actions
        )
      )
    }
    return UIMenu(title: "", children: [deferred])
  }

  public static func buildImmediateElements(
    session: PinnaceSessionClient,
    settings: AppSettings,
    isKeyboardVisible: Bool,
    actions: Actions
  ) -> [UIMenuElement] {
    let catalog = AppLibraryCatalog.build(
      from: session.launcher,
      activeWindowID: session.activeWindow?.id,
      activeAppPath: session.activeAppPath,
      showsWindow: session.showsWindow
    )

    let windowChildren: [UIMenuElement]
    if catalog.runningWindows.isEmpty {
      windowChildren = [
        UIAction(title: "当前无可用窗口", attributes: [.disabled]) { _ in },
      ]
    } else {
      windowChildren = catalog.runningWindows.prefix(16).map { item in
        let win = item.window
        let subtitle: String? = (item.displayTitle != win.appName) ? win.appName : nil
        return UIAction(
          title: item.displayTitle,
          subtitle: subtitle,
          state: item.isActiveOnSession ? .on : .off
        ) { _ in
          actions.onSelectWindow(win)
        }
      }
    }

    let switchWindowMenu = UIMenu(
      title: "切换窗口",
      image: UIImage(systemName: "macwindow.on.rectangle"),
      children: windowChildren
    )

    let openLibraryAction = UIAction(
      title: "App 资源库",
      image: UIImage(systemName: "square.grid.2x2")
    ) { _ in
      actions.onOpenLibrary()
    }

    let windowSection = UIMenu(
      title: "",
      options: .displayInline,
      children: [switchWindowMenu, openLibraryAction]
    )

    let isAspectFill = settings.videoScaleMode == .aspectFill
    let keyboardAction = UIAction(
      title: isKeyboardVisible ? "收起键盘" : "打开键盘",
      image: UIImage(systemName: "keyboard")
    ) { _ in
      actions.onToggleKeyboard()
    }

    let clipboardAction = UIAction(
      title: "剪贴板",
      image: UIImage(systemName: "doc.on.clipboard")
    ) { _ in
      actions.onOpenClipboard()
    }

    let scaleAction = UIAction(
      title: isAspectFill ? "切换为完整适配" : "切换为铺满全屏",
      image: UIImage(systemName: isAspectFill ? "rectangle.arrowtriangle.2.inward" : "arrow.up.left.and.arrow.down.right")
    ) { _ in
      actions.onToggleScaleMode()
    }

    let presetChildren: [UIMenuElement] = DisplayPreset.allCases.map { preset in
      UIAction(
        title: preset.title,
        state: settings.defaultDisplayPreset == preset ? .on : .off
      ) { _ in
        settings.defaultDisplayPreset = preset
        actions.onRequestScreenSize(preset)
      }
    }
    let presetMenu = UIMenu(
      title: "画面比例",
      image: UIImage(systemName: "display"),
      children: presetChildren
    )

    var toolsChildren: [UIMenuElement] = [keyboardAction, clipboardAction, scaleAction, presetMenu]
    if session.controller != .you {
      toolsChildren.append(
        UIAction(
          title: "接管控制权",
          image: UIImage(systemName: "hand.raised.fill")
        ) { _ in
          actions.onTakeControl()
        }
      )
    }
    let toolsSection = UIMenu(title: "", options: .displayInline, children: toolsChildren)

    let diagnosticsAction = UIAction(
      title: "调试信息",
      image: UIImage(systemName: "info.circle")
    ) { _ in
      actions.onOpenDiagnostics()
    }

    let settingsAction = UIAction(
      title: "设置",
      image: UIImage(systemName: "gearshape")
    ) { _ in
      actions.onOpenSettings()
    }
    let metaSection = UIMenu(title: "", options: .displayInline, children: [diagnosticsAction, settingsAction])

    let disconnectAction = UIAction(
      title: "断开连接",
      image: UIImage(systemName: "xmark.circle"),
      attributes: [.destructive]
    ) { _ in
      actions.onDisconnect()
    }
    let disconnectSection = UIMenu(title: "", options: .displayInline, children: [disconnectAction])

    return [windowSection, toolsSection, metaSection, disconnectSection]
  }
}

// MARK: - Native UIKit Dock Context Menu Builder & UIContextMenuInteraction Host (M5-12)

@MainActor
public enum NativeDockMenuBuilder {
  /// Builds a real native `UIMenu` with `UIDeferredMenuElement.uncached` so long-pressing a Dock icon immediately opens
  /// Apple's native menu skeleton + spinner, populates items when `fetchDockMenu` returns, and cancels cleanly if closed mid-flight.
  public static func buildRootMenu(
    appPath: String,
    session: PinnaceSessionClient,
    scope: DeferredMenuPresentationScope? = nil,
    onSelectItem: @escaping ([Int]) -> Void
  ) -> UIMenu {
    buildRootMenuWithTitle(appPath: appPath, session: session, scope: scope) { path, _ in
      onSelectItem(path)
    }
  }

  static func buildRootMenuWithTitle(
    appPath: String,
    session: PinnaceSessionClient,
    scope: DeferredMenuPresentationScope? = nil,
    onSelectItem: @escaping ([Int], String) -> Void
  ) -> UIMenu {
    let capturedGeneration = scope?.isPresenting == true ? scope?.activeGeneration : nil
    let deferredRoot = UIDeferredMenuElement.uncached { completion in
      let gate = scope?.makeGate(generation: capturedGeneration, rawCompletion: completion)
      let deliver: ([UIMenuElement]) -> Void = { elements in
        if let gate {
          _ = gate.complete(elements)
        } else {
          completion(elements)
        }
      }

      let task = Task { @MainActor in
        let loaded = await session.loadDockMenuItems(path: appPath, timeout: .seconds(2))
        guard !Task.isCancelled else { return }
        if let loaded, loaded.contains(where: { !$0.isSeparator }) {
          deliver(
            buildMenuElementsWithTitle(
              from: loaded,
              prefixPath: [],
              onSelectItem: onSelectItem
            )
          )
        } else {
          let empty = UIAction(
            title: PinnaceSessionClient.noDockMenuToastText,
            attributes: [.disabled]
          ) { _ in }
          deliver([empty])
        }
      }
      scope?.registerTask(task)
    }
    return UIMenu(title: "", children: [deferredRoot])
  }

  /// Recursively maps `[MenuItem]` into `[UIMenuElement]` using `UIMenu(options: .displayInline)` for separator runs,
  /// nested `UIMenu` for submenus (native `‹` back & push transition), and `.disabled` attributes for greyed items.
  public static func buildMenuElements(
    from items: [MenuItem],
    prefixPath: [Int],
    onSelectItem: @escaping ([Int]) -> Void
  ) -> [UIMenuElement] {
    buildMenuElementsWithTitle(from: items, prefixPath: prefixPath) { path, _ in
      onSelectItem(path)
    }
  }

  static func buildMenuElementsWithTitle(
    from items: [MenuItem],
    prefixPath: [Int],
    onSelectItem: @escaping ([Int], String) -> Void
  ) -> [UIMenuElement] {
    let groups = DockMenuNavigationState.inlineGroups(from: items)
    guard !groups.isEmpty else {
      return [UIAction(title: PinnaceSessionClient.noDockMenuToastText, attributes: [.disabled]) { _ in }]
    }

    return groups.map { group in
      let children: [UIMenuElement] = group.map { entry in
        let item = entry.item
        let fullPath = prefixPath + [entry.index]
        let state = NativeAppMenuBuilder.menuState(for: item.mark)
        let attributes: UIMenuElement.Attributes = item.isEnabled ? [] : [.disabled]

        if let nested = item.submenu {
          if !item.isEnabled || nested.isEmpty {
            return UIAction(title: item.title, attributes: [.disabled], state: state) { _ in }
          }
          let subChildren = buildMenuElementsWithTitle(
            from: nested,
            prefixPath: fullPath,
            onSelectItem: onSelectItem
          )
          return UIMenu(title: item.title, children: subChildren)
        }

        let shortcutSubtitle: String? = {
          guard let s = item.shortcut?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
          return s
        }()

        return UIAction(
          title: item.title,
          discoverabilityTitle: shortcutSubtitle,
          attributes: attributes,
          state: state
        ) { _ in
          onSelectItem(fullPath, item.title)
        }
      }
      return UIMenu(title: "", options: .displayInline, children: children)
    }
  }
}

/// Real UIKit `UIButton` hosting a Dock icon squircle + notification badge + running indicator dot,
/// driven directly by `UIContextMenuInteraction` for system lift-blur-bounce-haptic context menu presentation.
public final class NativeDockIconHostControl: UIButton {
  public let presentationScope = DeferredMenuPresentationScope()

  public var appPath: String = ""
  public var appName: String = ""
  public var hostKey: String = ""
  public var badgeText: String?
  public var isRunningApp: Bool = false
  public var showsRunningDot: Bool = true
  public var iconSize: CGFloat = 50
  public var iconCornerRadius: CGFloat = 11.5
  public weak var session: PinnaceSessionClient?
  public var onTapOpenApp: (() -> Void)?

  private let iconSquircleView = UIView()
  private let iconImageView = UIImageView()
  private let fallbackGlyphLabel = UILabel()
  private let badgeContainerView = UIView()
  private let badgeLabel = UILabel()
  private let runningDotView = UIView()
  private var pressAnimator: UIViewPropertyAnimator?
  private var loadedCacheKey: String = ""
  private var imageLoadTask: Task<Void, Never>?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false

    iconSquircleView.backgroundColor = UIColor(white: 1.0, alpha: 0.12)
    iconSquircleView.layer.cornerCurve = .continuous
    iconSquircleView.clipsToBounds = true
    iconSquircleView.isUserInteractionEnabled = false
    addSubview(iconSquircleView)

    fallbackGlyphLabel.font = .systemFont(ofSize: 20, weight: .semibold)
    fallbackGlyphLabel.textColor = UIColor(white: 1.0, alpha: 0.85)
    fallbackGlyphLabel.textAlignment = .center
    iconSquircleView.addSubview(fallbackGlyphLabel)

    iconImageView.contentMode = .scaleAspectFit
    iconImageView.clipsToBounds = true
    iconSquircleView.addSubview(iconImageView)

    badgeContainerView.backgroundColor = UIColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0)
    badgeContainerView.layer.cornerCurve = .continuous
    badgeContainerView.isUserInteractionEnabled = false
    badgeContainerView.isHidden = true
    addSubview(badgeContainerView)

    badgeLabel.font = .systemFont(ofSize: 10, weight: .bold)
    badgeLabel.textColor = .white
    badgeLabel.textAlignment = .center
    badgeContainerView.addSubview(badgeLabel)

    runningDotView.backgroundColor = UIColor(white: 1.0, alpha: 0.75)
    runningDotView.layer.cornerRadius = 2
    runningDotView.isUserInteractionEnabled = false
    addSubview(runningDotView)

    addTarget(self, action: #selector(handlePrimaryTap), for: .touchUpInside)
    isContextMenuInteractionEnabled = true
    showsMenuAsPrimaryAction = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    imageLoadTask?.cancel()
  }

  public override var intrinsicContentSize: CGSize {
    CGSize(width: iconSize + 8, height: iconSize + (showsRunningDot ? 11 : 4))
  }

  public override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      let pressed = isHighlighted && !presentationScope.isPresenting
      if pressed {
        HapticFeedback.shared.prepare()
      }
      pressAnimator?.stopAnimation(true)
      let timing = DrawerAxis.makeSpringTimingParameters(response: 0.16, dampingFraction: 0.98)
      let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
      animator.addAnimations { [weak self] in
        guard let self else { return }
        self.iconSquircleView.transform = pressed ? CGAffineTransform(scaleX: 0.965, y: 0.965) : .identity
        self.iconSquircleView.alpha = pressed ? 0.92 : 1.0
      }
      animator.addCompletion { [weak self] _ in
        if self?.pressAnimator === animator {
          self?.pressAnimator = nil
        }
      }
      pressAnimator = animator
      animator.startAnimation()
    }
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    let iconOriginX = floor((bounds.width - iconSize) * 0.5)
    let iconOriginY: CGFloat = 2
    iconSquircleView.frame = CGRect(x: iconOriginX, y: iconOriginY, width: iconSize, height: iconSize)
    iconSquircleView.layer.cornerRadius = iconCornerRadius
    iconImageView.frame = iconSquircleView.bounds
    fallbackGlyphLabel.frame = iconSquircleView.bounds

    if !badgeContainerView.isHidden, let text = badgeLabel.text, !text.isEmpty {
      let textSize = (text as NSString).size(withAttributes: [.font: badgeLabel.font as Any])
      let pillWidth = max(16, ceil(textSize.width) + 10)
      let pillHeight: CGFloat = 16
      badgeContainerView.frame = CGRect(
        x: iconSquircleView.frame.maxX - pillWidth + 5,
        y: max(0, iconSquircleView.frame.minY - 3),
        width: pillWidth,
        height: pillHeight
      )
      badgeContainerView.layer.cornerRadius = pillHeight * 0.5
      badgeLabel.frame = badgeContainerView.bounds
    }

    runningDotView.isHidden = !showsRunningDot || !isRunningApp
    runningDotView.frame = CGRect(
      x: floor((bounds.width - 4) * 0.5),
      y: iconSquircleView.frame.maxY + 4,
      width: 4,
      height: 4
    )
  }

  public func configure(
    appPath: String,
    appName: String,
    hostKey: String,
    badge: String?,
    isRunning: Bool,
    showsRunningDot: Bool,
    iconSize: CGFloat,
    cornerRadius: CGFloat,
    session: PinnaceSessionClient,
    onTapOpenApp: @escaping () -> Void
  ) {
    self.appPath = appPath
    self.appName = appName
    self.hostKey = hostKey
    self.badgeText = badge
    self.isRunningApp = isRunning
    self.showsRunningDot = showsRunningDot
    runningDotView.isHidden = !showsRunningDot || !isRunning
    self.iconSize = iconSize
    self.iconCornerRadius = cornerRadius
    self.session = session
    self.onTapOpenApp = onTapOpenApp
    self.accessibilityIdentifier = "dockApp_\(appName)"
    self.accessibilityLabel = appName

    fallbackGlyphLabel.text = String(appName.prefix(1))

    if let badge, !badge.isEmpty {
      badgeLabel.text = badge
      badgeContainerView.isHidden = false
    } else {
      badgeLabel.text = nil
      badgeContainerView.isHidden = true
    }

    let nextKey = "\(hostKey)|\(appPath)"
    if let memImg = session.iconCache.cachedImage(forPath: appPath, hostKey: hostKey) {
      iconImageView.image = memImg
      fallbackGlyphLabel.isHidden = true
      iconSquircleView.backgroundColor = .clear
      loadedCacheKey = nextKey
    } else if loadedCacheKey != nextKey {
      loadedCacheKey = nextKey
      iconImageView.image = nil
      fallbackGlyphLabel.isHidden = false
      iconSquircleView.backgroundColor = UIColor(white: 1.0, alpha: 0.12)
      imageLoadTask?.cancel()
      let iconCache = session.iconCache
      imageLoadTask = Task { @MainActor [weak self] in
        let loaded = await iconCache.loadOrAwaitImage(forPath: appPath, hostKey: hostKey, maxPixelSize: 160)
        guard let self, !Task.isCancelled, self.loadedCacheKey == nextKey, let loaded else { return }
        self.iconImageView.image = loaded
        self.fallbackGlyphLabel.isHidden = true
        self.iconSquircleView.backgroundColor = .clear
      }
    }

    setNeedsLayout()
  }

  @objc private func handlePrimaryTap() {
    guard !presentationScope.isPresenting else { return }
    HapticFeedback.shared.impact(.light)
    onTapOpenApp?()
  }

  // MARK: UIContextMenuInteractionDelegate

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let session, !appPath.isEmpty else { return nil }
    let capturedPath = appPath
    presentationScope.beginPresentation()
    iconSquircleView.transform = .identity
    iconSquircleView.alpha = 1.0
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      guard let self, let session = self.session else { return nil }
      return NativeDockMenuBuilder.buildRootMenuWithTitle(
        appPath: capturedPath,
        session: session,
        scope: self.presentationScope
      ) { itemPath, itemTitle in
        session.pressDockMenuItem(path: capturedPath, item: itemPath, itemTitle: itemTitle)
      }
    }
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    highlightPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    makeSquircleTargetedPreview()
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    dismissalPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    makeSquircleTargetedPreview()
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willEndFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    presentationScope.endPresentation()
    iconSquircleView.transform = .identity
    iconSquircleView.alpha = 1.0
    if showsMenuAsPrimaryAction {
      showsMenuAsPrimaryAction = false
      menu = nil
    }
    super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
  }

  #if DEBUG
  public func triggerDebugContextMenuPresentation() {
    guard let session, !appPath.isEmpty else { return }
    let capturedPath = appPath
    presentationScope.beginPresentation()
    menu = NativeDockMenuBuilder.buildRootMenuWithTitle(
      appPath: capturedPath,
      session: session,
      scope: presentationScope
    ) { itemPath, itemTitle in
      session.pressDockMenuItem(path: capturedPath, item: itemPath, itemTitle: itemTitle)
    }
    showsMenuAsPrimaryAction = true
    performPrimaryAction()
  }
  #endif

  private func makeSquircleTargetedPreview() -> UITargetedPreview? {
    guard iconSquircleView.window != nil, iconSquircleView.bounds.width > 0 else { return nil }
    let params = UIPreviewParameters()
    params.backgroundColor = .clear
    params.visiblePath = UIBezierPath(
      roundedRect: iconSquircleView.bounds,
      cornerRadius: iconCornerRadius
    )
    return UITargetedPreview(view: iconSquircleView, parameters: params)
  }
}

public struct NativeDockIconRepresentable: UIViewRepresentable {
  public let appPath: String
  public let appName: String
  public let hostKey: String
  public let badge: String?
  public let isRunning: Bool
  public var showsRunningDot: Bool = true
  public var iconSize: CGFloat = 50
  public var cornerRadius: CGFloat = 11.5
  public let session: PinnaceSessionClient
  public let onTapOpenApp: () -> Void

  public init(
    appPath: String,
    appName: String,
    hostKey: String,
    badge: String?,
    isRunning: Bool,
    showsRunningDot: Bool = true,
    iconSize: CGFloat = 50,
    cornerRadius: CGFloat = 11.5,
    session: PinnaceSessionClient,
    onTapOpenApp: @escaping () -> Void
  ) {
    self.appPath = appPath
    self.appName = appName
    self.hostKey = hostKey
    self.badge = badge
    self.isRunning = isRunning
    self.showsRunningDot = showsRunningDot
    self.iconSize = iconSize
    self.cornerRadius = cornerRadius
    self.session = session
    self.onTapOpenApp = onTapOpenApp
  }

  public func makeUIView(context: Context) -> NativeDockIconHostControl {
    let view = NativeDockIconHostControl()
    view.configure(
      appPath: appPath,
      appName: appName,
      hostKey: hostKey,
      badge: badge,
      isRunning: isRunning,
      showsRunningDot: showsRunningDot,
      iconSize: iconSize,
      cornerRadius: cornerRadius,
      session: session,
      onTapOpenApp: onTapOpenApp
    )
    return view
  }

  public func updateUIView(_ uiView: NativeDockIconHostControl, context: Context) {
    uiView.configure(
      appPath: appPath,
      appName: appName,
      hostKey: hostKey,
      badge: badge,
      isRunning: isRunning,
      showsRunningDot: showsRunningDot,
      iconSize: iconSize,
      cornerRadius: cornerRadius,
      session: session,
      onTapOpenApp: onTapOpenApp
    )
  }
}

/// Transparent UIKit `UIControl` that triggers `onPrimaryTap` on normal tap and presents native `UIContextMenuInteraction`
/// macOS Menu Bar `UIMenu` on long-press (used on the landscape right-rail library button).
public final class NativeLongPressMenuBarControl: UIControl {
  public let presentationScope = DeferredMenuPresentationScope()
  public weak var session: PinnaceSessionClient?
  public var isLongPressMenuEnabled: Bool = true {
    didSet {
      isContextMenuInteractionEnabled = isLongPressMenuEnabled
    }
  }
  public var onPrimaryTap: (() -> Void)?
  public var onPressMenuItem: (([Int]) -> Void)?
  public var onHighlightChanged: ((Bool) -> Void)?
  public var onMenuWillPresent: (() -> Void)?
  public var onMenuDidEnd: (() -> Void)?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    isContextMenuInteractionEnabled = isLongPressMenuEnabled
    showsMenuAsPrimaryAction = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      let pressed = isHighlighted && !presentationScope.isPresenting
      if pressed {
        HapticFeedback.shared.prepare()
      }
      onHighlightChanged?(pressed)
    }
  }

  @objc private func handleTap() {
    guard !presentationScope.isPresenting else { return }
    HapticFeedback.shared.impact(.light)
    onPrimaryTap?()
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard isLongPressMenuEnabled, let session else { return nil }
    presentationScope.beginPresentation()
    onHighlightChanged?(false)
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      guard let self, let session = self.session else { return nil }
      return NativeAppMenuBuilder.buildRootMenu(
        session: session,
        scope: self.presentationScope
      ) { [weak self] path in
        self?.onPressMenuItem?(path)
      }
    }
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willDisplayMenuFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
    onMenuWillPresent?()
  }

  public override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willEndFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    presentationScope.endPresentation()
    super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
    let finish: @MainActor () -> Void = { [weak self] in
      self?.onMenuDidEnd?()
    }
    if let animator {
      animator.addCompletion {
        MainActor.assumeIsolated { finish() }
      }
    } else {
      finish()
    }
  }
}

public struct NativeLongPressMenuBarRepresentable: UIViewRepresentable {
  public let accessibilityIdentifier: String
  public let session: PinnaceSessionClient
  public var isLongPressMenuEnabled: Bool = true
  public let onPrimaryTap: () -> Void
  public let onPressMenuItem: ([Int]) -> Void
  public var onHighlightChanged: ((Bool) -> Void)? = nil
  public var onMenuWillPresent: (() -> Void)? = nil
  public var onMenuDidEnd: (() -> Void)? = nil

  public func makeUIView(context: Context) -> NativeLongPressMenuBarControl {
    let control = NativeLongPressMenuBarControl()
    control.accessibilityIdentifier = accessibilityIdentifier
    control.session = session
    control.isLongPressMenuEnabled = isLongPressMenuEnabled
    control.onPrimaryTap = onPrimaryTap
    control.onPressMenuItem = onPressMenuItem
    control.onHighlightChanged = onHighlightChanged
    control.onMenuWillPresent = onMenuWillPresent
    control.onMenuDidEnd = onMenuDidEnd
    return control
  }

  public func updateUIView(_ uiView: NativeLongPressMenuBarControl, context: Context) {
    uiView.accessibilityIdentifier = accessibilityIdentifier
    uiView.session = session
    uiView.isLongPressMenuEnabled = isLongPressMenuEnabled
    uiView.onPrimaryTap = onPrimaryTap
    uiView.onPressMenuItem = onPressMenuItem
    uiView.onHighlightChanged = onHighlightChanged
    uiView.onMenuWillPresent = onMenuWillPresent
    uiView.onMenuDidEnd = onMenuDidEnd
  }
}

// MARK: - Post-Menu-Action System Loading HUD (M5-12 Item 3)

/// Pure UIKit system loading HUD:
/// - `44×44` `UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))` with continuous `12pt` corner radius
/// - System `UIActivityIndicatorView(style: .medium)` (white/secondary tint)
/// - Reveals `12pt` `"正在打开…"` caption if host hasn't responded after `1.5s`
/// - Strictly uses `UIViewPropertyAnimator(duration: 0.18, curve: .easeOut)` for fade-in, caption expansion, and fade-out.
public final class SystemMenuActionLoadingHUDView: UIView {
  public private(set) var currentPhase: PinnaceSessionClient.MenuActionLoadingPhase = .hidden

  public let blurContainer = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
  public let spinner = UIActivityIndicatorView(style: .medium)
  public let captionLabel = UILabel()

  private var fadeAnimator: UIViewPropertyAnimator?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
    alpha = 0
    isHidden = true

    blurContainer.overrideUserInterfaceStyle = .dark
    blurContainer.layer.cornerRadius = 12
    blurContainer.layer.cornerCurve = .continuous
    blurContainer.clipsToBounds = true
    addSubview(blurContainer)

    spinner.color = UIColor.white.withAlphaComponent(0.86)
    spinner.hidesWhenStopped = false
    blurContainer.contentView.addSubview(spinner)

    captionLabel.font = .systemFont(ofSize: 12, weight: .medium)
    captionLabel.textColor = UIColor.white.withAlphaComponent(0.78)
    captionLabel.textAlignment = .center
    captionLabel.alpha = 0
    blurContainer.contentView.addSubview(captionLabel)

    accessibilityIdentifier = "systemMenuActionLoadingHUD"
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    layoutContainer(for: currentPhase)
  }

  private func layoutContainer(for phase: PinnaceSessionClient.MenuActionLoadingPhase) {
    switch phase {
    case .hidden, .spinnerOnly:
      let boxSize: CGFloat = 44
      blurContainer.frame = CGRect(
        x: floor((bounds.width - boxSize) * 0.5),
        y: floor((bounds.height - boxSize) * 0.5),
        width: boxSize,
        height: boxSize
      )
      spinner.center = CGPoint(x: boxSize * 0.5, y: boxSize * 0.5)
      captionLabel.frame = CGRect(x: 8, y: boxSize - 16, width: boxSize - 16, height: 14)

    case .slowCaption(let text):
      captionLabel.text = text
      let textWidth = ceil((text as NSString).size(withAttributes: [.font: captionLabel.font as Any]).width)
      let boxWidth = max(96, textWidth + 24)
      let boxHeight: CGFloat = 64
      blurContainer.frame = CGRect(
        x: floor((bounds.width - boxWidth) * 0.5),
        y: floor((bounds.height - boxHeight) * 0.5),
        width: boxWidth,
        height: boxHeight
      )
      spinner.center = CGPoint(x: boxWidth * 0.5, y: 22)
      captionLabel.frame = CGRect(x: 8, y: 41, width: boxWidth - 16, height: 15)
    }
  }

  public func applyPhase(_ phase: PinnaceSessionClient.MenuActionLoadingPhase) {
    guard phase != currentPhase else { return }
    let previous = currentPhase
    currentPhase = phase
    fadeAnimator?.stopAnimation(true)

    let hudSpring = DrawerAxis.makeSpringTimingParameters(response: 0.20, dampingFraction: 0.98)

    switch phase {
    case .hidden:
      let animator = UIViewPropertyAnimator(duration: 0, timingParameters: hudSpring)
      animator.addAnimations { [weak self] in
        self?.alpha = 0
      }
      animator.addCompletion { [weak self] pos in
        guard let self, pos == .end, self.currentPhase == .hidden else { return }
        self.spinner.stopAnimating()
        self.isHidden = true
        self.captionLabel.alpha = 0
      }
      fadeAnimator = animator
      animator.startAnimation()

    case .spinnerOnly:
      isHidden = false
      captionLabel.alpha = 0
      layoutContainer(for: .spinnerOnly)
      if !spinner.isAnimating {
        spinner.startAnimating()
      }
      let animator = UIViewPropertyAnimator(duration: 0, timingParameters: hudSpring)
      animator.addAnimations { [weak self] in
        self?.alpha = 1
      }
      fadeAnimator = animator
      animator.startAnimation()

    case .slowCaption(let text):
      isHidden = false
      captionLabel.text = text
      if !spinner.isAnimating {
        spinner.startAnimating()
      }
      if previous == .hidden {
        layoutContainer(for: phase)
      }
      let animator = UIViewPropertyAnimator(duration: 0, timingParameters: hudSpring)
      animator.addAnimations { [weak self] in
        guard let self else { return }
        self.alpha = 1
        self.layoutContainer(for: phase)
        self.captionLabel.alpha = 1
      }
      fadeAnimator = animator
      animator.startAnimation()
    }
  }
}

public struct SystemMenuActionLoadingHUDRepresentable: UIViewRepresentable {
  public let phase: PinnaceSessionClient.MenuActionLoadingPhase

  public init(phase: PinnaceSessionClient.MenuActionLoadingPhase) {
    self.phase = phase
  }

  public func makeUIView(context: Context) -> SystemMenuActionLoadingHUDView {
    let view = SystemMenuActionLoadingHUDView()
    view.applyPhase(phase)
    return view
  }

  public func updateUIView(_ uiView: SystemMenuActionLoadingHUDView, context: Context) {
    uiView.applyPhase(phase)
  }
}

#if DEBUG
@MainActor
public enum NativeContextMenuDebugDriver {
  public static func triggerMenuBarButton() -> Bool {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return false }
    for win in scene.windows {
      if let button = findSubview(in: win, of: NativeMenuHostButton.self, identifier: "bottomBarAppButton") {
        button.performPrimaryAction()
        return true
      }
    }
    return false
  }

  public static func triggerDockContextMenu(matching query: String) -> Bool {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return false }
    for win in scene.windows.reversed() {
      let controls = allSubviews(in: win, of: NativeDockIconHostControl.self)
      if let matched = controls.first(where: {
        $0.appName.localizedCaseInsensitiveContains(query) || $0.appPath.localizedCaseInsensitiveContains(query)
      }) {
        matched.triggerDebugContextMenuPresentation()
        return true
      }
    }
    return false
  }

  public static func selectPresentedMenuRow(matching query: String) -> Bool {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return false }
    for win in scene.windows.reversed() {
      let collections = allSubviews(in: win, of: UICollectionView.self)
      for cv in collections.reversed() where !cv.isHidden && cv.alpha > 0.01 && cv.window != nil {
        for cell in cv.visibleCells {
          let allTexts = ([cell.accessibilityLabel] + allSubviews(in: cell, of: UIView.self).flatMap {
            [($0 as? UILabel)?.text, $0.accessibilityLabel]
          }).compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
          let exactMatch = allTexts.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame })
          let subMatch = allTexts.contains(where: { $0.localizedCaseInsensitiveContains(query) })
          if exactMatch || subMatch, let indexPath = cv.indexPath(for: cell) {
            if cell.accessibilityActivate() {
              return true
            }
            let contentViews = allSubviews(in: cell, of: UIView.self)
            if contentViews.contains(where: { $0.accessibilityActivate() }) {
              return true
            }
            cv.selectItem(at: indexPath, animated: true, scrollPosition: [])
            cv.delegate?.collectionView?(cv, didSelectItemAt: indexPath)
            return true
          }
        }
      }
    }
    return false
  }

  public static func dismissAllPresentedContextMenus() {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
    for win in scene.windows {
      for view in allSubviews(in: win, of: UIView.self) {
        for interaction in view.interactions {
          if let cmi = interaction as? UIContextMenuInteraction {
            cmi.dismissMenu()
          }
        }
      }
    }
  }

  public static func dumpMenuViewHierarchy(to fileName: String) {
    var lines: [String] = []
    for (sIdx, rawScene) in UIApplication.shared.connectedScenes.enumerated() {
      guard let scene = rawScene as? UIWindowScene else { continue }
      let allWins = scene.windows
      lines.append("Scene[\(sIdx)] windows=\(allWins.count)")
      for (wIdx, win) in allWins.enumerated() {
        lines.append("  Window[\(wIdx)] \(type(of: win)) level=\(win.windowLevel.rawValue) hidden=\(win.isHidden) frame=\(win.frame)")
        dumpView(win, indent: "    ", depth: 0, maxDepth: 9, into: &lines)
      }
    }
    if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
      try? lines.joined(separator: "\n").write(
        to: docs.appendingPathComponent(fileName.isEmpty ? "menu-tree.txt" : fileName),
        atomically: true,
        encoding: .utf8
      )
    }
  }

  private static func dumpView(_ v: UIView, indent: String, depth: Int, maxDepth: Int, into lines: inout [String]) {
    guard depth <= maxDepth else { return }
    let cls = String(describing: type(of: v))
    let lbl = (v as? UILabel)?.text ?? v.accessibilityLabel ?? ""
    let grs = (v.gestureRecognizers ?? []).map { String(describing: type(of: $0)) }.joined(separator: ",")
    if cls.contains("Menu") || cls.contains("Collection") || cls.contains("Cell") || !lbl.isEmpty || v is UIControl {
      lines.append("\(indent)\(cls) frame=\(v.frame) text='\(lbl)' id='\(v.accessibilityIdentifier ?? "")' grs=[\(grs)]")
    }
    for sub in v.subviews {
      dumpView(sub, indent: indent + "  ", depth: depth + 1, maxDepth: maxDepth, into: &lines)
    }
  }

  private static func findSubview<T: UIView>(in root: UIView, of type: T.Type, identifier: String) -> T? {
    if let typed = root as? T, typed.accessibilityIdentifier == identifier {
      return typed
    }
    for sub in root.subviews {
      if let found = findSubview(in: sub, of: type, identifier: identifier) {
        return found
      }
    }
    return nil
  }

  private static func allSubviews<T: UIView>(in root: UIView, of type: T.Type) -> [T] {
    var results: [T] = []
    if let typed = root as? T {
      results.append(typed)
    }
    for sub in root.subviews {
      results.append(contentsOf: allSubviews(in: sub, of: type))
    }
    return results
  }
}
#endif
