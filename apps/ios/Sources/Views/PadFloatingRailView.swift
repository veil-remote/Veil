import PinnaceProtocol
import SwiftUI
import UIKit

/// Pure layout geometry for the iPad single-side collapsible floating Liquid Glass capsule and its collapsed edge micro-grabber.
public enum PadFloatingRailLayout {
  public static let capsuleWidth: CGFloat = 48
  public static let buttonWidth: CGFloat = 42
  public static let buttonHeight: CGFloat = 40
  public static let buttonSpacing: CGFloat = 4
  public static let capsuleVerticalPadding: CGFloat = 6
  /// `0.5pt` hairline + `2pt` top/bottom padding + `4pt` surrounding `VStack` spacing contribution = `8.5pt`.
  public static let dividerBlockHeight: CGFloat = 8.5
  public static let collapseButtonHeight: CGFloat = 30
  public static let edgeMargin: CGFloat = 12
  public static let popoverHorizontalGap: CGFloat = 10

  public static let collapsedPillWidth: CGFloat = 12
  public static let collapsedPillHeight: CGFloat = 54
  public static let collapsedEdgeMargin: CGFloat = 4
  public static let collapsedHitWidth: CGFloat = 30
  public static let collapsedHitHeight: CGFloat = 76

  public static func trailingMargin(safeAreaTrailing: CGFloat) -> CGFloat {
    max(edgeMargin, safeAreaTrailing + 10)
  }

  public static func popoverTrailingInset(safeAreaTrailing: CGFloat) -> CGFloat {
    trailingMargin(safeAreaTrailing: safeAreaTrailing) + capsuleWidth + popoverHorizontalGap
  }

  public static func actionCount(showsTouchBar: Bool) -> Int {
    showsTouchBar ? 5 : 4
  }

  public static func capsuleHeight(showsTouchBar: Bool) -> CGFloat {
    let count = actionCount(showsTouchBar: showsTouchBar)
    return capsuleVerticalPadding * 2
      + CGFloat(count) * buttonHeight
      + CGFloat(max(0, count - 1)) * buttonSpacing
      + buttonSpacing
      + dividerBlockHeight
      + collapseButtonHeight
  }

  public static func capsuleOriginY(
    screenHeight: CGFloat,
    showsTouchBar: Bool,
    topMargin: CGFloat = 12,
    bottomMargin: CGFloat = 16
  ) -> CGFloat {
    let h = capsuleHeight(showsTouchBar: showsTouchBar)
    let idealY = (screenHeight - h) * 0.5
    let maxY = max(topMargin, screenHeight - bottomMargin - h)
    return min(max(topMargin, idealY), maxY)
  }

  public static func slotCenterY(
    for popover: SessionBottomPopover,
    screenHeight: CGFloat,
    showsTouchBar: Bool,
    topMargin: CGFloat = 12,
    bottomMargin: CGFloat = 16
  ) -> CGFloat {
    let index: Int = switch popover {
    case .none, .menuBar:
      1
    case .touchBar:
      showsTouchBar ? 2 : 1
    case .controlCenter:
      showsTouchBar ? 4 : 3
    }
    let originY = capsuleOriginY(
      screenHeight: screenHeight,
      showsTouchBar: showsTouchBar,
      topMargin: topMargin,
      bottomMargin: bottomMargin
    )
    return originY + capsuleVerticalPadding + CGFloat(index) * (buttonHeight + buttonSpacing) + buttonHeight * 0.5
  }

  public static func capsuleFrame(
    in screenSize: CGSize,
    safeAreaTrailing: CGFloat,
    showsTouchBar: Bool
  ) -> CGRect {
    guard screenSize.width > 0, screenSize.height > 0 else { return .zero }
    let x = screenSize.width - trailingMargin(safeAreaTrailing: safeAreaTrailing) - capsuleWidth
    let y = capsuleOriginY(screenHeight: screenSize.height, showsTouchBar: showsTouchBar)
    return CGRect(
      x: x,
      y: y,
      width: capsuleWidth,
      height: capsuleHeight(showsTouchBar: showsTouchBar)
    )
  }

  public static func collapsedGrabberHitFrame(
    in screenSize: CGSize,
    safeAreaTrailing: CGFloat
  ) -> CGRect {
    guard screenSize.width > 0, screenSize.height > 0 else { return .zero }
    let trailingPad = max(collapsedEdgeMargin, safeAreaTrailing)
    let totalWidth = collapsedHitWidth + trailingPad
    let x = screenSize.width - totalWidth
    let y = max(12, (screenSize.height - collapsedHitHeight) * 0.5)
    return CGRect(
      x: x,
      y: y,
      width: totalWidth,
      height: collapsedHitHeight
    )
  }

  public static func moreButtonFrame(
    in screenSize: CGSize,
    safeAreaTrailing: CGFloat,
    showsTouchBar: Bool,
    isDrawerPresented: Bool,
    isTrailingDrawerAxis: Bool
  ) -> CGRect {
    guard screenSize.width > 0, screenSize.height > 0 else { return .zero }
    if isDrawerPresented && isTrailingDrawerAxis {
      let rail = SessionBottomBarLayout.rightRailGeometry(
        screenHeight: screenSize.height,
        showsTouchBar: false,
        trailingCutoutInset: 0
      )
      return rail.buttonFrame(at: max(0, rail.buttonCount - 1), inScreenWidth: screenSize.width, isLeading: false)
    }
    let originY = capsuleOriginY(screenHeight: screenSize.height, showsTouchBar: showsTouchBar)
    let index = showsTouchBar ? 4 : 3
    let capsuleX = screenSize.width - trailingMargin(safeAreaTrailing: safeAreaTrailing) - capsuleWidth
    let buttonX = capsuleX + (capsuleWidth - buttonWidth) * 0.5
    let buttonY = originY + capsuleVerticalPadding + CGFloat(index) * (buttonHeight + buttonSpacing)
    return CGRect(x: buttonX, y: buttonY, width: buttonWidth, height: buttonHeight)
  }

  public static func fallbackInteractiveRects(
    screenSize: CGSize,
    safeAreaTrailing: CGFloat,
    showsTouchBar: Bool,
    isCollapsed: Bool,
    isDrawerPresented: Bool,
    isTrailingDrawerAxis: Bool
  ) -> [CGRect] {
    guard screenSize.width > 0, screenSize.height > 0 else { return [] }
    if isDrawerPresented {
      guard isTrailingDrawerAxis else { return [] }
      let rail = SessionBottomBarLayout.rightRailGeometry(
        screenHeight: screenSize.height,
        showsTouchBar: false,
        trailingCutoutInset: 0
      )
      return rail.interactiveGroupRects(inScreenWidth: screenSize.width, isLeading: false)
    }
    if isCollapsed {
      return [collapsedGrabberHitFrame(in: screenSize, safeAreaTrailing: safeAreaTrailing)]
    }
    return [capsuleFrame(in: screenSize, safeAreaTrailing: safeAreaTrailing, showsTouchBar: showsTouchBar)]
  }

  /// Progressive resistance curve for interactive edge drag (`1:1` feel near origin, smoothly asymptoting toward `limit`).
  public static func rubberBandOffset(_ rawDistance: CGFloat, limit: CGFloat) -> CGFloat {
    guard rawDistance > 0, limit > 0 else { return 0 }
    return limit * (1 - exp(-rawDistance / limit))
  }
}

/// Pure idle auto-collapse suspension policy for the iPad floating rail so it never hides while the user is interacting.
public enum PadFloatingRailAutoCollapsePolicy {
  public static let idleTimeout: Duration = .milliseconds(4500)
  public static let idleTimeoutSeconds: TimeInterval = 4.5

  public static func shouldSuspendAutoCollapse(
    isCollapsed: Bool,
    activePopover: SessionBottomPopover,
    isNativeMenuPresented: Bool,
    isDrawerPresented: Bool,
    isKeyboardVisible: Bool,
    isLaunchingApp: Bool,
    isPointerHovering: Bool,
    isDragging: Bool,
    isButtonPressing: Bool,
    isSceneActive: Bool
  ) -> Bool {
    isCollapsed
      || activePopover != .none
      || isNativeMenuPresented
      || isDrawerPresented
      || isKeyboardVisible
      || isLaunchingApp
      || isPointerHovering
      || isDragging
      || isButtonPressing
      || !isSceneActive
  }
}

@MainActor
private final class PadFloatingRailRuntimeCoordinator {
  var isMounted: Bool = false
  var suppressNextGrabberTap: Bool = false
  var autoCollapseTask: Task<Void, Never>?
  var autoCollapseGeneration: UInt64 = 0
  var pendingBindingSyncGeneration: UInt64 = 0
  var pendingBindingSync: (@MainActor () -> Void)?

  func cancelAutoCollapseTimer() {
    autoCollapseGeneration &+= 1
    autoCollapseTask?.cancel()
    autoCollapseTask = nil
  }

  func cancelPendingBindingSync() {
    pendingBindingSyncGeneration &+= 1
    pendingBindingSync = nil
  }

  func cancelAll() {
    cancelAutoCollapseTimer()
    cancelPendingBindingSync()
    suppressNextGrabberTap = false
  }
}

private struct PadRailPressTrackingButtonStyle: ButtonStyle {
  let pressedScale: CGFloat
  let pressedOpacity: Double
  let onPressingChanged: @MainActor (Bool) -> Void

  func makeBody(configuration: Configuration) -> some View {
    PressBody(
      configuration: configuration,
      pressedScale: pressedScale,
      pressedOpacity: pressedOpacity,
      onPressingChanged: onPressingChanged
    )
  }

  private struct PressBody: View {
    let configuration: Configuration
    let pressedScale: CGFloat
    let pressedOpacity: Double
    let onPressingChanged: @MainActor (Bool) -> Void

    var body: some View {
      configuration.label
        .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
        .opacity(configuration.isPressed ? pressedOpacity : 1.0)
        .animation(VeilMotion.micro, value: configuration.isPressed)
        .onChange(of: configuration.isPressed) { _, isPressed in
          onPressingChanged(isPressed)
        }
        .onDisappear {
          onPressingChanged(false)
        }
    }
  }
}

private extension View {
  func reportConditionalHUDInteractiveRect(
    _ group: HUDInteractiveRectEntry.Group,
    isActive: Bool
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

/// iPad-only right-edge collapsible Liquid Glass floating rail + leftward morphed popovers.
/// Unifies Library, Frontmost App Menu Bar, optional Touch Bar (`操作`), Keyboard, and Control Center (`•••`)
/// into one compact single-side capsule so the remote Mac canvas fills 100% of the available screen without side bars.
public struct PadFloatingRailView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase

  public let session: PinnaceSessionClient
  @Bindable public var settings: AppSettings
  @Binding public var activePopover: SessionBottomPopover
  @Binding public var controlCenterSubpage: ControlCenterSubpage
  @Binding public var menuNavState: MenuBarNavigationState
  @Binding public var isKeyboardVisible: Bool
  @Binding public var isNativeMenuPresented: Bool
  @Binding public var isCollapsed: Bool
  public let popoverMorphNamespace: Namespace.ID
  public let videoDimensions: CGSize
  public let screenWidth: CGFloat
  public let screenHeight: CGFloat
  public let safeAreaTop: CGFloat
  public let safeAreaBottom: CGFloat
  public let safeAreaLeading: CGFloat
  public let safeAreaTrailing: CGFloat
  public let showsTouchBar: Bool
  public let isLaunchingApp: Bool
  public let isDrawerPresented: Bool
  public let isTrailingDrawerAxis: Bool
  public let isLandscapeSearchActive: Bool
  public let hasDrawerSearchText: Bool
  public let onSwitchInteractionMode: (InteractionMode) -> Void
  public let onOpenLibrary: () -> Void
  public let onToggleLandscapeSearch: () -> Void
  public let onDismissDrawerSearchKeyboard: () -> Void
  public let onOpenClipboard: () -> Void
  public let onOpenSettings: () -> Void
  public let onOpenDiagnostics: () -> Void
  public let onRequestScreenSize: (DisplayPreset) -> Void
  public let isExternalDisplayOutputting: Bool
  public let onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)?
  public let onWillDisconnect: (() -> Void)?
  public let onPopoverRectChanged: (CGRect) -> Void
  public let onMoreButtonRectChanged: ((CGRect) -> Void)?

  @State private var isVisuallyCollapsed: Bool
  @State private var collapseDragOffsetX: CGFloat = 0
  @State private var expandDragOffsetX: CGFloat = 0
  @State private var isCollapsingSwipeActive: Bool = false
  @State private var isExpandingSwipeActive: Bool = false
  @State private var isGrabberHovered: Bool = false
  @State private var isCapsuleHovered: Bool = false
  @State private var pressedButtons: Set<String> = []
  @State private var coordinator = PadFloatingRailRuntimeCoordinator()

  private let dockGlassTint = Color(white: 0.24, opacity: 0.50)
  private let dockCharcoalWash = Color(white: 0.16, opacity: 0.34)
  private let activeAccentColor = Color(red: 0.42, green: 0.74, blue: 1.0)

  public init(
    session: PinnaceSessionClient,
    settings: AppSettings,
    activePopover: Binding<SessionBottomPopover>,
    controlCenterSubpage: Binding<ControlCenterSubpage>,
    menuNavState: Binding<MenuBarNavigationState>,
    isKeyboardVisible: Binding<Bool>,
    isNativeMenuPresented: Binding<Bool>,
    isCollapsed: Binding<Bool>,
    popoverMorphNamespace: Namespace.ID,
    videoDimensions: CGSize,
    screenWidth: CGFloat,
    screenHeight: CGFloat,
    safeAreaTop: CGFloat,
    safeAreaBottom: CGFloat,
    safeAreaLeading: CGFloat,
    safeAreaTrailing: CGFloat,
    showsTouchBar: Bool,
    isLaunchingApp: Bool,
    isDrawerPresented: Bool,
    isTrailingDrawerAxis: Bool,
    isLandscapeSearchActive: Bool,
    hasDrawerSearchText: Bool,
    onSwitchInteractionMode: @escaping (InteractionMode) -> Void,
    onOpenLibrary: @escaping () -> Void,
    onToggleLandscapeSearch: @escaping () -> Void,
    onDismissDrawerSearchKeyboard: @escaping () -> Void,
    onOpenClipboard: @escaping () -> Void,
    onOpenSettings: @escaping () -> Void,
    onOpenDiagnostics: @escaping () -> Void,
    onRequestScreenSize: @escaping (DisplayPreset) -> Void,
    isExternalDisplayOutputting: Bool = false,
    onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)? = nil,
    onWillDisconnect: (() -> Void)? = nil,
    onPopoverRectChanged: @escaping (CGRect) -> Void,
    onMoreButtonRectChanged: ((CGRect) -> Void)? = nil
  ) {
    self.session = session
    self._settings = Bindable(wrappedValue: settings)
    self._activePopover = activePopover
    self._controlCenterSubpage = controlCenterSubpage
    self._menuNavState = menuNavState
    self._isKeyboardVisible = isKeyboardVisible
    self._isNativeMenuPresented = isNativeMenuPresented
    self._isCollapsed = isCollapsed
    self.popoverMorphNamespace = popoverMorphNamespace
    self.videoDimensions = videoDimensions
    self.screenWidth = screenWidth
    self.screenHeight = screenHeight
    self.safeAreaTop = safeAreaTop
    self.safeAreaBottom = safeAreaBottom
    self.safeAreaLeading = safeAreaLeading
    self.safeAreaTrailing = safeAreaTrailing
    self.showsTouchBar = showsTouchBar
    self.isLaunchingApp = isLaunchingApp
    self.isDrawerPresented = isDrawerPresented
    self.isTrailingDrawerAxis = isTrailingDrawerAxis
    self.isLandscapeSearchActive = isLandscapeSearchActive
    self.hasDrawerSearchText = hasDrawerSearchText
    self.onSwitchInteractionMode = onSwitchInteractionMode
    self.onOpenLibrary = onOpenLibrary
    self.onToggleLandscapeSearch = onToggleLandscapeSearch
    self.onDismissDrawerSearchKeyboard = onDismissDrawerSearchKeyboard
    self.onOpenClipboard = onOpenClipboard
    self.onOpenSettings = onOpenSettings
    self.onOpenDiagnostics = onOpenDiagnostics
    self.onRequestScreenSize = onRequestScreenSize
    self.isExternalDisplayOutputting = isExternalDisplayOutputting
    self.onSwitchBuiltInDesktopMode = onSwitchBuiltInDesktopMode
    self.onWillDisconnect = onWillDisconnect
    self.onPopoverRectChanged = onPopoverRectChanged
    self.onMoreButtonRectChanged = onMoreButtonRectChanged
    self._isVisuallyCollapsed = State(initialValue: isCollapsed.wrappedValue)
  }

  private var expandAnimation: Animation {
    .smooth(duration: reduceMotion ? 0.16 : 0.30, extraBounce: 0)
  }

  private var collapseAnimation: Animation {
    .smooth(duration: reduceMotion ? 0.14 : 0.24, extraBounce: 0)
  }

  private var railTransitionAnimation: Animation {
    isVisuallyCollapsed ? collapseAnimation : expandAnimation
  }

  private var isAutoCollapseSuspended: Bool {
    PadFloatingRailAutoCollapsePolicy.shouldSuspendAutoCollapse(
      isCollapsed: isVisuallyCollapsed,
      activePopover: activePopover,
      isNativeMenuPresented: isNativeMenuPresented,
      isDrawerPresented: isDrawerPresented,
      isKeyboardVisible: isKeyboardVisible,
      isLaunchingApp: isLaunchingApp,
      isPointerHovering: isCapsuleHovered,
      isDragging: isCollapsingSwipeActive || isExpandingSwipeActive,
      isButtonPressing: !pressedButtons.isEmpty,
      isSceneActive: scenePhase == .active
    )
  }

  public var body: some View {
    let topMargin = max(12, safeAreaTop + 8)
    let bottomMargin = max(16, safeAreaBottom + 8)

    ZStack {
      if isDrawerPresented && isTrailingDrawerAxis {
        trailingDrawerRailLayer(topMargin: topMargin, bottomMargin: bottomMargin)
          .transition(.opacity)
      } else if !isDrawerPresented {
        sessionFloatingRailLayer(topMargin: topMargin, bottomMargin: bottomMargin)
          .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .animation(VeilMotion.control, value: isDrawerPresented)
    .environment(\.layoutDirection, .leftToRight)
    .onAppear {
      coordinator.isMounted = true
      if isVisuallyCollapsed != isCollapsed {
        isVisuallyCollapsed = isCollapsed
      }
      rescheduleAutoCollapseTimer()
    }
    .onDisappear {
      coordinator.isMounted = false
      coordinator.cancelAll()
      pressedButtons.removeAll()
      isCapsuleHovered = false
      isGrabberHovered = false
      isCollapsingSwipeActive = false
      isExpandingSwipeActive = false
      collapseDragOffsetX = 0
      expandDragOffsetX = 0
    }
    .onChange(of: isCollapsed) { _, newValue in
      if newValue != isVisuallyCollapsed {
        withAnimation(newValue ? collapseAnimation : expandAnimation) {
          isVisuallyCollapsed = newValue
          collapseDragOffsetX = 0
          expandDragOffsetX = 0
          isCollapsingSwipeActive = false
          isExpandingSwipeActive = false
        }
      }
      if newValue {
        isCapsuleHovered = false
        pressedButtons.removeAll()
      } else {
        isGrabberHovered = false
      }
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: isVisuallyCollapsed) { _, _ in
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: activePopover) { _, newValue in
      if newValue != .none && isVisuallyCollapsed && !isDrawerPresented {
        setCollapsed(false, animated: true)
      }
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: isNativeMenuPresented) { _, _ in
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: isDrawerPresented) { _, presented in
      if presented {
        pressedButtons.removeAll()
        isCapsuleHovered = false
        isGrabberHovered = false
        isCollapsingSwipeActive = false
        isExpandingSwipeActive = false
        collapseDragOffsetX = 0
        expandDragOffsetX = 0
      }
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: isKeyboardVisible) { _, _ in
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: isLaunchingApp) { _, _ in
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: isCapsuleHovered) { _, _ in
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: isCollapsingSwipeActive) { _, _ in
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: isExpandingSwipeActive) { _, _ in
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: pressedButtons.isEmpty) { _, _ in
      rescheduleAutoCollapseTimer()
    }
    .onChange(of: scenePhase) { _, _ in
      rescheduleAutoCollapseTimer()
    }
  }

  private func setCollapsed(_ collapsed: Bool, animated: Bool) {
    if collapsed {
      coordinator.cancelAutoCollapseTimer()
      isCapsuleHovered = false
      pressedButtons.removeAll()
    } else {
      isGrabberHovered = false
    }

    let applyVisualChange = {
      isVisuallyCollapsed = collapsed
      collapseDragOffsetX = 0
      expandDragOffsetX = 0
      isCollapsingSwipeActive = false
      isExpandingSwipeActive = false
      if collapsed && activePopover != .none {
        activePopover = .none
      }
    }

    if animated {
      withAnimation(collapsed ? collapseAnimation : expandAnimation) {
        applyVisualChange()
      }
    } else {
      applyVisualChange()
    }

    // Commit frame 0 of the local spring animation before syncing @AppStorage through SessionContainerView,
    // preventing PassthroughHUDHostingController's rootView replacement from stripping the animation transaction.
    coordinator.pendingBindingSyncGeneration &+= 1
    let syncGen = coordinator.pendingBindingSyncGeneration
    let collapsedBinding = _isCollapsed
    let coordinatorRef = coordinator
    coordinatorRef.pendingBindingSync = {
      if collapsedBinding.wrappedValue != collapsed {
        collapsedBinding.wrappedValue = collapsed
      }
    }
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        guard coordinatorRef.isMounted,
              coordinatorRef.pendingBindingSyncGeneration == syncGen
        else {
          return
        }
        let sync = coordinatorRef.pendingBindingSync
        coordinatorRef.pendingBindingSync = nil
        sync?()
      }
    }

    if !collapsed {
      rescheduleAutoCollapseTimer()
    }
  }

  private func rescheduleAutoCollapseTimer() {
    coordinator.cancelAutoCollapseTimer()
    guard coordinator.isMounted, !isAutoCollapseSuspended else { return }

    let generation = coordinator.autoCollapseGeneration
    let coordinatorRef = coordinator
    coordinator.autoCollapseTask = Task { @MainActor in
      try? await Task.sleep(for: PadFloatingRailAutoCollapsePolicy.idleTimeout)
      guard !Task.isCancelled,
            coordinatorRef.isMounted,
            coordinatorRef.autoCollapseGeneration == generation,
            !isAutoCollapseSuspended
      else {
        return
      }
      coordinatorRef.autoCollapseTask = nil
      setCollapsed(true, animated: true)
    }
  }

  private func setButtonPressed(_ id: String, isPressed: Bool) {
    if isPressed {
      pressedButtons.insert(id)
    } else if pressedButtons.contains(id) {
      pressedButtons.remove(id)
    }
  }

  // MARK: - Branch 1: `.trailing` App Library Drawer Rail (`×` / `🔍` / `•••`)

  @ViewBuilder
  private func trailingDrawerRailLayer(topMargin: CGFloat, bottomMargin: CGFloat) -> some View {
    let rightRail = SessionBottomBarLayout.rightRailGeometry(
      screenHeight: screenHeight,
      showsTouchBar: false,
      trailingCutoutInset: 0
    )
    let popoverTrailingInset = SessionBottomBarLayout.landscapePopoverTrailingInset(forTrailingCutoutInset: 0)
    let leadingClearance = max(12, safeAreaLeading + 12)
    let maxCCWidth = SessionBottomBarLayout.controlCenterWidth(
      containerWidth: min(402, max(248, screenWidth - popoverTrailingInset - leadingClearance))
    )
    let maxPopoverHeight = ControlCenterLayout.landscapeMaxPanelHeight(
      screenHeight: screenHeight,
      topMargin: topMargin,
      bottomMargin: bottomMargin
    )
    let anchorCenterY = rightRail.buttonCenterY(at: max(0, rightRail.buttonCount - 1))
    let diameter = rightRail.buttonDiameter

    SystemGlassContainer(spacing: SessionBottomBarLayout.glassContainerSpacing) {
      ZStack {
        if activePopover == .controlCenter {
          LandscapeRailAnchoredPopoverLayout(
            anchorCenterY: anchorCenterY,
            trailingInset: popoverTrailingInset,
            leadingClearance: leadingClearance,
            topMargin: topMargin,
            bottomMargin: bottomMargin,
            maxPopoverHeight: maxPopoverHeight
          ) {
            SessionControlCenterPopoverView(
              session: session,
              settings: settings,
              subpage: $controlCenterSubpage,
              isKeyboardVisible: $isKeyboardVisible,
              videoDimensions: videoDimensions,
              panelWidth: min(maxCCWidth, max(220, screenWidth - popoverTrailingInset - leadingClearance)),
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
              isExternalDisplayOutputting: isExternalDisplayOutputting,
              onSwitchBuiltInDesktopMode: onSwitchBuiltInDesktopMode
            )
            .systemGlassMorph(id: "controlCenterMorph", in: popoverMorphNamespace, fallbackTransitionAnchor: .trailing)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
              onPopoverRectChanged(rect)
            }
          }
        }

        HStack(spacing: 0) {
          Spacer(minLength: 0)

          VStack(spacing: rightRail.spacing) {
            Button {
              HapticFeedback.shared.impact(.light)
              if activePopover != .none {
                withAnimation(VeilMotion.dismiss) {
                  activePopover = .none
                }
              }
              onOpenLibrary()
            } label: {
              Image(systemName: "xmark")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: diameter, height: diameter)
                .background(dockCharcoalWash, in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.veilControl)
            .systemGlassCircle(interactive: true, tint: dockGlassTint)
            .accessibilityIdentifier("landscapeDrawerCloseButton")
            .accessibilityLabel("关闭资源库")

            let isSearchActive = isLandscapeSearchActive || hasDrawerSearchText
            Button {
              HapticFeedback.shared.impact(.light)
              if activePopover != .none {
                withAnimation(VeilMotion.dismiss) {
                  activePopover = .none
                }
              }
              onToggleLandscapeSearch()
            } label: {
              Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isSearchActive ? activeAccentColor : Color.white)
                .animation(VeilMotion.control, value: isSearchActive)
                .frame(width: diameter, height: diameter)
                .background(dockCharcoalWash, in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.veilControl)
            .systemGlassCircle(interactive: true, tint: dockGlassTint)
            .accessibilityIdentifier("landscapeDrawerSearchButton")
            .accessibilityLabel("搜索应用和窗口")

            ZStack {
              Color.clear
                .frame(width: diameter, height: diameter)
                .allowsHitTesting(false)

              if activePopover != .controlCenter {
                drawerMoreCircleButton(diameter: diameter)
                  .systemGlassMorph(id: "controlCenterMorph", in: popoverMorphNamespace)
              }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
              if rect.width > 1, rect.height > 1 {
                onMoreButtonRectChanged?(rect)
              }
            }
          }
          .reportHUDInteractiveRect(.trailingRail)
          .padding(.trailing, rightRail.edgeMargin)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func drawerMoreCircleButton(diameter: CGFloat) -> some View {
    let isExpanded = activePopover == .controlCenter

    return Button {
      HapticFeedback.shared.impact(.light)
      let next = SessionBottomBarLayout.nextPopover(current: activePopover, tapped: .controlCenter)
      if next == .controlCenter {
        controlCenterSubpage = .root
        onDismissDrawerSearchKeyboard()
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
    .accessibilityIdentifier("landscapeDrawerMoreButton")
    .accessibilityLabel("控制中心")
  }

  // MARK: - Branch 2: Single-Side Collapsible Floating Capsule & Leftward Popovers

  @ViewBuilder
  private func sessionFloatingRailLayer(topMargin: CGFloat, bottomMargin: CGFloat) -> some View {
    let trailingPad = PadFloatingRailLayout.trailingMargin(safeAreaTrailing: safeAreaTrailing)
    let popoverTrailingInset = PadFloatingRailLayout.popoverTrailingInset(safeAreaTrailing: safeAreaTrailing)
    let leadingClearance = max(12, safeAreaLeading + 12)
    let maxAvailableHorizontal = max(220, screenWidth - popoverTrailingInset - leadingClearance)
    let anchorCenterY = PadFloatingRailLayout.slotCenterY(
      for: activePopover,
      screenHeight: screenHeight,
      showsTouchBar: showsTouchBar,
      topMargin: topMargin,
      bottomMargin: bottomMargin
    )
    let maxPopoverHeight: CGFloat = switch activePopover {
    case .controlCenter:
      ControlCenterLayout.landscapeMaxPanelHeight(
        screenHeight: screenHeight,
        topMargin: topMargin,
        bottomMargin: bottomMargin
      )
    case .touchBar:
      SessionBottomBarLayout.landscapeTouchBarMaxHeight(
        screenHeight: screenHeight,
        topMargin: topMargin,
        bottomMargin: bottomMargin
      )
    case .none, .menuBar:
      min(540, max(220, screenHeight - topMargin - bottomMargin))
    }
    let ccPanelWidth = SessionBottomBarLayout.controlCenterWidth(
      containerWidth: min(402, maxAvailableHorizontal)
    )

    let expandedHiddenOffsetX: CGFloat = reduceMotion ? 18 : (PadFloatingRailLayout.capsuleWidth + trailingPad + 12)
    let expandedHiddenScaleX: CGFloat = reduceMotion ? 0.94 : 0.86
    let expandedHiddenScaleY: CGFloat = reduceMotion ? 0.90 : 0.72
    let grabberHiddenOffsetX: CGFloat = reduceMotion ? 6 : 14
    let grabberHiddenScaleX: CGFloat = reduceMotion ? 0.86 : 0.65
    let grabberHiddenScaleY: CGFloat = reduceMotion ? 0.90 : 0.74

    let collapseDragProgress = isVisuallyCollapsed ? 0 : min(1, max(0, collapseDragOffsetX / 52))
    let expandDragProgress = isVisuallyCollapsed ? min(1, max(0, -expandDragOffsetX / 34)) : 0

    let capsuleOffsetX: CGFloat = if isVisuallyCollapsed {
      expandedHiddenOffsetX * (1.0 - 0.48 * expandDragProgress)
    } else {
      collapseDragOffsetX
    }
    let capsuleScaleX: CGFloat = if isVisuallyCollapsed {
      expandedHiddenScaleX + (1.0 - expandedHiddenScaleX) * 0.48 * expandDragProgress
    } else {
      1.0 - (1.0 - expandedHiddenScaleX) * collapseDragProgress * 0.45
    }
    let capsuleScaleY: CGFloat = if isVisuallyCollapsed {
      expandedHiddenScaleY + (1.0 - expandedHiddenScaleY) * 0.48 * expandDragProgress
    } else {
      1.0 - (1.0 - expandedHiddenScaleY) * collapseDragProgress * 0.35
    }
    let capsuleOpacity: Double = if isVisuallyCollapsed {
      0.60 * expandDragProgress
    } else {
      1.0 - 0.25 * collapseDragProgress
    }

    let grabberOffsetX: CGFloat = if isVisuallyCollapsed {
      expandDragOffsetX * 0.55
    } else {
      grabberHiddenOffsetX * (1.0 - 0.65 * collapseDragProgress)
    }
    let grabberScaleX: CGFloat = if isVisuallyCollapsed {
      1.0 - 0.16 * expandDragProgress
    } else {
      grabberHiddenScaleX + (1.0 - grabberHiddenScaleX) * 0.65 * collapseDragProgress
    }
    let grabberScaleY: CGFloat = if isVisuallyCollapsed {
      1.0 - 0.12 * expandDragProgress
    } else {
      grabberHiddenScaleY + (1.0 - grabberHiddenScaleY) * 0.65 * collapseDragProgress
    }
    let grabberOpacity: Double = if isVisuallyCollapsed {
      1.0 - 0.40 * expandDragProgress
    } else {
      0.45 * collapseDragProgress
    }

    ZStack {
      SystemGlassContainer(spacing: SessionBottomBarLayout.glassContainerSpacing) {
        ZStack {
          if !isVisuallyCollapsed && activePopover != .none {
            LandscapeRailAnchoredPopoverLayout(
              anchorCenterY: anchorCenterY,
              trailingInset: popoverTrailingInset,
              leadingClearance: leadingClearance,
              topMargin: topMargin,
              bottomMargin: bottomMargin,
              maxPopoverHeight: maxPopoverHeight
            ) {
              floatingRailPopoverContent(
                maxAvailableHorizontal: maxAvailableHorizontal,
                maxPopoverHeight: maxPopoverHeight,
                ccPanelWidth: ccPanelWidth
              )
            }
            .animation(VeilMotion.panel, value: anchorCenterY)
          }

          HStack(spacing: 0) {
            Spacer(minLength: 0)

            padExpandedFloatingCapsule(
              trailingPad: trailingPad,
              offsetX: capsuleOffsetX,
              scaleX: capsuleScaleX,
              scaleY: capsuleScaleY,
              opacity: capsuleOpacity
            )
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }

      HStack(spacing: 0) {
        Spacer(minLength: 0)

        padCollapsedEdgeGrabber(
          offsetX: grabberOffsetX,
          scaleX: grabberScaleX,
          scaleY: grabberScaleY,
          opacity: grabberOpacity
        )
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private func floatingRailPopoverContent(
    maxAvailableHorizontal: CGFloat,
    maxPopoverHeight: CGFloat,
    ccPanelWidth: CGFloat
  ) -> some View {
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
      .transition(.opacity.combined(with: .scale(0.92, anchor: .trailing)))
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
        .transition(.opacity.combined(with: .scale(0.92, anchor: .trailing)))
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
        isExternalDisplayOutputting: isExternalDisplayOutputting,
        onSwitchBuiltInDesktopMode: onSwitchBuiltInDesktopMode
      )
      .systemGlassMorph(id: "controlCenterMorph", in: popoverMorphNamespace, fallbackTransitionAnchor: .trailing)
      .transition(.opacity.combined(with: .scale(0.92, anchor: .trailing)))
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
        onPopoverRectChanged(rect)
      }
    }
  }

  private func padCollapsedEdgeGrabber(
    offsetX: CGFloat,
    scaleX: CGFloat,
    scaleY: CGFloat,
    opacity: Double
  ) -> some View {
    let trailingPad = max(PadFloatingRailLayout.collapsedEdgeMargin, safeAreaTrailing)

    return Button {
      if coordinator.suppressNextGrabberTap {
        coordinator.suppressNextGrabberTap = false
        return
      }
      guard isVisuallyCollapsed else { return }
      HapticFeedback.shared.impact(.light)
      setCollapsed(false, animated: true)
    } label: {
      HStack(spacing: 0) {
        Spacer(minLength: 0)

        Capsule()
          .fill(Color(white: 0.16, opacity: 0.28))
          .frame(
            width: PadFloatingRailLayout.collapsedPillWidth,
            height: PadFloatingRailLayout.collapsedPillHeight
          )
          .overlay {
            Capsule()
              .fill(Color.white.opacity(isGrabberHovered ? 0.88 : 0.58))
              .frame(width: 3, height: 22)
          }
          .systemGlassCapsule(interactive: true, tint: Color(white: 0.22, opacity: 0.36))
          .padding(.trailing, trailingPad)
      }
      .frame(
        width: PadFloatingRailLayout.collapsedHitWidth + trailingPad,
        height: PadFloatingRailLayout.collapsedHitHeight
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.veilControl)
    .onHover { hovering in
      withAnimation(VeilMotion.micro) {
        isGrabberHovered = hovering && isVisuallyCollapsed
      }
    }
    .reportConditionalHUDInteractiveRect(.trailingRail, isActive: isVisuallyCollapsed)
    .scaleEffect(x: scaleX, y: scaleY, anchor: .trailing)
    .offset(x: offsetX)
    .opacity(opacity)
    .animation(railTransitionAnimation, value: isVisuallyCollapsed)
    .simultaneousGesture(
      DragGesture(minimumDistance: 8, coordinateSpace: .global)
        .onChanged { value in
          guard isVisuallyCollapsed else { return }
          let t = value.translation
          if -t.width > abs(t.height) * 1.15 && t.width < 0 {
            isExpandingSwipeActive = true
            coordinator.suppressNextGrabberTap = true
            expandDragOffsetX = -PadFloatingRailLayout.rubberBandOffset(-t.width, limit: 44)
          } else if isExpandingSwipeActive && t.width >= 0 {
            expandDragOffsetX = 0
          }
        }
        .onEnded { value in
          guard isVisuallyCollapsed else { return }
          let wasActive = isExpandingSwipeActive
          isExpandingSwipeActive = false
          let t = value.translation
          let predictedW = value.predictedEndTranslation.width
          if wasActive, (t.width <= -18 || predictedW <= -40) {
            HapticFeedback.shared.impact(.light)
            setCollapsed(false, animated: true)
          } else {
            withAnimation(collapseAnimation) {
              expandDragOffsetX = 0
            }
          }
          let coordinatorRef = coordinator
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              guard coordinatorRef.isMounted else { return }
              coordinatorRef.suppressNextGrabberTap = false
            }
          }
        }
    )
    .allowsHitTesting(isVisuallyCollapsed)
    .accessibilityHidden(!isVisuallyCollapsed)
    .accessibilityIdentifier("padRailExpandGrabber")
    .accessibilityLabel("展开侧边控制条")
  }

  private func padExpandedFloatingCapsule(
    trailingPad: CGFloat,
    offsetX: CGFloat,
    scaleX: CGFloat,
    scaleY: CGFloat,
    opacity: Double
  ) -> some View {
    let appInfo = session.currentAppDisplayInfo
    let hostKey = session.activeHostKey ?? ""
    let isMenuOpen = isNativeMenuPresented || activePopover == .menuBar
    let isTouchBarExpanded = activePopover == .touchBar
    let isControlCenterExpanded = activePopover == .controlCenter

    return VStack(spacing: PadFloatingRailLayout.buttonSpacing) {
      // 1. App 资源库
      Button {
        HapticFeedback.shared.impact(.light)
        if activePopover != .none {
          withAnimation(VeilMotion.dismiss) {
            activePopover = .none
          }
        }
        onOpenLibrary()
        rescheduleAutoCollapseTimer()
      } label: {
        ZStack {
          if isLaunchingApp {
            ProgressView()
              .controlSize(.mini)
              .tint(.white)
          } else {
            Image(systemName: "square.grid.2x2")
              .font(.system(size: 17, weight: .semibold))
              .foregroundStyle(Color.white)
          }
        }
        .frame(
          width: PadFloatingRailLayout.buttonWidth,
          height: PadFloatingRailLayout.buttonHeight
        )
        .contentShape(Rectangle())
      }
      .buttonStyle(
        PadRailPressTrackingButtonStyle(pressedScale: 0.96, pressedOpacity: 0.88) { isPressed in
          setButtonPressed("library", isPressed: isPressed)
        }
      )
      .accessibilityIdentifier("bottomBarLibraryButton")
      .accessibilityLabel("打开 App 资源库")

      // 2. 当前应用原生菜单栏
      ZStack {
        Group {
          if let appPath = appInfo.path, !appPath.isEmpty {
            CachedAppIconView(
              path: appPath,
              hostKey: hostKey,
              iconCache: session.iconCache,
              size: 24,
              cornerRadius: 6,
              fallbackGlyph: String(appInfo.name.prefix(1))
            )
            .overlay {
              if isMenuOpen {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .stroke(activeAccentColor, lineWidth: 1.5)
                  .frame(width: 26, height: 26)
              }
            }
          } else {
            Image(systemName: "menubar.rectangle")
              .font(.system(size: 16.5, weight: .semibold))
              .foregroundStyle(isMenuOpen ? activeAccentColor : Color.white)
          }
        }
        .animation(VeilMotion.control, value: isMenuOpen)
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
            rescheduleAutoCollapseTimer()
          },
          onMenuWillPresent: {
            if activePopover != .none {
              withAnimation(VeilMotion.dismiss) {
                activePopover = .none
              }
            }
            isNativeMenuPresented = true
          },
          onMenuDidEnd: {
            isNativeMenuPresented = false
            rescheduleAutoCollapseTimer()
          }
        )
      }
      .frame(
        width: PadFloatingRailLayout.buttonWidth,
        height: PadFloatingRailLayout.buttonHeight
      )
      .accessibilityLabel("当前应用菜单")

      // 3. Touch Bar（仅在宿主应用支持时显示）
      if showsTouchBar {
        Button {
          HapticFeedback.shared.impact(.light)
          let next = SessionBottomBarLayout.nextPopover(current: activePopover, tapped: .touchBar)
          withAnimation(next == .none ? VeilMotion.dismiss : VeilMotion.panel) {
            activePopover = next
          }
          rescheduleAutoCollapseTimer()
        } label: {
          Image(systemName: "slider.horizontal.below.rectangle")
            .font(.system(size: 16.5, weight: .semibold))
            .foregroundStyle(isTouchBarExpanded ? activeAccentColor : Color.white)
            .animation(VeilMotion.control, value: isTouchBarExpanded)
            .frame(
              width: PadFloatingRailLayout.buttonWidth,
              height: PadFloatingRailLayout.buttonHeight
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(
          PadRailPressTrackingButtonStyle(pressedScale: 0.96, pressedOpacity: 0.88) { isPressed in
            setButtonPressed("touchBar", isPressed: isPressed)
          }
        )
        .transition(.scale(scale: 0.82).combined(with: .opacity))
        .accessibilityIdentifier("bottomBarOpsButton")
        .accessibilityLabel("操作")
      }

      // 4. 键盘
      Button {
        HapticFeedback.shared.impact(.light)
        if activePopover != .none {
          withAnimation(VeilMotion.dismiss) {
            activePopover = .none
          }
        }
        isKeyboardVisible.toggle()
        rescheduleAutoCollapseTimer()
      } label: {
        Image(systemName: "keyboard")
          .font(.system(size: 16.5, weight: .semibold))
          .foregroundStyle(isKeyboardVisible ? activeAccentColor : Color.white)
          .animation(VeilMotion.control, value: isKeyboardVisible)
          .frame(
            width: PadFloatingRailLayout.buttonWidth,
            height: PadFloatingRailLayout.buttonHeight
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(
        PadRailPressTrackingButtonStyle(pressedScale: 0.96, pressedOpacity: 0.88) { isPressed in
          setButtonPressed("keyboard", isPressed: isPressed)
        }
      )
      .accessibilityIdentifier("padRailKeyboardButton")
      .accessibilityLabel("键盘")

      // 5. 控制中心（•••）
      Button {
        HapticFeedback.shared.impact(.light)
        let next = SessionBottomBarLayout.nextPopover(current: activePopover, tapped: .controlCenter)
        if next == .controlCenter {
          controlCenterSubpage = .root
        }
        withAnimation(next == .none ? VeilMotion.dismiss : VeilMotion.panel) {
          activePopover = next
        }
        rescheduleAutoCollapseTimer()
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 17, weight: .bold))
          .foregroundStyle(isControlCenterExpanded ? activeAccentColor : Color.white)
          .animation(VeilMotion.control, value: isControlCenterExpanded)
          .frame(
            width: PadFloatingRailLayout.buttonWidth,
            height: PadFloatingRailLayout.buttonHeight
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(
        PadRailPressTrackingButtonStyle(pressedScale: 0.96, pressedOpacity: 0.88) { isPressed in
          setButtonPressed("controlCenter", isPressed: isPressed)
        }
      )
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
        if !isVisuallyCollapsed, rect.width > 1, rect.height > 1 {
          onMoreButtonRectChanged?(rect)
        }
      }
      .accessibilityIdentifier("bottomBarMoreButton")
      .accessibilityLabel("控制中心")

      Rectangle()
        .fill(Color.white.opacity(0.14))
        .frame(width: 20, height: 0.5)
        .padding(.vertical, 2)

      // 6. 一键收起
      Button {
        HapticFeedback.shared.impact(.light)
        setCollapsed(true, animated: true)
      } label: {
        Image(systemName: "chevron.right")
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.74))
          .frame(
            width: PadFloatingRailLayout.buttonWidth,
            height: PadFloatingRailLayout.collapseButtonHeight
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(
        PadRailPressTrackingButtonStyle(pressedScale: 0.90, pressedOpacity: 0.78) { isPressed in
          setButtonPressed("collapse", isPressed: isPressed)
        }
      )
      .accessibilityIdentifier("padRailCollapseButton")
      .accessibilityLabel("收起侧边控制条")
    }
    .animation(VeilMotion.control, value: showsTouchBar)
    .padding(.vertical, PadFloatingRailLayout.capsuleVerticalPadding)
    .frame(width: PadFloatingRailLayout.capsuleWidth)
    .background(dockCharcoalWash, in: Capsule())
    .systemGlassCapsule(interactive: true, tint: dockGlassTint)
    .contentShape(Capsule())
    .onHover { hovering in
      isCapsuleHovered = hovering && !isVisuallyCollapsed
    }
    .reportConditionalHUDInteractiveRect(.trailingRail, isActive: !isVisuallyCollapsed)
    .scaleEffect(x: scaleX, y: scaleY, anchor: .trailing)
    .offset(x: offsetX)
    .opacity(opacity)
    .animation(railTransitionAnimation, value: isVisuallyCollapsed)
    .simultaneousGesture(
      DragGesture(minimumDistance: 12, coordinateSpace: .global)
        .onChanged { value in
          guard !isVisuallyCollapsed, !isNativeMenuPresented else { return }
          let t = value.translation
          if t.width > abs(t.height) * 1.2 && t.width > 0 {
            isCollapsingSwipeActive = true
            collapseDragOffsetX = PadFloatingRailLayout.rubberBandOffset(t.width, limit: 64)
          } else if isCollapsingSwipeActive && t.width <= 0 {
            collapseDragOffsetX = 0
          }
        }
        .onEnded { value in
          guard !isVisuallyCollapsed else { return }
          let wasActive = isCollapsingSwipeActive
          isCollapsingSwipeActive = false
          let t = value.translation
          let predictedW = value.predictedEndTranslation.width
          if wasActive, (t.width >= 24 || predictedW >= 48) {
            HapticFeedback.shared.impact(.light)
            setCollapsed(true, animated: true)
          } else {
            withAnimation(expandAnimation) {
              collapseDragOffsetX = 0
            }
            rescheduleAutoCollapseTimer()
          }
        }
    )
    .allowsHitTesting(!isVisuallyCollapsed)
    .accessibilityHidden(isVisuallyCollapsed)
    .padding(.trailing, trailingPad)
  }
}
