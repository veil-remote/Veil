import PinnaceProtocol
import SwiftUI
import UIKit

/// Subpage state inside the `•••` Control Center floating popover.
public enum ControlCenterSubpage: Equatable, Sendable {
  case root
  case connectionInfo
}

// MARK: - Touch Bar Dedicated Floating Popover (`操作`)

/// Floating Liquid Glass Touch Bar popover containing ONLY the frontmost Mac app's reported `TouchBarItem` controls.
/// - Portrait (`axis == .horizontal`): horizontal single-row bar above the bottom dock.
/// - Landscape (`axis == .vertical`): single-column vertical stack anchored beside the outer right rail (`操作` button)
///   with upright horizontal icon/text orientation and safe vertical scrolling when items overflow.
public struct SessionTouchBarPopoverView: View {
  public let items: [TouchBarItem]
  public let axis: Axis
  public let maxWidth: CGFloat
  public let maxHeight: CGFloat?
  public let onPressButton: ([Int]) -> Void
  public let onChangeSlider: ([Int], Double) -> Void

  public init(
    items: [TouchBarItem],
    axis: Axis = .horizontal,
    maxWidth: CGFloat,
    maxHeight: CGFloat? = nil,
    onPressButton: @escaping ([Int]) -> Void,
    onChangeSlider: @escaping ([Int], Double) -> Void
  ) {
    self.items = items
    self.axis = axis
    self.maxWidth = maxWidth
    self.maxHeight = maxHeight
    self.onPressButton = onPressButton
    self.onChangeSlider = onChangeSlider
  }

  public var body: some View {
    Group {
      switch axis {
      case .horizontal:
        let clampedMax = max(180, maxWidth)
        ViewThatFits(in: .horizontal) {
          touchBarItemsRow
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .fixedSize(horizontal: true, vertical: false)

          ScrollView(.horizontal, showsIndicators: false) {
            touchBarItemsRow
              .padding(.horizontal, 12)
              .padding(.vertical, 10)
          }
          .frame(maxWidth: clampedMax)
        }

      case .vertical:
        let clampedMaxWidth = max(140, maxWidth)
        let clampedMaxHeight = max(160, maxHeight ?? 360)
        let innerMaxWidth = max(120, clampedMaxWidth - 20)

        ViewThatFits(in: .vertical) {
          touchBarVerticalContent(maxWidth: innerMaxWidth)
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .fixedSize(horizontal: false, vertical: true)

          ScrollView(.vertical, showsIndicators: false) {
            touchBarVerticalContent(maxWidth: innerMaxWidth)
              .padding(.horizontal, 10)
              .padding(.vertical, 12)
          }
          .scrollBounceBehavior(.basedOnSize)
          .frame(maxWidth: clampedMaxWidth, maxHeight: clampedMaxHeight)
        }
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    .systemGlassPanel(cornerRadius: 22, tint: Color.black.opacity(0.34))
    .accessibilityIdentifier("touchBarPopover")
    .onAppear {
      HapticFeedback.shared.prepare()
    }
  }

  private var touchBarItemsRow: some View {
    HStack(spacing: 8) {
      ForEach(items) { item in
        switch item {
        case .buttons(let buttons):
          if buttons.count > 1 {
            segmentedClusterView(buttons)
          } else if let first = buttons.first {
            singleTouchBarButton(first)
          }

        case .scrubber(_, let scrubberItems):
          HStack(spacing: 6) {
            ForEach(scrubberItems) { btn in
              singleTouchBarButton(btn)
            }
          }

        case .slider(let slider):
          TouchBarFloatingSliderPill(slider: slider) { newValue in
            onChangeSlider(slider.path, newValue)
          }
        }
      }
    }
  }

  private func touchBarVerticalContent(maxWidth: CGFloat) -> some View {
    ViewThatFits(in: .horizontal) {
      touchBarVerticalColumn
        .fixedSize(horizontal: true, vertical: false)

      touchBarVerticalColumn
        .frame(maxWidth: maxWidth)
    }
  }

  private var touchBarVerticalColumn: some View {
    VStack(spacing: 8) {
      ForEach(items) { item in
        switch item {
        case .buttons(let buttons):
          if buttons.count > 1 {
            verticalSegmentedClusterView(buttons)
          } else if let first = buttons.first {
            singleTouchBarButton(first, fillsColumnWidth: true)
          }

        case .scrubber(_, let scrubberItems):
          VStack(spacing: 6) {
            ForEach(scrubberItems) { btn in
              singleTouchBarButton(btn, fillsColumnWidth: true)
            }
          }

        case .slider(let slider):
          TouchBarFloatingSliderPill(slider: slider, fillsColumnWidth: true) { newValue in
            onChangeSlider(slider.path, newValue)
          }
        }
      }
    }
  }

  private func segmentedClusterView(_ buttons: [TouchBarButton]) -> some View {
    HStack(spacing: 0) {
      ForEach(Array(buttons.enumerated()), id: \.element.id) { idx, btn in
        Button {
          HapticFeedback.shared.impact(.light)
          onPressButton(btn.path)
        } label: {
          touchBarButtonLabel(btn)
            .padding(.horizontal, 11)
            .frame(minHeight: 36)
            .background(
              btn.isSelected
                ? Color.white.opacity(0.24)
                : Color.clear
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(TouchBarSegmentButtonStyle())
        .disabled(!btn.isEnabled)

        if idx < buttons.count - 1 {
          Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 0.5, height: 20)
        }
      }
    }
    .background(Color.white.opacity(0.12), in: Capsule())
    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.6))
    .clipShape(Capsule())
  }

  private func verticalSegmentedClusterView(_ buttons: [TouchBarButton]) -> some View {
    let clusterShape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    return VStack(spacing: 0) {
      ForEach(Array(buttons.enumerated()), id: \.element.id) { idx, btn in
        Button {
          HapticFeedback.shared.impact(.light)
          onPressButton(btn.path)
        } label: {
          touchBarButtonLabel(btn)
            .padding(.horizontal, 12)
            .frame(minWidth: 40, maxWidth: .infinity, minHeight: 36)
            .background(
              btn.isSelected
                ? Color.white.opacity(0.24)
                : Color.clear
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(TouchBarSegmentButtonStyle())
        .disabled(!btn.isEnabled)

        if idx < buttons.count - 1 {
          Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(height: 0.5)
            .padding(.horizontal, 8)
        }
      }
    }
    .background(Color.white.opacity(0.12), in: clusterShape)
    .overlay(clusterShape.stroke(Color.white.opacity(0.18), lineWidth: 0.6))
    .clipShape(clusterShape)
  }

  private func singleTouchBarButton(_ btn: TouchBarButton, fillsColumnWidth: Bool = false) -> some View {
    Button {
      HapticFeedback.shared.impact(.light)
      onPressButton(btn.path)
    } label: {
      touchBarButtonLabel(btn)
        .padding(.horizontal, 12)
        .frame(
          minWidth: fillsColumnWidth ? 40 : nil,
          maxWidth: fillsColumnWidth ? .infinity : nil,
          minHeight: 36
        )
        .background(
          btn.isSelected
            ? Color.white.opacity(0.28)
            : Color.white.opacity(0.12),
          in: Capsule()
        )
        .overlay(
          Capsule()
            .stroke(Color.white.opacity(btn.isSelected ? 0.36 : 0.18), lineWidth: 0.6)
        )
        .contentShape(Capsule())
    }
    .buttonStyle(.veilControl)
    .disabled(!btn.isEnabled)
  }

  @ViewBuilder
  private func touchBarButtonLabel(_ btn: TouchBarButton) -> some View {
    HStack(spacing: 5) {
      if let rgb = btn.color {
        Circle()
          .fill(Self.colorFromRGB24(rgb))
          .frame(width: 12, height: 12)
          .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 0.6))
      }
      if let symbol = btn.symbol, !symbol.isEmpty {
        Image(systemName: symbol)
          .font(.system(size: 13.5, weight: .semibold))
      }
      if let title = btn.title, !title.isEmpty {
        Text(title)
          .font(.system(size: 13.5, weight: .medium))
          .lineLimit(1)
      }
    }
    .foregroundStyle(btn.isEnabled ? Color.white : Color.white.opacity(0.36))
  }

  private static func colorFromRGB24(_ rgb: UInt32) -> Color {
    let r = Double((rgb >> 16) & 0xFF) / 255.0
    let g = Double((rgb >> 8) & 0xFF) / 255.0
    let b = Double(rgb & 0xFF) / 255.0
    return Color(red: r, green: g, blue: b)
  }
}

private struct TouchBarSegmentButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(configuration.isPressed ? Color.white.opacity(0.14) : Color.clear)
      .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
      .opacity(configuration.isPressed ? 0.90 : 1.0)
      .animation(VeilMotion.micro, value: configuration.isPressed)
  }
}

private struct TouchBarFloatingSliderPill: View {
  let slider: TouchBarSlider
  let fillsColumnWidth: Bool
  let onChanged: (Double) -> Void

  @State private var value: Double

  init(slider: TouchBarSlider, fillsColumnWidth: Bool = false, onChanged: @escaping (Double) -> Void) {
    self.slider = slider
    self.fillsColumnWidth = fillsColumnWidth
    self.onChanged = onChanged
    self._value = State(initialValue: slider.value)
  }

  var body: some View {
    HStack(spacing: 7) {
      if let symbol = slider.symbol, !symbol.isEmpty {
        Image(systemName: symbol)
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.82))
      } else if let title = slider.title, !title.isEmpty {
        Text(title)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.82))
          .lineLimit(1)
      }

      Slider(value: $value, in: 0...1) { editing in
        if !editing {
          onChanged(value)
        }
      }
      .tint(.white)
      .frame(width: 112)
    }
    .padding(.horizontal, 12)
    .frame(
      minWidth: fillsColumnWidth ? 40 : nil,
      maxWidth: fillsColumnWidth ? .infinity : nil,
      minHeight: 36
    )
    .background(Color.white.opacity(0.12), in: Capsule())
    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.6))
    .disabled(!slider.isEnabled)
    .onChange(of: slider.value) { _, newVal in
      value = newVal
    }
  }
}

// MARK: - Compact `•••` Control Center Layout & Floating Popover (M5-8)

/// Exact M5-8 compact Control Center layout constants (`<= 300pt` width, `24pt` corner radius, `16pt` padding,
/// `4 × 56×56` quick toggle tiles, `36pt` mini performance telemetry pill, `38pt` disconnect row, `<= 55%` screen height).
public enum ControlCenterLayout {
  public static let maxPanelWidth: CGFloat = 300
  public static let cornerRadius: CGFloat = 24
  public static let contentPadding: CGFloat = 16
  public static let groupSpacing: CGFloat = 12

  public static let quickGridColumns: Int = 4
  public static let quickTileSize: CGFloat = 56
  public static let quickTileCornerRadius: CGFloat = 16
  public static let quickTileIconSize: CGFloat = 20
  public static let quickTileSpacing: CGFloat = 12
  public static let quickGridRowSpacing: CGFloat = 10
  public static let quickGridColumnSpacing: CGFloat = 10

  public static let performanceChartHeight: CGFloat = 44
  public static let compactTelemetryHeight: CGFloat = 36
  public static let actionRowHeight: CGFloat = 44
  public static let compactDisconnectRowHeight: CGFloat = 38
  public static let actionRowIconSize: CGFloat = 20

  public static let anchorSpacingToButton: CGFloat = 10
  public static let maxHeightScreenRatio: CGFloat = 0.55

  /// Neutral dark-charcoal Liquid Glass tint aligned with the `•••` button while preserving optical translucency and refraction.
  public static let glassTint = Color(white: 0.18, opacity: 0.28)

  /// Intrinsic compact panel width (`4 * 56 + 3 * 12 + 2 * 16 = 292pt <= 300pt`), clamped to narrow containers.
  public static var intrinsicGridPanelWidth: CGFloat {
    CGFloat(quickGridColumns) * quickTileSize
      + CGFloat(quickGridColumns - 1) * quickTileSpacing
      + contentPadding * 2
  }

  public static func resolvedPanelWidth(containerWidth: CGFloat) -> CGFloat {
    let target = min(maxPanelWidth, intrinsicGridPanelWidth)
    return min(target, max(248, containerWidth - 32))
  }

  public static func maxPanelHeight(screenHeight: CGFloat) -> CGFloat {
    max(180, floor(screenHeight * maxHeightScreenRatio))
  }

  public static func landscapeMaxPanelHeight(
    screenHeight: CGFloat,
    topMargin: CGFloat = 12,
    bottomMargin: CGFloat = 21
  ) -> CGFloat {
    max(220, floor(screenHeight - topMargin - bottomMargin))
  }
}

/// On-demand clipboard actions exposed inside the Control Center `剪贴板` quick tile menu (zero extra rows).
public enum ControlCenterClipboardAction: String, CaseIterable, Equatable, Sendable {
  case copy
  case paste
  case openClipboard

  public var title: String {
    switch self {
    case .copy: "复制 (⌘C)"
    case .paste: "粘贴 (⌘V)"
    case .openClipboard: "打开剪贴板…"
    }
  }

  public var symbolName: String {
    switch self {
    case .copy: "doc.on.doc"
    case .paste: "doc.on.clipboard"
    case .openClipboard: "list.clipboard"
    }
  }

  public var accessibilityIdentifier: String {
    switch self {
    case .copy: "ccClipboardCopyAction"
    case .paste: "ccClipboardPasteAction"
    case .openClipboard: "ccClipboardOpenSheetAction"
    }
  }

  public var keyCombo: (modifiers: [UInt32], keysym: UInt32)? {
    switch self {
    case .copy:
      ([Keysym.commandLeft], UInt32(UnicodeScalar("c").value))
    case .paste:
      ([Keysym.commandLeft], UInt32(UnicodeScalar("v").value))
    case .openClipboard:
      nil
    }
  }

  @MainActor
  public func perform(
    sendKeyCombo: ([UInt32], UInt32) -> Void,
    onDismiss: () -> Void,
    onOpenClipboard: () -> Void
  ) {
    HapticFeedback.shared.impact(.light)
    onDismiss()
    if let combo = keyCombo {
      sendKeyCombo(combo.modifiers, combo.keysym)
    } else {
      onOpenClipboard()
    }
  }
}

/// Compact floating Liquid Glass Control Center morphing directly from `•••` in both portrait and landscape.
/// Identical component whether opened over the live session canvas or over the App Library drawer at any detent.
public struct SessionControlCenterPopoverView: View {
  public let session: PinnaceSessionClient
  @Bindable public var settings: AppSettings
  @Binding public var subpage: ControlCenterSubpage
  @Binding public var isKeyboardVisible: Bool
  public let videoDimensions: CGSize
  public let panelWidth: CGFloat
  public let maxPanelHeight: CGFloat
  public let onSwitchInteractionMode: (InteractionMode) -> Void
  public let onOpenClipboard: () -> Void
  public let onOpenLibrary: () -> Void
  public let onOpenSettings: () -> Void
  public let onRequestScreenSize: (DisplayPreset) -> Void
  public let onWillDisconnect: (() -> Void)?
  public let onDismiss: () -> Void
  public let onRequestScreenshotShare: (() -> Void)?
  public let isExternalDisplayOutputting: Bool
  public let onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)?

  @Namespace private var subpageMorphNamespace
  @State private var pendingRestartConfirmation: ManagedServiceKind? = nil

  public init(
    session: PinnaceSessionClient,
    settings: AppSettings,
    subpage: Binding<ControlCenterSubpage>,
    isKeyboardVisible: Binding<Bool>,
    videoDimensions: CGSize,
    panelWidth: CGFloat = ControlCenterLayout.intrinsicGridPanelWidth,
    maxPanelHeight: CGFloat = 480,
    onSwitchInteractionMode: @escaping (InteractionMode) -> Void,
    onOpenClipboard: @escaping () -> Void,
    onOpenLibrary: @escaping () -> Void,
    onOpenSettings: @escaping () -> Void,
    onRequestScreenSize: @escaping (DisplayPreset) -> Void,
    onWillDisconnect: (() -> Void)? = nil,
    onDismiss: @escaping () -> Void,
    onRequestScreenshotShare: (() -> Void)? = nil,
    isExternalDisplayOutputting: Bool = false,
    onSwitchBuiltInDesktopMode: ((DesktopMode) -> Void)? = nil
  ) {
    self.session = session
    self.settings = settings
    self._subpage = subpage
    self._isKeyboardVisible = isKeyboardVisible
    self.videoDimensions = videoDimensions
    self.panelWidth = min(ControlCenterLayout.maxPanelWidth, panelWidth)
    self.maxPanelHeight = maxPanelHeight
    self.onSwitchInteractionMode = onSwitchInteractionMode
    self.onOpenClipboard = onOpenClipboard
    self.onOpenLibrary = onOpenLibrary
    self.onOpenSettings = onOpenSettings
    self.onRequestScreenSize = onRequestScreenSize
    self.onWillDisconnect = onWillDisconnect
    self.onDismiss = onDismiss
    self.onRequestScreenshotShare = onRequestScreenshotShare
    self.isExternalDisplayOutputting = isExternalDisplayOutputting
    self.onSwitchBuiltInDesktopMode = onSwitchBuiltInDesktopMode
  }

  public var body: some View {
    let clampedWidth = min(ControlCenterLayout.maxPanelWidth, max(248, panelWidth))
    let clampedHeight = max(160, maxPanelHeight)

    ViewThatFits(in: .vertical) {
      subpageBody
        .padding(ControlCenterLayout.contentPadding)
        .fixedSize(horizontal: false, vertical: true)

      ScrollView(showsIndicators: false) {
        subpageBody
          .padding(ControlCenterLayout.contentPadding)
      }
      .frame(maxHeight: clampedHeight)
    }
    .frame(width: clampedWidth)
    .animation(subpage == .root ? VeilMotion.dismiss : VeilMotion.panel, value: subpage)
    .clipShape(RoundedRectangle(cornerRadius: ControlCenterLayout.cornerRadius, style: .continuous))
    .systemGlassPanel(cornerRadius: ControlCenterLayout.cornerRadius, tint: ControlCenterLayout.glassTint)
    .accessibilityIdentifier("controlCenterPopover")
    .onAppear {
      HapticFeedback.shared.prepare()
    }
    .onChange(of: subpage) { _, newSubpage in
      if newSubpage != .connectionInfo {
        pendingRestartConfirmation = nil
      }
    }
    .onDisappear {
      pendingRestartConfirmation = nil
    }
  }

  @ViewBuilder
  private var subpageBody: some View {
    switch subpage {
    case .root:
      rootControlGridContent
        .transition(.asymmetric(
          insertion: .opacity.combined(with: .offset(x: -10)),
          removal: .opacity.combined(with: .offset(x: -10))
        ))
    case .connectionInfo:
      connectionInfoSecondaryContent
        .transition(.asymmetric(
          insertion: .opacity.combined(with: .offset(x: 12)),
          removal: .opacity.combined(with: .offset(x: 12))
        ))
    }
  }

  // MARK: - Root Compact Control Center Page

  private var rootControlGridContent: some View {
    let activeMode = settings.interactionMode(for: session.activeHostKey)
    let isZoomModified = settings.videoScaleMode == .aspectFit
    let routeSummary = session.routeSource?.displayName ?? "直连"
    let carrierText = session.carrier?.displayName ?? "QUIC"
    let displayRtt = session.streamQualityMonitor.displayRTTMs
    let rttText = displayRtt > 0 ? "\(displayRtt) ms" : "< 1 ms"
    let hostSummary = SessionHUDFormatting.compactHostName(session.hostInfo?.computerName ?? session.activeEndpoint?.host)
    let pipPresenter = PictureInPicturePresenter.shared

    let gridColumns = Array(
      repeating: GridItem(.flexible(), spacing: ControlCenterLayout.quickGridColumnSpacing),
      count: ControlCenterLayout.quickGridColumns
    )

    return VStack(spacing: 10) {
      // Group 1: Uniform 2×4 Rounded-Square Quick Control Icon Grid
      LazyVGrid(columns: gridColumns, spacing: ControlCenterLayout.quickGridRowSpacing) {
        // Row 1: Core session toggles & clipboard
        quickToggleSquareButton(
          accessibilityLabel: "自动键盘",
          accessibilityValue: settings.autoShowKeyboardOnTextInput ? "已开启" : "已关闭",
          systemImage: "keyboard.badge.ellipsis",
          isActive: settings.autoShowKeyboardOnTextInput,
          identifier: "ccAutoKeyboardToggle"
        ) {
          withAnimation(VeilMotion.control) {
            settings.autoShowKeyboardOnTextInput.toggle()
          }
        }

        quickToggleSquareButton(
          accessibilityLabel: "缩放画面",
          accessibilityValue: settings.videoScaleMode == .aspectFit ? "完整显示" : "铺满屏幕",
          systemImage: "plus.magnifyingglass",
          isActive: isZoomModified,
          identifier: "ccZoomScaleToggle"
        ) {
          withAnimation(VeilMotion.control) {
            settings.videoScaleMode = (settings.videoScaleMode == .aspectFill) ? .aspectFit : .aspectFill
          }
        }

        quickToggleSquareButton(
          accessibilityLabel: "操控方式",
          accessibilityValue: activeMode.title,
          systemImage: activeMode.symbolName,
          isActive: activeMode == .trackpad,
          identifier: "ccInteractionModeToggle"
        ) {
          withAnimation(VeilMotion.control) {
            onSwitchInteractionMode(activeMode.toggled)
          }
        }

        clipboardQuickMenuTile

        // Row 2: Connection Info, Keyboard, Mac Audio, Picture-in-Picture
        quickToggleSquareButton(
          accessibilityLabel: "连接信息",
          accessibilityValue: "\(routeSummary) · \(carrierText) · \(rttText)",
          systemImage: "info.circle",
          isActive: false,
          identifier: "ccConnectionInfoButton"
        ) {
          withAnimation(VeilMotion.panel) {
            subpage = .connectionInfo
          }
        }
        .matchedGeometryEffect(id: "ccInfoAnchor", in: subpageMorphNamespace, properties: .position)

        quickToggleSquareButton(
          accessibilityLabel: "唤起键盘",
          accessibilityValue: isKeyboardVisible ? "已开启" : "点击唤起",
          systemImage: "keyboard",
          isActive: isKeyboardVisible,
          identifier: "ccKeyboardToggle"
        ) {
          onDismiss()
          isKeyboardVisible.toggle()
        }

        quickToggleSquareButton(
          accessibilityLabel: "Mac 声音",
          accessibilityValue: session.audioMuted ? "已静音" : "正在播放",
          systemImage: session.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
          isActive: !session.audioMuted,
          identifier: "ccAudioPlaybackToggle"
        ) {
          withAnimation(VeilMotion.control) {
            session.setAudioMuted(!session.audioMuted)
          }
        }

        quickToggleSquareButton(
          accessibilityLabel: "画中画",
          accessibilityValue: pipPresenter.popoverDetailText,
          systemImage: pipPresenter.isActive ? "pip.exit" : "pip.enter",
          isActive: pipPresenter.isActive,
          isEnabled: pipPresenter.canStart || pipPresenter.isActive,
          identifier: "ccPictureInPictureButton"
        ) {
          onDismiss()
          if pipPresenter.isActive {
            pipPresenter.stop()
          } else {
            pipPresenter.start()
          }
        }
      }

      // Group 2: Compact Single-Row Route + Telemetry + Quality Menu (`● 直连 · 60 fps · 12M · 1 ms` + `自动 ⌄`)
      performanceCompactControl
        .matchedGeometryEffect(id: "ccTelemetryCapsule", in: subpageMorphNamespace, properties: .position)

      // Group 3: Single-row Host Mac Audio Mute Toggle (only when supported)
      if session.supportsHighFidelityAudio {
        muteHostAudioCompactRow
      }

      // Group 4: Compact Built-in Full Desktop Toggle + Screenshot Annotate & Share Row (shared 36pt height)
      desktopAndScreenshotCompactRow

      groupDivider
        .matchedGeometryEffect(id: "ccDivider", in: subpageMorphNamespace)

      // Group 4: Compact Destructive Action Row (`断开` + Host Summary)
      compactDisconnectRow(hostSummary: hostSummary)
    }
  }

  private var muteHostAudioCompactRow: some View {
    let pillShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    let muteHostSelection = Binding<Bool>(
      get: { settings.muteHostAudio },
      set: { newMuted in
        HapticFeedback.shared.impact(.light)
        withAnimation(VeilMotion.control) {
          settings.muteHostAudio = newMuted
        }
        _ = session.setAudioConfig(muteHostAudio: newMuted)
      }
    )

    return HStack(spacing: 8) {
      Image(systemName: settings.muteHostAudio ? "speaker.slash" : "speaker.wave.2")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.88))
        .contentTransition(.symbolEffect(.replace))

      Toggle(isOn: muteHostSelection) {
        Text("远程时静音 Mac")
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.92))
          .lineLimit(1)
      }
      .controlSize(.small)
      .tint(Color(red: 0.42, green: 0.74, blue: 1.0))
      .accessibilityIdentifier("ccMuteHostAudioToggle")
    }
    .padding(.horizontal, 12)
    .frame(maxWidth: .infinity)
    .frame(height: ControlCenterLayout.compactTelemetryHeight)
    .background(Color.white.opacity(0.08), in: pillShape)
    .clipShape(pillShape)
  }

  @ViewBuilder
  private var desktopAndScreenshotCompactRow: some View {
    if session.supportsFullDesktop && !isExternalDisplayOutputting {
      let pillShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
      let isFullDesktop = session.activeDesktopMode == .fullDesktop
      HStack(spacing: 8) {
        Button {
          HapticFeedback.shared.impact(.light)
          let nextMode: DesktopMode = isFullDesktop ? .singleApp : .fullDesktop
          onDismiss()
          onSwitchBuiltInDesktopMode?(nextMode)
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "desktopcomputer")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(isFullDesktop ? Color.white : Color.white.opacity(0.90))

            Text("完整桌面")
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(isFullDesktop ? Color.white : Color.white.opacity(0.92))
              .lineLimit(1)
          }
          .padding(.horizontal, 10)
          .frame(maxWidth: .infinity)
          .frame(height: ControlCenterLayout.compactTelemetryHeight)
          .background(
            isFullDesktop ? Color.accentColor.opacity(0.88) : Color.white.opacity(0.08),
            in: pillShape
          )
          .contentShape(pillShape)
        }
        .buttonStyle(.veilControl)
        .accessibilityLabel(isFullDesktop ? "切回单窗口" : "切换为完整桌面")
        .accessibilityValue(isFullDesktop ? "已开启" : "已关闭")
        .accessibilityIdentifier("ccDesktopModeToggle")

        Button {
          HapticFeedback.shared.impact(.light)
          onDismiss()
          if let onRequestScreenshotShare {
            onRequestScreenshotShare()
          } else {
            ScreenshotShareCoordinator.shared.requestCapture()
          }
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "viewfinder")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(Color.white.opacity(0.90))

            Text("截屏")
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.92))
              .lineLimit(1)
          }
          .padding(.horizontal, 12)
          .frame(maxWidth: .infinity)
          .frame(height: ControlCenterLayout.compactTelemetryHeight)
          .background(Color.white.opacity(0.08), in: pillShape)
          .contentShape(pillShape)
        }
        .buttonStyle(.veilControl)
        .accessibilityLabel("截屏分享")
        .accessibilityIdentifier("ccScreenshotShareButton")
      }
    } else {
      screenshotShareCompactButton
    }
  }

  private var screenshotShareCompactButton: some View {
    let pillShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    return Button {
      HapticFeedback.shared.impact(.light)
      onDismiss()
      if let onRequestScreenshotShare {
        onRequestScreenshotShare()
      } else {
        ScreenshotShareCoordinator.shared.requestCapture()
      }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "viewfinder")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.90))

        Text("截屏分享")
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.92))
          .lineLimit(1)

        Spacer(minLength: 4)

        Image(systemName: "square.and.arrow.up")
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.56))
      }
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity)
      .frame(height: ControlCenterLayout.compactTelemetryHeight)
      .background(Color.white.opacity(0.08), in: pillShape)
      .contentShape(pillShape)
    }
    .buttonStyle(.veilControl)
    .accessibilityLabel("截屏分享")
    .accessibilityIdentifier("ccScreenshotShareButton")
  }

  private var groupDivider: some View {
    Divider()
      .overlay(Color.white.opacity(0.10))
  }

  private var clipboardQuickMenuTile: some View {
    Menu {
      Section {
        clipboardMenuButton(.copy)
        clipboardMenuButton(.paste)
      }

      Section {
        clipboardMenuButton(.openClipboard)
      }
    } label: {
      ZStack {
        RoundedRectangle(cornerRadius: ControlCenterLayout.quickTileCornerRadius, style: .continuous)
          .fill(Color.white.opacity(0.14))

        Image(systemName: "doc.on.clipboard")
          .font(.system(size: ControlCenterLayout.quickTileIconSize, weight: .medium))
          .foregroundStyle(Color.white)
      }
      .frame(maxWidth: .infinity)
      .frame(height: ControlCenterLayout.quickTileSize)
      .contentShape(RoundedRectangle(cornerRadius: ControlCenterLayout.quickTileCornerRadius, style: .continuous))
    }
    .menuOrder(.fixed)
    .accessibilityLabel("剪贴板")
    .accessibilityValue("复制、粘贴或打开剪贴板")
    .accessibilityIdentifier("ccClipboardButton")
  }

  private func clipboardMenuButton(_ action: ControlCenterClipboardAction) -> some View {
    Button {
      action.perform(
        sendKeyCombo: { modifiers, keysym in
          session.sendKeyCombo(modifiers: modifiers, keysym: keysym)
        },
        onDismiss: onDismiss,
        onOpenClipboard: onOpenClipboard
      )
    } label: {
      Label(action.title, systemImage: action.symbolName)
    }
    .accessibilityIdentifier(action.accessibilityIdentifier)
  }

  private func quickToggleSquareButton(
    accessibilityLabel: String,
    accessibilityValue: String,
    systemImage: String,
    isActive: Bool,
    isEnabled: Bool = true,
    identifier: String,
    action: @escaping () -> Void
  ) -> some View {
    Button {
      HapticFeedback.shared.impact(.light)
      action()
    } label: {
      ZStack {
        RoundedRectangle(cornerRadius: ControlCenterLayout.quickTileCornerRadius, style: .continuous)
          .fill(isActive ? Color.white : Color.white.opacity(0.14))

        Image(systemName: systemImage)
          .font(.system(size: ControlCenterLayout.quickTileIconSize, weight: .medium))
          .foregroundStyle(isActive ? Color.black : Color.white)
          .contentTransition(.symbolEffect(.replace))
      }
      .frame(maxWidth: .infinity)
      .frame(height: ControlCenterLayout.quickTileSize)
      .animation(VeilMotion.control, value: isActive)
      .animation(VeilMotion.control, value: systemImage)
      .contentShape(RoundedRectangle(cornerRadius: ControlCenterLayout.quickTileCornerRadius, style: .continuous))
    }
    .buttonStyle(.veilControl)
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : 0.42)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityValue(accessibilityValue)
    .accessibilityIdentifier(identifier)
  }

  private var performanceCompactControl: some View {
    let monitor = session.streamQualityMonitor
    let routeLabel = session.routeSource?.displayName ?? "直连"
    let fpsValue = monitor.displayFPS
    let fpsText = fpsValue > 0 ? String(format: "%.0f fps", fpsValue) : "60 fps"
    let bitrateKbps = monitor.displayBitrateKbps
    let bitrateText: String = if bitrateKbps >= 1000 {
      String(format: "%.1fM", bitrateKbps / 1000.0)
    } else if bitrateKbps > 0 {
      String(format: "%.0fk", bitrateKbps)
    } else {
      settings.adaptiveDataSaver ? "省流" : "自适应"
    }
    let hostQuality = settings.qualitySettings(for: session.activeHostKey)
    let rttText = monitor.displayRTTMs > 0 ? "\(monitor.displayRTTMs) ms" : "1 ms"
    let modeTag: String = hostQuality.mode == .auto
      ? (settings.adaptiveDataSaver ? "省流" : "自动")
      : hostQuality.mode.shortTitle

    return Menu {
      Section("带宽与帧率") {
        Button {
          if hostQuality.mode != .auto, let hostKey = session.activeHostKey, !hostKey.isEmpty {
            settings.setQualitySettings(.default, for: hostKey)
          }
          settings.adaptiveDataSaver = false
        } label: {
          Label(
            "自动（高画质 60fps）",
            systemImage: (hostQuality.mode == .auto && !settings.adaptiveDataSaver) ? "checkmark" : "sparkles"
          )
        }

        Button {
          if hostQuality.mode != .auto, let hostKey = session.activeHostKey, !hostKey.isEmpty {
            settings.setQualitySettings(.default, for: hostKey)
          }
          settings.adaptiveDataSaver = true
        } label: {
          Label(
            "省流模式（8 Mbps）",
            systemImage: (hostQuality.mode == .auto && settings.adaptiveDataSaver) ? "checkmark" : "leaf"
          )
        }
      }

      if session.supportsFullDesktop {
        Section("显示形态") {
          Button {
            onDismiss()
            onSwitchBuiltInDesktopMode?(.singleApp)
          } label: {
            Label(
              "单窗口",
              systemImage: (!isExternalDisplayOutputting && session.activeDesktopMode != .fullDesktop) ? "checkmark" : "macwindow"
            )
          }
          .disabled(isExternalDisplayOutputting)

          Button {
            onDismiss()
            onSwitchBuiltInDesktopMode?(.fullDesktop)
          } label: {
            Label(
              isExternalDisplayOutputting ? "完整桌面（外接屏输出中）" : "完整桌面",
              systemImage: (isExternalDisplayOutputting || session.activeDesktopMode == .fullDesktop) ? "checkmark" : "desktopcomputer"
            )
          }
          .disabled(isExternalDisplayOutputting)
        }
      }

      Section("虚拟屏幕比例") {
        ForEach(DisplayPreset.allCases) { preset in
          Button {
            settings.defaultDisplayPreset = preset
            onRequestScreenSize(preset)
          } label: {
            if settings.defaultDisplayPreset == preset {
              Label(preset.title, systemImage: "checkmark")
            } else {
              Text(preset.title)
            }
          }
        }
      }

      Section {
        Button {
          onDismiss()
          onOpenSettings()
        } label: {
          Label("更多设置…", systemImage: "gearshape")
        }

        if session.controller != .you {
          Button {
            session.takeControl()
          } label: {
            Label("接管控制权", systemImage: "hand.raised.fill")
          }
        }
      }
    } label: {
      HStack(spacing: 6) {
        Circle()
          .fill(Color(red: 0.36, green: 0.90, blue: 0.52))
          .frame(width: 5.5, height: 5.5)

        Text("\(routeLabel) · \(fpsText) · \(bitrateText) · \(rttText)")
          .font(.system(size: 11.5, weight: .medium).monospacedDigit())
          .foregroundStyle(Color.white.opacity(0.90))
          .lineLimit(1)
          .minimumScaleFactor(0.82)

        Spacer(minLength: 4)

        HStack(spacing: 3) {
          Text(modeTag)
            .font(.system(size: 11.5, weight: .medium))
          Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 9.5, weight: .semibold))
        }
        .foregroundStyle(Color.white.opacity(0.64))
      }
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity)
      .frame(height: ControlCenterLayout.compactTelemetryHeight)
      .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    .accessibilityIdentifier("ccPerformanceMenu")
  }

  private func compactDisconnectRow(hostSummary: String) -> some View {
    let destructiveRed = Color(red: 1.0, green: 0.33, blue: 0.29)

    return Button {
      HapticFeedback.shared.impact(.medium)
      onDismiss()
      onWillDisconnect?()
      session.disconnect()
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "xmark.circle")
          .font(.system(size: 18, weight: .regular))
          .foregroundStyle(destructiveRed)
          .frame(width: 22, alignment: .center)

        Text("断开")
          .font(.system(size: 14.5, weight: .semibold))
          .foregroundStyle(destructiveRed)
          .lineLimit(1)

        Spacer(minLength: 6)

        if !hostSummary.isEmpty {
          Text(hostSummary)
            .font(.system(size: 12.5, weight: .regular).monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.68))
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
      .padding(.horizontal, 6)
      .frame(maxWidth: .infinity)
      .frame(height: ControlCenterLayout.compactDisconnectRowHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.veilRow)
    .accessibilityIdentifier("ccDisconnectButton")
  }

  // MARK: - Secondary Floating Layer: 连接信息

  private var connectionInfoSecondaryContent: some View {
    let snap = session.telemetry.snapshot()
    let monitor = session.streamQualityMonitor
    let hostTitle = session.hostInfo?.computerName ?? session.activeEndpoint?.host ?? "Mac"
    let carrierText = session.carrier?.displayName ?? "—"
    let rttText = monitor.displayRTTMs > 0 ? "\(monitor.displayRTTMs) ms" : "< 1 ms"
    let resolutionText: String = if videoDimensions.width > 0 {
      "\(Int(videoDimensions.width)) × \(Int(videoDimensions.height))"
    } else if let ds = session.displaySize {
      "\(ds.width) × \(ds.height)"
    } else {
      "—"
    }
    let codecText = session.videoCodec == .hevc ? "HEVC" : "H.264"
    let fpsValue = monitor.displayFPS
    let fpsText = fpsValue > 0 ? String(format: "%.0f fps", fpsValue) : "60 fps"
    let bitrateKbps = monitor.displayBitrateKbps
    let bitrateText = bitrateKbps > 0
      ? (bitrateKbps >= 1000
        ? String(format: "%.1f Mbps", bitrateKbps / 1000.0)
        : String(format: "%.0f kbps", bitrateKbps))
      : "自适应"

    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Button {
          HapticFeedback.shared.impact(.light)
          withAnimation(VeilMotion.dismiss) {
            subpage = .root
          }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "chevron.left")
              .font(.system(size: 13, weight: .semibold))
            Text("连接信息")
              .font(.system(size: 15, weight: .semibold))
          }
          .foregroundStyle(.white)
          .padding(.vertical, 3)
          .contentShape(Rectangle())
        }
        .buttonStyle(.veilControl)
        .matchedGeometryEffect(id: "ccInfoAnchor", in: subpageMorphNamespace, properties: .position)
        .accessibilityIdentifier("ccInfoBackButton")

        Spacer(minLength: 6)

        Text("\(carrierText) · \(rttText)")
          .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
          .foregroundStyle(Color(red: 0.36, green: 0.90, blue: 0.52))
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(Color(red: 0.20, green: 0.78, blue: 0.38).opacity(0.18), in: Capsule())
          .matchedGeometryEffect(id: "ccTelemetryCapsule", in: subpageMorphNamespace, properties: .position)
      }

      groupDivider
        .matchedGeometryEffect(id: "ccDivider", in: subpageMorphNamespace)

      VStack(spacing: 8) {
        let baseRoute = session.routeSource?.displayName
          ?? (session.pathKind != .unknown ? session.pathKind.displayName : "直连")
        let routeValue = session.isSameTailnetUser ? "\(baseRoute) · 同账号" : baseRoute
        infoRow(label: "远程主机", value: hostTitle)
        infoRow(label: "当前线路", value: routeValue)
        infoRow(label: "命中地址", value: session.resolvedWinningAddressDisplay)
        let displayModeLabel: String = {
          if isExternalDisplayOutputting {
            return "外接完整桌面"
          }
          return session.activeDesktopMode == .fullDesktop ? "本机完整桌面" : "单窗口"
        }()
        infoRow(label: "显示形态", value: displayModeLabel)
        infoRow(label: "画面规格", value: "\(resolutionText) · \(codecText)")
        if let audioStats = session.liveAudioJitterStats {
          let modeSuffix = audioStats.deliveryMode != nil ? " · \(audioStats.deliveryModeDisplayLabel)" : ""
          let kbpsSuffix = audioStats.measuredBitrateKbps >= 1
            ? " · \(Int(audioStats.measuredBitrateKbps.rounded())) kbps"
            : ""
          infoRow(label: "音频规格", value: "\(audioStats.codecDisplayLabel)\(modeSuffix)\(kbpsSuffix)")
          if let path = audioStats.capturePath, !path.isEmpty {
            let rateSuffix = audioStats.captureSourceRateDisplayLabel.map { " · \($0)" } ?? ""
            infoRow(label: "采集路径", value: "\(path)\(rateSuffix)")
          }
          if let muteLabel = audioStats.muteHostAudioDisplayLabel {
            infoRow(label: "Mac 出声", value: muteLabel)
          }
        } else if let appliedAudio = session.activeAudioConfig {
          let codecLabel: String = switch appliedAudio.codec {
          case .pcmInt16LE: "PCM 48k"
          case .opus: "Opus 48k"
          case .aacELD: "ELD 48k"
          }
          let modeSuffix = appliedAudio.deliveryMode.map { " · \($0.compactBadgeLabel)" } ?? ""
          infoRow(label: "音频规格", value: "\(codecLabel)\(modeSuffix) · \(appliedAudio.bitrate / 1000) kbps")
          if let path = appliedAudio.capturePath, !path.isEmpty {
            let rateSuffix = appliedAudio.captureSourceRate.map {
              String(format: " · %.1f kHz", Double($0) / 1000.0)
            } ?? ""
            infoRow(label: "采集路径", value: "\(path)\(rateSuffix)")
          }
          if let muteHost = appliedAudio.muteHostAudio {
            infoRow(label: "Mac 出声", value: muteHost ? "Mac 静音" : "Mac 同响")
          }
        }
        infoRow(label: "实时帧率", value: fpsText)
        infoRow(label: "实时码率", value: bitrateText)
        if let ttff = session.ttffMs {
          infoRow(label: "首帧延迟", value: "\(ttff) ms")
        }
        infoRow(label: "累计流量", value: Self.formatByteCount(snap.totalVideoBytes))
        infoRow(label: "控制状态", value: controllerDescription)
      }

      if session.controller != .you {
        Button {
          HapticFeedback.shared.impact(.light)
          session.takeControl()
        } label: {
          Label("接管当前会话控制权", systemImage: "hand.raised.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(Color.white.opacity(0.18), in: Capsule())
        }
        .buttonStyle(.veilControl)
        .padding(.top, 2)
      }

      if session.supportsProcessRecovery {
        groupDivider
        processRecoverySection
      }
    }
    .animation(VeilMotion.control, value: pendingRestartConfirmation)
    .accessibilityIdentifier("ccConnectionInfoPanel")
  }

  private var processRecoverySection: some View {
    let isActionable = session.isActiveStreamingSession
      && session.controller == .you
      && session.restartingManagedService == nil

    return VStack(alignment: .leading, spacing: 8) {
      Text("恢复控制")
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.52))

      if let pending = pendingRestartConfirmation {
        VStack(alignment: .leading, spacing: 8) {
          Text("确认重启 Mac 宿主？画面将短暂中断并自动重连。")
          .font(.system(size: 12))
          .foregroundStyle(Color.white.opacity(0.84))
          .fixedSize(horizontal: false, vertical: true)

          HStack(spacing: 8) {
            Button {
              HapticFeedback.shared.impact(.light)
              withAnimation(VeilMotion.control) {
                pendingRestartConfirmation = nil
              }
            } label: {
              Text("取消")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.90))
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Color.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.veilControl)
            .accessibilityIdentifier("ccRestartCancelButton")

            Button {
              HapticFeedback.shared.impact(.medium)
              let target = pending
              withAnimation(VeilMotion.control) {
                pendingRestartConfirmation = nil
              }
              if session.restartManagedService(target), target == .pinnaceHostSelf {
                onDismiss()
              }
            } label: {
              Text("确认重启")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Color(red: 1.0, green: 0.33, blue: 0.29).opacity(0.88), in: Capsule())
            }
            .buttonStyle(.veilControl)
            .disabled(!isActionable)
            .opacity(isActionable ? 1.0 : 0.45)
            .accessibilityIdentifier("ccRestartConfirmButton")
          }
        }
        .padding(10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .transition(.opacity)
      } else {
        VStack(spacing: 6) {
          recoveryActionButton(
            title: "重启 Mac 宿主",
            systemImage: "arrow.clockwise.circle",
            service: .pinnaceHostSelf,
            isActionable: isActionable,
            identifier: "ccRestartHostButton"
          )
        }
      }
    }
  }

  private func recoveryActionButton(
    title: String,
    systemImage: String,
    service: ManagedServiceKind,
    isActionable: Bool,
    identifier: String
  ) -> some View {
    let isRestarting = session.restartingManagedService == service

    return Button {
      HapticFeedback.shared.impact(.light)
      withAnimation(VeilMotion.control) {
        pendingRestartConfirmation = service
      }
    } label: {
      HStack(spacing: 7) {
        if isRestarting {
          ProgressView()
            .controlSize(.mini)
            .tint(.white)
        } else {
          Image(systemName: systemImage)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.84))
        }
        Text(title)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.92))
        Spacer(minLength: 4)
        Image(systemName: "chevron.right")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.42))
      }
      .padding(.horizontal, 11)
      .frame(maxWidth: .infinity)
      .frame(height: 34)
      .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
    .buttonStyle(.veilControl)
    .disabled(!isActionable)
    .opacity(isActionable ? 1.0 : 0.45)
    .accessibilityIdentifier(identifier)
  }

  private func infoRow(label: String, value: String) -> some View {
    HStack(spacing: 8) {
      Text(label)
        .font(.system(size: 13))
        .foregroundStyle(Color.white.opacity(0.60))
      Spacer(minLength: 8)
      Text(value)
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.94))
        .lineLimit(1)
        .truncationMode(.middle)
    }
  }

  private var controllerDescription: String {
    switch session.controller {
    case .you: "本机控制中"
    case .other(let name): "\(name) 控制中"
    case .nobody: "观察模式"
    }
  }

  private static func formatByteCount(_ bytes: Int) -> String {
    guard bytes > 0 else { return "0 KB" }
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: Int64(bytes))
  }
}
