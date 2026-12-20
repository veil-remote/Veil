import PinnaceProtocol
import SwiftUI
import UIKit

/// Streamlined Apple-minimalist Settings sheet: main view keeps only essential user decisions
/// (interaction mode/sensitivity/natural scrolling, video scaling, host audio mute, connectivity),
/// while gesture guide, engineering/advanced tuning, and diagnostics live in dedicated subpages.
public struct SettingsSheetView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  @Bindable public var settings: AppSettings
  @Bindable public var tailnetService: TailnetService
  @Bindable public var cloudflareService: CloudflareRemoteService
  public let identity: LoadedIdentity
  public let trustedCount: Int
  public let trustedHosts: [TrustedHost]
  public let onUpdateHostInteractionMode: ((String, InteractionMode?) -> Void)?

  public init(
    settings: AppSettings,
    identity: LoadedIdentity,
    trustedCount: Int,
    trustedHosts: [TrustedHost] = [],
    tailnetService: TailnetService = .shared,
    cloudflareService: CloudflareRemoteService = .shared,
    onUpdateHostInteractionMode: ((String, InteractionMode?) -> Void)? = nil
  ) {
    self.settings = settings
    self.tailnetService = tailnetService
    self.cloudflareService = cloudflareService
    self.identity = identity
    self.trustedCount = trustedCount
    self.trustedHosts = trustedHosts
    self.onUpdateHostInteractionMode = onUpdateHostInteractionMode
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var useRegularSheetLayout: Bool {
    UIDevice.current.userInterfaceIdiom == .pad || (horizontalSizeClass == .regular && verticalSizeClass != .compact)
  }

  public var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        headerBar

        ScrollView(showsIndicators: false) {
          VStack(alignment: .leading, spacing: 20) {
            operationSection
            displayAndAudioSection
            remoteConnectivitySection
            secondaryPagesSection
          }
          .padding(.horizontal, 16)
          .padding(.top, 6)
          .padding(.bottom, 28)
          .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
          .frame(maxWidth: .infinity)
        }
        .veilCrispSheetScrollView()
      }
      .veilSolidGroupedSheetCanvas()
      .toolbar(.hidden, for: .navigationBar)
    }
    .frame(
      minWidth: useRegularSheetLayout ? 498 : nil,
      idealWidth: useRegularSheetLayout ? 510 : nil,
      minHeight: useRegularSheetLayout ? 620 : nil,
      idealHeight: useRegularSheetLayout ? 660 : nil
    )
    .onAppear {
      applyLaunchSettingsModeIfNeeded()
    }
    .task {
      try? await Task.sleep(for: .milliseconds(180))
      guard !Task.isCancelled else { return }
      tailnetService.refreshSystemStatus()
    }
    #if DEBUG
    .onReceive(NotificationCenter.default.publisher(for: .veilDebugCommand)) { note in
      guard ProcessInfo.processInfo.arguments.contains("-ui-test-hooks"),
            let cmd = note.object as? String
      else { return }
      if cmd == "settingsMode:touchscreen" {
        settings.interactionMode = .touchscreen
      } else if cmd == "settingsMode:trackpad" {
        settings.interactionMode = .trackpad
      }
    }
    #endif
  }

  private var headerBar: some View {
    SystemGlassContainer(spacing: 10) {
      ZStack {
        Text("设置")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)

        HStack {
          Spacer()
          Button {
            dismiss()
          } label: {
            Image(systemName: "checkmark")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(.primary)
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true)
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("完成")
          .accessibilityIdentifier("settingsDoneButton")
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, isCompactLandscape ? 6 : 10)
    .background(VeilSurface.groupedSheetBackground)
  }

  // MARK: - Section 1: 操控

  private var operationSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("操控")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack {
          Text("操作方式")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          Picker("操作方式", selection: Binding(
            get: { settings.interactionMode },
            set: { newMode in
              withAnimation(VeilMotion.control) {
                settings.interactionMode = newMode
              }
            }
          )) {
            ForEach(InteractionMode.allCases) { mode in
              Text(mode.shortTitle).tag(mode)
            }
          }
          .pickerStyle(.segmented)
          .frame(width: 152)
          .accessibilityIdentifier("defaultInteractionModeMenu")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)

        Divider().padding(.leading, 16)

        trackpadSensitivityRow

        Divider().padding(.leading, 16)

        HStack(spacing: 12) {
          Label("自然滚动方向", systemImage: "arrow.up.and.down.text.horizontal")
            .font(.system(size: 16))
            .foregroundStyle(.primary)

          Spacer()

          Toggle("自然滚动方向", isOn: $settings.isNaturalScrollingEnabled)
            .labelsHidden()
            .accessibilityIdentifier("naturalScrollingToggle")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)

        Divider().padding(.leading, 16)

        NavigationLink {
          GestureGuideSettingsView(settings: settings)
        } label: {
          HStack(spacing: 10) {
            Label {
              Text("手势指南")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
            } icon: {
              Image(systemName: "hand.draw")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
            }
            Spacer()
            Text(settings.interactionMode.shortTitle)
              .font(.system(size: 14.5))
              .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
        .buttonStyle(.veilRow)
        .accessibilityIdentifier("gestureGuideLink")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  // MARK: - Section 2: 显示与声音

  private var displayAndAudioSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("显示与声音")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 12) {
          Text("画面适配")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer(minLength: 12)
          Picker("画面适配", selection: $settings.videoScaleMode) {
            ForEach(VideoScaleMode.allCases) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .pickerStyle(.menu)
          .labelsHidden()
          .menuOrder(.fixed)
          .font(.system(size: 15))
          .tint(.secondary)
          .fixedSize(horizontal: true, vertical: false)
          .accessibilityIdentifier("videoScaleModeMenu")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        Toggle(isOn: $settings.muteHostAudio) {
          Text("远程时静音 Mac")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("muteHostAudioToggle")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var trackpadSensitivityRow: some View {
    let isDefaultSensitivity = abs(settings.trackpadSensitivity - AppSettings.defaultTrackpadSensitivity) < 0.025

    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Label("触控板灵敏度", systemImage: "cursorarrow.motionlines")
          .font(.system(size: 16))
          .foregroundStyle(.primary)

        Spacer(minLength: 8)

        if isDefaultSensitivity {
          Text(AppSettings.trackpadSensitivityLabel(for: settings.trackpadSensitivity))
            .font(.system(size: 14, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("trackpadSensitivityValueLabel")
        } else {
          Button {
            HapticFeedback.shared.impact(.light)
            withAnimation(VeilMotion.control) {
              settings.trackpadSensitivity = AppSettings.defaultTrackpadSensitivity
            }
          } label: {
            HStack(spacing: 4) {
              Text(AppSettings.trackpadSensitivityLabel(for: settings.trackpadSensitivity))
                .font(.system(size: 14, weight: .medium).monospacedDigit())
              Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(Color.accentColor)
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("重置为 Mac 默认灵敏度")
          .accessibilityIdentifier("trackpadSensitivityResetButton")
        }
      }

      HStack(spacing: 10) {
        Image(systemName: "tortoise")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.secondary)

        Slider(
          value: $settings.trackpadSensitivity,
          in: AppSettings.trackpadSensitivityRange,
          step: AppSettings.trackpadSensitivityStep
        )
        .tint(Color.accentColor)
        .accessibilityLabel("触控板灵敏度")
        .accessibilityIdentifier("trackpadSensitivitySlider")

        Image(systemName: "hare")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  // MARK: - Section 3: 互联

  private var remoteConnectivitySection: some View {
    let tailscaleSummary = TailscaleChannelPresentation.summary(for: tailnetService)

    return VStack(alignment: .leading, spacing: 6) {
      Text("互联")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        NavigationLink {
          TailscaleSettingsView(tailnetService: tailnetService)
        } label: {
          HStack(spacing: 10) {
            Label {
              Text("Tailscale")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
            } icon: {
              Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
            }
            Spacer()
            Text(tailscaleSummary.settingsRowText)
              .font(.system(size: 14.5))
              .foregroundStyle(tailscaleSummary.settingsRowIsPositive ? VeilSurface.onlineGreen : .secondary)
              .lineLimit(1)
            Image(systemName: "chevron.right")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
        .buttonStyle(.veilRow)
        .accessibilityIdentifier("tailscaleSettingsLink")

        Divider().padding(.leading, 16)

        NavigationLink {
          CloudflareSettingsView(cloudflareService: cloudflareService)
        } label: {
          HStack(spacing: 10) {
            Label {
              Text("Cloudflare")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
            } icon: {
              Image(systemName: "cloud")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
            }
            Spacer()
            Text(cloudflareService.settingsSummaryText)
              .font(.system(size: 14.5))
              .foregroundStyle(cloudflareService.hasMailbox ? VeilSurface.onlineGreen : .secondary)
              .lineLimit(1)
            Image(systemName: "chevron.right")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
        .buttonStyle(.veilRow)
        .accessibilityIdentifier("cloudflareSettingsLink")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  // MARK: - Section 4: 高级与诊断

  private var secondaryPagesSection: some View {
    VStack(spacing: 0) {
      NavigationLink {
        AdvancedSettingsView(
          settings: settings,
          trustedHosts: trustedHosts,
          onUpdateHostInteractionMode: onUpdateHostInteractionMode
        )
      } label: {
        HStack {
          Label {
            Text("高级")
              .font(.system(size: 16))
              .foregroundStyle(.primary)
          } icon: {
            Image(systemName: "slider.horizontal.3")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(Color.accentColor)
          }
          Spacer()
          Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
      }
      .buttonStyle(.veilRow)
      .accessibilityIdentifier("advancedSettingsLink")

      Divider().padding(.leading, 16)

      NavigationLink {
        DiagnosticsSettingsView(
          identity: identity,
          trustedCount: trustedCount,
          tailnetService: tailnetService
        )
      } label: {
        HStack {
          Label {
            Text("关于与诊断")
              .font(.system(size: 16))
              .foregroundStyle(.primary)
          } icon: {
            Image(systemName: "info.circle")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(Color.accentColor)
          }
          Spacer()
          Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
      }
      .buttonStyle(.veilRow)
      .accessibilityIdentifier("diagnosticsLink")
    }
    .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }

  private func applyLaunchSettingsModeIfNeeded() {
    let args = ProcessInfo.processInfo.arguments
    if let idx = args.firstIndex(of: "-ui-settings-mode"), idx + 1 < args.count {
      let raw = args[idx + 1]
      if raw == "trackpad" {
        settings.interactionMode = .trackpad
      } else if raw == "touchscreen" {
        settings.interactionMode = .touchscreen
      }
    }
  }
}

// MARK: - Shared Subpage Header

@MainActor
private func settingsSubpageHeader(
  title: String,
  isCompactLandscape: Bool,
  onBack: @escaping @MainActor () -> Void
) -> some View {
  SystemGlassContainer(spacing: 10) {
    ZStack {
      Text(title)
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(.primary)

      HStack {
        Button(action: onBack) {
          Image(systemName: "chevron.left")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .systemGlassCircle(interactive: true)
        }
        .buttonStyle(.veilCompactIcon)
        .accessibilityLabel("返回")

        Spacer()
      }
    }
  }
  .padding(.horizontal, 16)
  .padding(.top, isCompactLandscape ? 10 : 14)
  .padding(.bottom, isCompactLandscape ? 6 : 10)
  .background(VeilSurface.groupedSheetBackground)
}

// MARK: - Gesture Guide Subpage

private struct GestureGuideSettingsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  @Bindable var settings: AppSettings
  @State private var selectedGestureIndex: Int = 0
  @State private var animationReplayToken: Int = 0

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var useRegularSheetLayout: Bool {
    UIDevice.current.userInterfaceIdiom == .pad || (horizontalSizeClass == .regular && verticalSizeClass != .compact)
  }

  private var activeGestureItems: [GestureAction.Behavior] {
    GestureAction.behaviors(for: settings.interactionMode)
  }

  private var selectedGesture: GestureAction.Behavior {
    let items = activeGestureItems
    let safeIndex = min(max(0, selectedGestureIndex), max(0, items.count - 1))
    return items[safeIndex]
  }

  var body: some View {
    VStack(spacing: 0) {
      settingsSubpageHeader(title: "手势指南", isCompactLandscape: isCompactLandscape) {
        dismiss()
      }

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 6) {
          VStack(spacing: 0) {
            HStack {
              Text("操作方式")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
              Spacer()
              Picker("操作方式", selection: Binding(
                get: { settings.interactionMode },
                set: { newMode in
                  withAnimation(VeilMotion.panel) {
                    settings.interactionMode = newMode
                    selectedGestureIndex = 0
                    animationReplayToken += 1
                  }
                }
              )) {
                ForEach(InteractionMode.allCases) { mode in
                  Text(mode.shortTitle).tag(mode)
                }
              }
              .pickerStyle(.segmented)
              .frame(width: 152)
              .accessibilityIdentifier("gestureGuideInteractionModeMenu")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)

            Divider()

            HStack(alignment: .center, spacing: 10) {
              gestureMenuList
                .frame(maxWidth: .infinity, alignment: .leading)

              GestureIllustrationView(
                behavior: selectedGesture,
                replayToken: animationReplayToken
              )
              .frame(
                width: (useRegularSheetLayout || isCompactLandscape) ? 168 : 142,
                height: isCompactLandscape ? 216 : 236
              )
            }
            .padding(10)
          }
          .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

          Text(GestureAction.footerText(for: settings.interactionMode))
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 28)
        .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
        .frame(maxWidth: .infinity)
      }
      .veilCrispSheetScrollView()
    }
    .veilSolidGroupedSheetCanvas()
    .toolbar(.hidden, for: .navigationBar)
    #if DEBUG
    .onReceive(NotificationCenter.default.publisher(for: .veilDebugCommand)) { note in
      guard ProcessInfo.processInfo.arguments.contains("-ui-test-hooks"),
            let cmd = note.object as? String
      else { return }
      if cmd == "settingsMode:touchscreen" {
        settings.interactionMode = .touchscreen
        selectedGestureIndex = 0
        animationReplayToken += 1
      } else if cmd == "settingsMode:trackpad" {
        settings.interactionMode = .trackpad
        selectedGestureIndex = 0
        animationReplayToken += 1
      } else if cmd.hasPrefix("settingsGesture:") {
        if let idx = Int(cmd.dropFirst("settingsGesture:".count)), idx >= 0, idx < 6 {
          selectedGestureIndex = idx
          animationReplayToken += 1
        }
      }
    }
    #endif
  }

  private var gestureMenuList: some View {
    VStack(spacing: 2) {
      ForEach(Array(activeGestureItems.enumerated()), id: \.element.id) { index, item in
        let selected = index == min(selectedGestureIndex, activeGestureItems.count - 1)
        Button {
          withAnimation(VeilMotion.panel) {
            selectedGestureIndex = index
            animationReplayToken += 1
          }
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 1.5) {
              Text(item.title)
                .font(.system(size: 15, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.accentColor : .primary)
              if selected {
                Text(item.subtitle)
                  .font(.system(size: 11.5))
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 11)
          .padding(.vertical, selected ? 8 : 6.5)
          .background(
            selected ? VeilSurface.selectionTint : Color.clear,
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.veilRow)
        .accessibilityIdentifier("gestureGuideRow_\(item.rawValue)")
      }
    }
  }
}

// MARK: - Advanced Engineering Tuning Subpage

private struct AdvancedSettingsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  @Bindable var settings: AppSettings
  let trustedHosts: [TrustedHost]
  let onUpdateHostInteractionMode: ((String, InteractionMode?) -> Void)?

  @AppStorage(AppSettings.clipboardSyncEnabledDefaultsKey) private var clipboardSyncEnabled: Bool = true
  @AppStorage(StreamQualityPreferences.hudEnabledKey) private var streamQualityHUDEnabled: Bool = false
  @AppStorage(StreamQualityPreferences.remoteCameraEnabledKey) private var remoteCameraEnabled: Bool = false
  @AppStorage(StreamQualityPreferences.remoteCameraPositionKey) private var remoteCameraPositionRaw: String = RemoteCameraPosition.front.rawValue
  @AppStorage(AudioJitterStats.liveOverlayDefaultsKey) private var showAudioDiagnosticsStrip: Bool = false

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var remoteCameraPositionBinding: Binding<RemoteCameraPosition> {
    Binding(
      get: { RemoteCameraPosition(rawValue: remoteCameraPositionRaw) ?? .front },
      set: { remoteCameraPositionRaw = $0.rawValue }
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      settingsSubpageHeader(title: "高级", isCompactLandscape: isCompactLandscape) {
        dismiss()
      }

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 20) {
          audioTuningSection
          displayAndInputSection
          peripheralsSection

          if !trustedHosts.isEmpty {
            deviceModesSection
          }

          diagnosticsOverlaysSection
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 28)
        .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
        .frame(maxWidth: .infinity)
      }
      .veilCrispSheetScrollView()
    }
    .veilSolidGroupedSheetCanvas()
    .toolbar(.hidden, for: .navigationBar)
    .onAppear {
      if settings.clipboardSyncEnabled != clipboardSyncEnabled {
        clipboardSyncEnabled = settings.clipboardSyncEnabled
      }
    }
    .onChange(of: clipboardSyncEnabled) { _, newValue in
      if settings.clipboardSyncEnabled != newValue {
        settings.clipboardSyncEnabled = newValue
      }
    }
    .onChange(of: settings.clipboardSyncEnabled) { _, newValue in
      if clipboardSyncEnabled != newValue {
        clipboardSyncEnabled = newValue
      }
    }
  }

  private var audioTuningSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("音频调优")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 12) {
          Text("传输模式")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer(minLength: 12)
          Picker("传输模式", selection: $settings.audioDeliveryMode) {
            ForEach(AudioDeliveryMode.allDisplayCases, id: \.self) { mode in
              Text(mode.displayTitle).tag(mode)
            }
          }
          .pickerStyle(.menu)
          .labelsHidden()
          .menuOrder(.fixed)
          .font(.system(size: 15))
          .tint(.secondary)
          .fixedSize(horizontal: true, vertical: false)
          .accessibilityIdentifier("audioDeliveryModeMenu")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        HStack(spacing: 12) {
          Text("音质档位")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer(minLength: 12)
          Picker("音质档位", selection: $settings.preferredAudioProfile) {
            ForEach(AudioQualityPreference.allCases) { profile in
              Text(profile.title).tag(profile)
            }
          }
          .pickerStyle(.menu)
          .labelsHidden()
          .menuOrder(.fixed)
          .font(.system(size: 15))
          .tint(.secondary)
          .fixedSize(horizontal: true, vertical: false)
          .accessibilityIdentifier("audioQualityProfileMenu")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        Toggle(isOn: $settings.allowAudioMixWithOthers) {
          Text("允许与其他音频混音")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("audioMixWithOthersToggle")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("默认采用音质优先（可靠零丢包 + 160 ms 缓冲）、自动档位（局域网无损 / 广域网 Opus）与 48 kHz 独占输出，通常无需调整。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.top, 2)
    }
  }

  private var displayAndInputSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("显示与输入")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 12) {
          Text("默认分辨率")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer(minLength: 12)
          Picker("默认分辨率", selection: $settings.defaultDisplayPreset) {
            ForEach(DisplayPreset.allCases) { preset in
              Text(preset.title).tag(preset)
            }
          }
          .pickerStyle(.menu)
          .labelsHidden()
          .menuOrder(.fixed)
          .font(.system(size: 15))
          .tint(.secondary)
          .fixedSize(horizontal: true, vertical: false)
          .accessibilityIdentifier("defaultDisplayPresetMenu")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        Toggle(isOn: $settings.adaptiveDataSaver) {
          Text("蜂窝网络自适应省流量")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("adaptiveDataSaverToggle")

        Divider().padding(.leading, 16)

        Toggle(isOn: $settings.autoShowKeyboardOnTextInput) {
          Text("跟随文本焦点自动弹收键盘")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("autoShowKeyboardToggle")

        Divider().padding(.leading, 16)

        Toggle(isOn: $clipboardSyncEnabled) {
          Text("双向剪贴板同步")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("clipboardSyncToggle")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var peripheralsSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("外设与实验功能")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        Toggle(isOn: $remoteCameraEnabled.animation(VeilMotion.control)) {
          Text("iPhone 作为 Mac 摄像头")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("remoteCameraToggle")

        if remoteCameraEnabled {
          Group {
            Divider().padding(.leading, 16)

            HStack(spacing: 12) {
              Text("默认摄像头镜头")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
              Spacer(minLength: 12)
              Picker("默认摄像头镜头", selection: remoteCameraPositionBinding) {
                ForEach(RemoteCameraPosition.allCases) { position in
                  Text(position.title).tag(position)
                }
              }
              .pickerStyle(.menu)
              .labelsHidden()
              .menuOrder(.fixed)
              .font(.system(size: 15))
              .tint(.secondary)
              .fixedSize(horizontal: true, vertical: false)
              .accessibilityIdentifier("remoteCameraPositionMenu")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
          }
          .transition(.opacity)
        }
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var deviceModesSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("设备独立操作方式")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        ForEach(Array(trustedHosts.enumerated()), id: \.element.hostKey) { index, host in
          HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
              Text(host.displayName)
                .font(.system(size: 15.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
              Text(host.primaryAddressLabel)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 12)
            Picker(
              "操作方式",
              selection: Binding<InteractionMode?>(
                get: { settings.customInteractionMode(for: host.hostKey) },
                set: { newMode in
                  if let newMode {
                    settings.setInteractionMode(newMode, for: host.hostKey)
                  } else {
                    settings.clearCustomInteractionMode(for: host.hostKey)
                  }
                  onUpdateHostInteractionMode?(host.hostKey, newMode)
                }
              )
            ) {
              Text("跟随默认（\(settings.interactionMode.shortTitle)）")
                .tag(InteractionMode?.none)
              ForEach(InteractionMode.allCases) { mode in
                Text(mode.title)
                  .tag(InteractionMode?.some(mode))
              }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .menuOrder(.fixed)
            .font(.system(size: 14))
            .tint(.secondary)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("deviceModePicker_\(host.shortKey)")
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 54)

          if index + 1 < trustedHosts.count {
            Divider().padding(.leading, 16)
          }
        }
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var diagnosticsOverlaysSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("调试悬浮层")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        Toggle(isOn: $streamQualityHUDEnabled) {
          Text("串流质量悬浮窗")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("streamQualityHUDToggle")

        Divider().padding(.leading, 16)

        Toggle(isOn: $showAudioDiagnosticsStrip) {
          Text("悬浮音频诊断条")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("audioDiagnosticsStripToggle")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("开启后在会话画面叠加实时帧率、码率或音频缓冲状态，不拦截画面触控。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.top, 2)
    }
  }
}

// MARK: - Unified Card-Style Diagnostics Subpage

private struct DiagnosticsSettingsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  let identity: LoadedIdentity
  let trustedCount: Int
  @Bindable var tailnetService: TailnetService

  @State private var copiedKey = false
  @State private var copiedSystemIP = false
  @State private var copiedEmbeddedIP = false

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  var body: some View {
    let tailscaleSummary = TailscaleChannelPresentation.summary(for: tailnetService)
    let systemChannel = TailscaleChannelPresentation.systemChannel(for: tailnetService)
    let embeddedChannel = TailscaleChannelPresentation.embeddedChannel(for: tailnetService)

    VStack(spacing: 0) {
      settingsSubpageHeader(title: "关于与诊断", isCompactLandscape: isCompactLandscape) {
        dismiss()
      }

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 20) {
          // Protocol & App Status
          VStack(alignment: .leading, spacing: 6) {
            Text("连接与版本")
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)

            VStack(spacing: 0) {
              infoRow(title: "传输协议", value: "Veil v0.1.4 (5988)")
              Divider().padding(.leading, 16)
              infoRow(title: "已配对 Mac", value: "\(trustedCount) 台")
            }
            .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
          }

          // Tailscale Channel Overview + Independent System / Embedded Rows
          VStack(alignment: .leading, spacing: 6) {
            Text("Tailscale 通道")
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)

            VStack(spacing: 0) {
              tailscaleSummaryRow(tailscaleSummary)
              Divider().padding(.leading, 16)
              tailscaleSystemRow(systemChannel)
              Divider().padding(.leading, 16)
              tailscaleEmbeddedRow(embeddedChannel)
            }
            .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            Text(tailscaleSummary.detail)
              .font(.system(size: 12.5))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)
          }

          // Device Key Fingerprint
          VStack(alignment: .leading, spacing: 6) {
            Text("本机 P-256 设备指纹")
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)

            VStack(alignment: .leading, spacing: 12) {
              Text(identity.key)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

              HStack {
                Text("存储：\(identity.backend.displayName)")
                  .font(.system(size: 12.5))
                  .foregroundStyle(.secondary)
                Spacer()
                Button {
                  UIPasteboard.general.string = identity.key
                  withAnimation(VeilMotion.control) {
                    copiedKey = true
                  }
                  Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation(VeilMotion.control) {
                      copiedKey = false
                    }
                  }
                } label: {
                  Label(copiedKey ? "已复制" : "复制指纹", systemImage: copiedKey ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(copiedKey ? VeilSurface.onlineGreen : Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.veilControl)
              }
            }
            .padding(16)
            .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 28)
        .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
        .frame(maxWidth: .infinity)
      }
      .veilCrispSheetScrollView()
    }
    .veilSolidGroupedSheetCanvas()
    .toolbar(.hidden, for: .navigationBar)
    .onAppear {
      tailnetService.refreshSystemStatus()
    }
  }

  private func infoRow(title: String, value: String) -> some View {
    HStack {
      Text(title)
        .font(.system(size: 16))
        .foregroundStyle(.primary)
      Spacer()
      Text(value)
        .font(.system(size: 15))
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 48)
  }

  private func tailscaleSummaryRow(_ summary: TailscaleChannelPresentation.Summary) -> some View {
    let dotColor: Color = if summary.isError {
      VeilSurface.errorRed
    } else if summary.isWarning {
      Color.orange
    } else if summary.isReady {
      VeilSurface.onlineGreen
    } else {
      Color.secondary.opacity(0.45)
    }
    let statusColor: Color = if summary.isError {
      VeilSurface.errorRed
    } else if summary.isWarning {
      Color.orange
    } else if summary.isReady {
      VeilSurface.onlineGreen
    } else {
      .secondary
    }

    return HStack(spacing: 12) {
      Text("通道状态")
        .font(.system(size: 16))
        .foregroundStyle(.primary)
      Spacer(minLength: 8)
      HStack(spacing: 6) {
        Circle()
          .fill(dotColor)
          .frame(width: 8, height: 8)
        Text(summary.headline)
          .font(.system(size: 14.5, weight: .medium))
          .foregroundStyle(statusColor)
          .multilineTextAlignment(.trailing)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .frame(minHeight: 48)
    .accessibilityIdentifier("diagnosticsTailscaleSummary")
  }

  private func tailscaleSystemRow(_ channel: TailscaleChannelPresentation.SystemChannelDisplay) -> some View {
    HStack(alignment: .center, spacing: 12) {
      Text("系统 / Surge 通道")
        .font(.system(size: 16))
        .foregroundStyle(.primary)
      Spacer(minLength: 8)
      if let ip = channel.copyableIP {
        copyableIPButton(ip: ip, copied: $copiedSystemIP)
      } else {
        VStack(alignment: .trailing, spacing: 2) {
          Text(channel.statusText)
            .font(.system(size: 14.5, weight: channel.isPositive ? .medium : .regular))
            .foregroundStyle(channel.isPositive ? VeilSurface.onlineGreen : .secondary)
            .multilineTextAlignment(.trailing)
          if let detail = channel.detailText {
            Text(detail)
              .font(.system(size: 12).monospacedDigit())
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.trailing)
          }
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .frame(minHeight: 48)
    .accessibilityIdentifier("diagnosticsSystemTailscaleRow")
  }

  private func tailscaleEmbeddedRow(_ channel: TailscaleChannelPresentation.EmbeddedChannelDisplay) -> some View {
    let statusColor: Color = if channel.isError {
      VeilSurface.errorRed
    } else if channel.isWarning {
      Color.orange
    } else if channel.isPositive {
      VeilSurface.onlineGreen
    } else {
      .secondary
    }

    return HStack(alignment: .center, spacing: 12) {
      Text("应用内内置节点")
        .font(.system(size: 16))
        .foregroundStyle(.primary)
      Spacer(minLength: 8)
      if let ip = channel.copyableIP {
        copyableIPButton(ip: ip, copied: $copiedEmbeddedIP)
      } else {
        Text(channel.statusText)
          .font(.system(size: 14.5, weight: channel.isPositive ? .medium : .regular))
          .foregroundStyle(statusColor)
          .multilineTextAlignment(.trailing)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .frame(minHeight: 48)
    .accessibilityIdentifier("diagnosticsEmbeddedTailscaleRow")
  }

  private func copyableIPButton(ip: String, copied: Binding<Bool>) -> some View {
    Button {
      UIPasteboard.general.string = ip
      withAnimation(VeilMotion.control) {
        copied.wrappedValue = true
      }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(1.5))
        withAnimation(VeilMotion.control) {
          copied.wrappedValue = false
        }
      }
    } label: {
      HStack(spacing: 6) {
        Text(ip)
          .font(.system(size: 14.5).monospacedDigit())
          .foregroundStyle(.secondary)
        Image(systemName: copied.wrappedValue ? "checkmark" : "doc.on.doc")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(copied.wrappedValue ? VeilSurface.onlineGreen : Color.accentColor)
          .contentTransition(.symbolEffect(.replace))
      }
    }
    .buttonStyle(.veilCompactIcon)
  }
}

struct RegularFittedPresentation: ViewModifier {
  let enabled: Bool

  func body(content: Content) -> some View {
    if enabled {
      content.presentationSizing(.fitted)
    } else {
      content
    }
  }
}
