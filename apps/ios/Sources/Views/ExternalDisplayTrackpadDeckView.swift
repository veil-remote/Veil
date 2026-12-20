import PinnaceProtocol
import SwiftUI
import UIKit

/// Shortcut item rendered on the built-in device's quick shortcut deck while outputting
/// full-screen to an external monitor.
public struct ExternalDisplayShortcut: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: String
  public let accessibilityIdentifier: String
  public let modifiers: [UInt32]
  public let keysym: UInt32

  public init(
    id: String,
    title: String,
    accessibilityIdentifier: String,
    modifiers: [UInt32],
    keysym: UInt32
  ) {
    self.id = id
    self.title = title
    self.accessibilityIdentifier = accessibilityIdentifier
    self.modifiers = modifiers
    self.keysym = keysym
  }

  public static let defaultShortcuts: [ExternalDisplayShortcut] = [
    ExternalDisplayShortcut(
      id: "esc",
      title: "Esc",
      accessibilityIdentifier: "externalDisplayKeyEsc",
      modifiers: [],
      keysym: Keysym.escape
    ),
    ExternalDisplayShortcut(
      id: "cmd_c",
      title: "⌘C",
      accessibilityIdentifier: "externalDisplayKeyCmdC",
      modifiers: [Keysym.commandLeft],
      keysym: UInt32(UnicodeScalar("c").value)
    ),
    ExternalDisplayShortcut(
      id: "cmd_v",
      title: "⌘V",
      accessibilityIdentifier: "externalDisplayKeyCmdV",
      modifiers: [Keysym.commandLeft],
      keysym: UInt32(UnicodeScalar("v").value)
    ),
    ExternalDisplayShortcut(
      id: "cmd_z",
      title: "⌘Z",
      accessibilityIdentifier: "externalDisplayKeyCmdZ",
      modifiers: [Keysym.commandLeft],
      keysym: UInt32(UnicodeScalar("z").value)
    ),
    ExternalDisplayShortcut(
      id: "cmd_tab",
      title: "⌘Tab",
      accessibilityIdentifier: "externalDisplayKeyCmdTab",
      modifiers: [Keysym.commandLeft],
      keysym: Keysym.tab
    ),
    ExternalDisplayShortcut(
      id: "cmd_space",
      title: "⌘Space",
      accessibilityIdentifier: "externalDisplayKeyCmdSpace",
      modifiers: [Keysym.commandLeft],
      keysym: UInt32(UnicodeScalar(" ").value)
    ),
    ExternalDisplayShortcut(
      id: "cmd_w",
      title: "⌘W",
      accessibilityIdentifier: "externalDisplayKeyCmdW",
      modifiers: [Keysym.commandLeft],
      keysym: UInt32(UnicodeScalar("w").value)
    ),
  ]
}

/// Auto-hide policy for the minimalist trackpad usage hint once the user has completed
/// real operations on the external-display trackpad surface.
public enum ExternalDisplayTrackpadHintPolicy: Sendable {
  public static let completedOperationsDefaultsKey = "veil.externalDisplay.trackpadCompletedOperations"
  public static let autoHideThreshold = 3
  public static let hintText = "滑动移动 · 轻点左键 · 双指右键/滚动 · 三指拖拽"

  public static func shouldShowHint(completedOperations: Int) -> Bool {
    completedOperations < autoHideThreshold
  }
}

/// Pure, testable geometry & visibility layout for `ExternalDisplayTrackpadDeckView`.
public struct ExternalDisplayTrackpadDeckLayout: Equatable, Sendable {
  public let topBarTopPadding: CGFloat
  public let topBarHeight: CGFloat
  public let horizontalLeadingInset: CGFloat
  public let horizontalTrailingInset: CGFloat
  public let bottomDeckBottomPadding: CGFloat
  public let bottomDeckHeight: CGFloat
  public let matCornerRadius: CGFloat
  public let matInsets: EdgeInsets
  public let matHeight: CGFloat
  public let isCompactMat: Bool
  public let showsQuickDeckBar: Bool
  public let showsTopBarKeyboardDismissButton: Bool

  public static func resolve(
    containerSize: CGSize,
    safeAreaMetrics: SessionSafeAreaMetrics,
    reservedBottomHeight: CGFloat,
    isOutputtingToExternalDisplay: Bool,
    isKeyboardVisible: Bool,
    keyboardOverlapHeight: CGFloat
  ) -> ExternalDisplayTrackpadDeckLayout {
    let isLandscape = containerSize.width > containerSize.height
    let cutout = safeAreaMetrics.effectiveLandscapeCutoutInsets
    let leadingInset: CGFloat = if isLandscape {
      SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutout.leading) + 8
    } else {
      16
    }
    let trailingInset: CGFloat = if isLandscape {
      SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutout.trailing) + 8
    } else {
      16
    }

    let topBarHeight: CGFloat = isLandscape ? 32 : 36
    let bottomDeckHeight: CGFloat = isLandscape ? 34 : 38
    let matGap: CGFloat = isLandscape ? 8 : 10
    let matCornerRadius: CGFloat = isLandscape ? 22 : 28

    let topBarTop: CGFloat = isLandscape
      ? max(8, safeAreaMetrics.topInset + 4)
      : max(12, safeAreaMetrics.topInset + 6)
    let bottomDeckBottom: CGFloat = if isLandscape {
      max(10, safeAreaMetrics.bottomInset + 4)
    } else {
      max(18, safeAreaMetrics.bottomInset + reservedBottomHeight + 12)
    }

    let matTop = topBarTop + topBarHeight + matGap
    let matBottom: CGFloat = if isKeyboardVisible {
      if keyboardOverlapHeight > 1 {
        keyboardOverlapHeight + (isLandscape ? 6 : 10)
      } else {
        max(16, safeAreaMetrics.bottomInset + 16)
      }
    } else {
      bottomDeckBottom + bottomDeckHeight + matGap
    }
    let resolvedHeight = max(0, containerSize.height - matTop - matBottom)
    let clampedBottom = containerSize.height > 0
      ? min(matBottom, max(0, containerSize.height - matTop))
      : matBottom

    return ExternalDisplayTrackpadDeckLayout(
      topBarTopPadding: topBarTop,
      topBarHeight: topBarHeight,
      horizontalLeadingInset: leadingInset,
      horizontalTrailingInset: trailingInset,
      bottomDeckBottomPadding: bottomDeckBottom,
      bottomDeckHeight: bottomDeckHeight,
      matCornerRadius: matCornerRadius,
      matInsets: EdgeInsets(
        top: matTop,
        leading: leadingInset,
        bottom: clampedBottom,
        trailing: trailingInset
      ),
      matHeight: resolvedHeight,
      isCompactMat: resolvedHeight < 140,
      showsQuickDeckBar: isOutputtingToExternalDisplay && !isKeyboardVisible,
      showsTopBarKeyboardDismissButton: isOutputtingToExternalDisplay && isKeyboardVisible
    )
  }
}

/// Built-in device precision Space Gray anodized Magic Trackpad deck, structured iOS 26
/// Liquid Glass status bar, and adaptive shortcut tray rendered when an external monitor is connected.
public struct ExternalDisplayTrackpadDeckView: View {
  public let isOutputtingToExternalDisplay: Bool
  public let resolutionLabel: String
  public let statusSummary: ExternalDisplayStatusSummary
  public let containerSize: CGSize
  public let safeAreaMetrics: SessionSafeAreaMetrics
  public let reservedBottomHeight: CGFloat
  public let isKeyboardVisible: Bool
  public let keyboardOverlapHeight: CGFloat
  public let isDrawerPresented: Bool
  public let hasActivePopover: Bool
  public let touchFeedbackController: TrackpadTouchFeedbackController?
  public let completedOperationsOverride: Int?
  public let onSwitchToBuiltIn: () -> Void
  public let onResumeExternal: () -> Void
  public let onRefreshExternalDisplay: () -> Void
  public let onOpenDiagnostics: () -> Void
  public let onSendShortcut: (ExternalDisplayShortcut) -> Void
  public let onToggleKeyboard: () -> Void
  public let onOpenAppLibrary: () -> Void

  @AppStorage(ExternalDisplayTrackpadHintPolicy.completedOperationsDefaultsKey)
  private var storedCompletedOperations: Int = 0

  public init(
    isOutputtingToExternalDisplay: Bool,
    resolutionLabel: String,
    statusSummary: ExternalDisplayStatusSummary? = nil,
    containerSize: CGSize,
    safeAreaMetrics: SessionSafeAreaMetrics,
    reservedBottomHeight: CGFloat,
    isKeyboardVisible: Bool,
    keyboardOverlapHeight: CGFloat = 0,
    isDrawerPresented: Bool,
    hasActivePopover: Bool,
    touchFeedbackController: TrackpadTouchFeedbackController? = nil,
    completedOperationsOverride: Int? = nil,
    onSwitchToBuiltIn: @escaping () -> Void,
    onResumeExternal: @escaping () -> Void,
    onRefreshExternalDisplay: @escaping () -> Void = {},
    onOpenDiagnostics: @escaping () -> Void = {},
    onSendShortcut: @escaping (ExternalDisplayShortcut) -> Void,
    onToggleKeyboard: @escaping () -> Void,
    onOpenAppLibrary: @escaping () -> Void = {}
  ) {
    self.isOutputtingToExternalDisplay = isOutputtingToExternalDisplay
    self.resolutionLabel = resolutionLabel
    self.statusSummary = statusSummary ?? ExternalDisplayStatusSummary(
      severity: .healthy,
      compactBadgeText: resolutionLabel.isEmpty ? "外接屏全屏" : resolutionLabel,
      detailHintText: nil,
      needsRefreshAction: false
    )
    self.containerSize = containerSize
    self.safeAreaMetrics = safeAreaMetrics
    self.reservedBottomHeight = reservedBottomHeight
    self.isKeyboardVisible = isKeyboardVisible
    self.keyboardOverlapHeight = keyboardOverlapHeight
    self.isDrawerPresented = isDrawerPresented
    self.hasActivePopover = hasActivePopover
    self.touchFeedbackController = touchFeedbackController
    self.completedOperationsOverride = completedOperationsOverride
    self.onSwitchToBuiltIn = onSwitchToBuiltIn
    self.onResumeExternal = onResumeExternal
    self.onRefreshExternalDisplay = onRefreshExternalDisplay
    self.onOpenDiagnostics = onOpenDiagnostics
    self.onSendShortcut = onSendShortcut
    self.onToggleKeyboard = onToggleKeyboard
    self.onOpenAppLibrary = onOpenAppLibrary
  }

  private var isLandscape: Bool {
    containerSize.width > containerSize.height
  }

  private var effectiveCompletedOperations: Int {
    completedOperationsOverride ?? storedCompletedOperations
  }

  private var showsMinimalistHint: Bool {
    ExternalDisplayTrackpadHintPolicy.shouldShowHint(completedOperations: effectiveCompletedOperations)
  }

  private var deviceBackLabel: String {
    UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
  }

  private var deviceIconName: String {
    UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
  }

  private var resolvedLayout: ExternalDisplayTrackpadDeckLayout {
    ExternalDisplayTrackpadDeckLayout.resolve(
      containerSize: containerSize,
      safeAreaMetrics: safeAreaMetrics,
      reservedBottomHeight: reservedBottomHeight,
      isOutputtingToExternalDisplay: isOutputtingToExternalDisplay,
      isKeyboardVisible: isKeyboardVisible,
      keyboardOverlapHeight: keyboardOverlapHeight
    )
  }

  private var deckGlassTint: Color {
    Color(white: 0.24, opacity: 0.45)
  }

  public var body: some View {
    if !isDrawerPresented && !hasActivePopover {
      let layout = resolvedLayout
      ZStack {
        if isOutputtingToExternalDisplay && layout.matHeight >= 44 {
          trackpadMatSurface(layout: layout)
            .padding(layout.matInsets)
            .allowsHitTesting(false)
        }

        VStack(spacing: 0) {
          topStatusBar(layout: layout)
            .padding(.top, layout.topBarTopPadding)
            .padding(.leading, layout.horizontalLeadingInset)
            .padding(.trailing, layout.horizontalTrailingInset)

          Spacer(minLength: 0)

          if layout.showsQuickDeckBar {
            quickDeckBar(layout: layout)
              .padding(.bottom, layout.bottomDeckBottomPadding)
              .padding(.leading, layout.horizontalLeadingInset)
              .padding(.trailing, layout.horizontalTrailingInset)
              .transition(.opacity)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .animation(VeilMotion.control, value: isOutputtingToExternalDisplay)
      .animation(VeilMotion.control, value: keyboardOverlapHeight)
      .animation(VeilMotion.dismiss, value: showsMinimalistHint)
    }
  }

  // MARK: - Anodized Space Gray Magic Trackpad Surface

  private func trackpadMatSurface(layout: ExternalDisplayTrackpadDeckLayout) -> some View {
    let matShape = RoundedRectangle(cornerRadius: layout.matCornerRadius, style: .continuous)

    return ZStack {
      // Base anodized dark slate surface
      matShape
        .fill(
          LinearGradient(
            colors: [
              Color(red: 0.145, green: 0.155, blue: 0.175),
              Color(red: 0.095, green: 0.102, blue: 0.118),
              Color(red: 0.072, green: 0.078, blue: 0.092),
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        )

      // Subtle overhead specular sheen centered near top edge
      matShape
        .fill(
          RadialGradient(
            colors: [
              Color.white.opacity(0.065),
              Color.white.opacity(0.015),
              Color.clear,
            ],
            center: UnitPoint(x: 0.5, y: 0.10),
            startRadius: 12,
            endRadius: max(180, layout.matHeight * 0.65)
          )
        )

      // Ultra-subtle micro-dot frosted surface texture
      TrackpadMicroDotTextureView()
        .clipShape(matShape)

      // Soft inner edge depth vignette
      matShape
        .strokeBorder(Color.black.opacity(0.42), lineWidth: 1.5)

      // Machined hairline specular bevel (top-weighted)
      matShape
        .strokeBorder(
          LinearGradient(
            colors: [
              Color.white.opacity(0.24),
              Color.white.opacity(0.08),
              Color.white.opacity(0.03),
            ],
            startPoint: .top,
            endPoint: .bottom
          ),
          lineWidth: 0.75
        )

      // 120Hz Core Animation touch contact glow & ripple pulses (clipped inside mat)
      if let touchFeedbackController {
        TrackpadTouchFeedbackRepresentable(controller: touchFeedbackController)
          .clipShape(matShape)
          .allowsHitTesting(false)
      }

      // Status warning / single minimalist onboarding hint
      VStack(spacing: 6) {
        Spacer(minLength: 0)

        if let hint = statusSummary.detailHintText {
          Text(hint)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(statusDetailHintColor)
            .multilineTextAlignment(.center)
            .lineLimit(layout.isCompactMat ? 1 : 2)
            .padding(.horizontal, 20)
            .accessibilityIdentifier("externalDisplayMatStatusHint")
        }

        if showsMinimalistHint {
          Text(ExternalDisplayTrackpadHintPolicy.hintText)
            .font(.system(size: layout.isCompactMat ? 11.5 : 12, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.40))
            .lineLimit(1)
            .minimumScaleFactor(0.80)
            .padding(.horizontal, 18)
            .accessibilityIdentifier("externalDisplayTrackpadHint")
            .transition(.opacity)
        }
      }
      .padding(.bottom, layout.isCompactMat ? 10 : 18)
    }
    .accessibilityIdentifier("externalDisplayTrackpadMat")
  }

  // MARK: - Top Structured Liquid Glass Bar

  @ViewBuilder
  private func topStatusBar(layout: ExternalDisplayTrackpadDeckLayout) -> some View {
    if isOutputtingToExternalDisplay {
      let compactWidth = containerSize.width > 0 && containerSize.width < 410
      let barHeight = layout.topBarHeight

      SystemGlassContainer(spacing: 8) {
        HStack(spacing: 8) {
          if statusSummary.needsRefreshAction {
            Button {
              HapticFeedback.shared.impact(.light)
              onRefreshExternalDisplay()
            } label: {
              statusPillContent(height: barHeight)
            }
            .buttonStyle(.veilControl)
            .accessibilityIdentifier("externalDisplayStatusPill")
          } else {
            statusPillContent(height: barHeight)
              .allowsHitTesting(false)
              .accessibilityIdentifier("externalDisplayStatusPill")
          }

          Spacer(minLength: 4)

          HStack(spacing: 6) {
            if layout.showsTopBarKeyboardDismissButton {
              Button {
                HapticFeedback.shared.impact(.light)
                onToggleKeyboard()
              } label: {
                Image(systemName: "keyboard.chevron.compact.down")
                  .font(.system(size: isLandscape ? 12.5 : 13.5, weight: .semibold))
                  .foregroundStyle(Color.white.opacity(0.92))
                  .frame(width: barHeight, height: barHeight)
                  .systemGlassCircle(interactive: true, tint: deckGlassTint)
              }
              .buttonStyle(.veilCompactIcon)
              .accessibilityLabel("收起键盘")
              .accessibilityIdentifier("externalDisplayDismissKeyboardButton")
              .layoutPriority(1)
            }

            // Paired utility actions in one cohesive capsule (refresh + diagnostics)
            HStack(spacing: 0) {
              Button {
                HapticFeedback.shared.impact(.light)
                onRefreshExternalDisplay()
              } label: {
                Image(systemName: "arrow.clockwise")
                  .font(.system(size: isLandscape ? 12.5 : 13, weight: .semibold))
                  .foregroundStyle(Color.white.opacity(0.92))
                  .frame(width: barHeight + 2, height: barHeight)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.veilCompactIcon)
              .accessibilityLabel("刷新外接屏画面")
              .accessibilityIdentifier("externalDisplayRefreshButton")

              Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 0.75, height: isLandscape ? 13 : 15)

              Button {
                HapticFeedback.shared.impact(.light)
                onOpenDiagnostics()
              } label: {
                Image(systemName: "info.circle")
                  .font(.system(size: isLandscape ? 12.5 : 13.5, weight: .medium))
                  .foregroundStyle(Color.white.opacity(0.92))
                  .frame(width: barHeight + 2, height: barHeight)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.veilCompactIcon)
              .accessibilityLabel("外接屏诊断")
              .accessibilityIdentifier("externalDisplayDiagnosticsButton")
            }
            .systemGlassCapsule(interactive: true, tint: deckGlassTint)
            .layoutPriority(1)

            Button {
              HapticFeedback.shared.impact(.light)
              onSwitchToBuiltIn()
            } label: {
              HStack(spacing: 4) {
                Image(systemName: deviceIconName)
                  .font(.system(size: isLandscape ? 11.5 : 12, weight: .semibold))
                Text(compactWidth ? "切回" : "切回\(deviceBackLabel)")
                  .font(.system(size: isLandscape ? 12 : 12.5, weight: .medium))
                  .lineLimit(1)
              }
              .foregroundStyle(Color.white.opacity(0.94))
              .padding(.horizontal, compactWidth ? 10 : 12)
              .frame(height: barHeight)
              .systemGlassCapsule(interactive: true, tint: deckGlassTint)
            }
            .buttonStyle(.veilControl)
            .accessibilityIdentifier("externalDisplaySwitchToBuiltInButton")
            .layoutPriority(1)
          }
        }
      }
    } else {
      let barHeight = layout.topBarHeight
      SystemGlassContainer(spacing: 8) {
        HStack(spacing: 8) {
          Button {
            HapticFeedback.shared.impact(.light)
            onResumeExternal()
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "display")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color(red: 0.42, green: 0.74, blue: 1.0))
              Text("投屏至外接显示器")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.92))
            }
            .padding(.horizontal, 14)
            .frame(height: barHeight)
            .systemGlassCapsule(interactive: true, tint: deckGlassTint)
          }
          .buttonStyle(.veilControl)
          .accessibilityIdentifier("externalDisplayResumeButton")

          Spacer(minLength: 4)

          Button {
            HapticFeedback.shared.impact(.light)
            onOpenDiagnostics()
          } label: {
            Image(systemName: "info.circle")
              .font(.system(size: 13.5, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.92))
              .frame(width: barHeight, height: barHeight)
              .systemGlassCircle(interactive: true, tint: deckGlassTint)
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("外接屏诊断")
          .accessibilityIdentifier("externalDisplayDiagnosticsButton")
        }
      }
    }
  }

  private func statusPillContent(height: CGFloat) -> some View {
    HStack(spacing: 6) {
      Circle()
        .fill(statusIndicatorColor)
        .frame(width: 6, height: 6)

      Image(systemName: "display")
        .font(.system(size: isLandscape ? 11.5 : 12, weight: .semibold))
        .foregroundStyle(
          statusSummary.severity == .error
            ? Color(red: 1.0, green: 0.38, blue: 0.30)
            : Color(red: 0.42, green: 0.74, blue: 1.0)
        )

      Text(statusSummary.compactBadgeText)
        .font(.system(size: isLandscape ? 11.5 : 12, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.92))
        .lineLimit(1)
        .minimumScaleFactor(0.78)
    }
    .padding(.horizontal, 11)
    .frame(height: height)
    .systemGlassCapsule(interactive: statusSummary.needsRefreshAction, tint: deckGlassTint)
  }

  private var statusIndicatorColor: Color {
    switch statusSummary.severity {
    case .healthy:
      Color(red: 0.36, green: 0.90, blue: 0.52)
    case .info:
      Color(red: 0.42, green: 0.74, blue: 1.0)
    case .waiting:
      Color(red: 1.0, green: 0.76, blue: 0.28)
    case .error:
      Color(red: 1.0, green: 0.38, blue: 0.30)
    }
  }

  private var statusDetailHintColor: Color {
    switch statusSummary.severity {
    case .healthy:
      Color.white.opacity(0.46)
    case .info:
      Color(red: 0.42, green: 0.74, blue: 1.0).opacity(0.86)
    case .waiting:
      Color(red: 1.0, green: 0.80, blue: 0.36).opacity(0.88)
    case .error:
      Color(red: 1.0, green: 0.45, blue: 0.38).opacity(0.92)
    }
  }

  // MARK: - Bottom Shortcut & Tool Deck

  private func quickDeckBar(layout: ExternalDisplayTrackpadDeckLayout) -> some View {
    let deckHeight = layout.bottomDeckHeight
    let compactToolCluster = isLandscape || (containerSize.width > 0 && containerSize.width < 380)

    return HStack(spacing: 8) {
      ScrollView(.horizontal, showsIndicators: false) {
        SystemGlassContainer(spacing: 6) {
          HStack(spacing: 6) {
            ForEach(ExternalDisplayShortcut.defaultShortcuts) { shortcut in
              quickKeyButton(shortcut, height: deckHeight)
            }
          }
          .padding(.vertical, 1)
          .padding(.trailing, 8)
        }
      }
      .mask {
        HStack(spacing: 0) {
          Color.black
          LinearGradient(
            colors: [.black, .clear],
            startPoint: .leading,
            endPoint: .trailing
          )
          .frame(width: 14)
        }
      }

      SystemGlassContainer(spacing: 6) {
        HStack(spacing: 0) {
          Button {
            HapticFeedback.shared.impact(.light)
            onToggleKeyboard()
          } label: {
            HStack(spacing: 5) {
              Image(systemName: "keyboard")
                .font(.system(size: isLandscape ? 12.5 : 13, weight: .medium))
              if !compactToolCluster {
                Text("键盘")
                  .font(.system(size: 13, weight: .medium))
                  .lineLimit(1)
              }
            }
            .foregroundStyle(Color.white.opacity(0.94))
            .padding(.horizontal, compactToolCluster ? 12 : 13)
            .frame(height: deckHeight)
            .contentShape(Rectangle())
          }
          .buttonStyle(.veilControl)
          .accessibilityLabel("显示或隐藏键盘")
          .accessibilityIdentifier("externalDisplayQuickKeyboardButton")

          Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.75, height: isLandscape ? 15 : 17)

          Button {
            HapticFeedback.shared.impact(.light)
            onOpenAppLibrary()
          } label: {
            Image(systemName: "square.grid.2x2")
              .font(.system(size: isLandscape ? 12.5 : 13.5, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.94))
              .frame(width: deckHeight + 4, height: deckHeight)
              .contentShape(Rectangle())
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("应用库")
          .accessibilityIdentifier("externalDisplayAppLibraryButton")
        }
        .systemGlassCapsule(interactive: true, tint: deckGlassTint)
      }
      .layoutPriority(1)
    }
  }

  private func quickKeyButton(_ shortcut: ExternalDisplayShortcut, height: CGFloat) -> some View {
    Button {
      HapticFeedback.shared.impact(.light)
      onSendShortcut(shortcut)
    } label: {
      Text(shortcut.title)
        .font(.system(size: isLandscape ? 12.5 : 13, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.92))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minWidth: 42, minHeight: height, maxHeight: height)
        .systemGlassCapsule(interactive: true, tint: deckGlassTint)
    }
    .buttonStyle(.veilControl)
    .accessibilityIdentifier(shortcut.accessibilityIdentifier)
  }
}

/// Lightweight micro-dot frosted grid drawn inside the anodized Space Gray Magic Trackpad mat.
private struct TrackpadMicroDotTextureView: View {
  var body: some View {
    Canvas { context, size in
      let pitch: CGFloat = 16
      let inset: CGFloat = 14
      let radius: CGFloat = 1.05
      let dotColor = Color.white.opacity(0.032)

      guard size.width > inset * 2, size.height > inset * 2 else { return }

      var y = inset
      while y <= size.height - inset {
        var x = inset
        while x <= size.width - inset {
          let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
          context.fill(Path(ellipseIn: rect), with: .color(dotColor))
          x += pitch
        }
        y += pitch
      }
    }
    .allowsHitTesting(false)
  }
}
