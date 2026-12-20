import PinnaceProtocol
import SwiftUI
import UIKit

private struct EditableEndpointDraft: Identifiable, Hashable {
  let id = UUID()
  var host: String
  var port: String

  init(endpoint: HostEndpoint) {
    self.host = endpoint.host
    self.port = endpoint.port == Relay.defaultPort ? "" : "\(endpoint.port)"
  }

  init(host: String = "", port: String = "") {
    self.host = host
    self.port = port
  }
}

/// Shared, log-free password persistence helpers for `HostEditSheetView` (uses the exact same `HostPasswordStore` as Face ID unlock).
public enum HostEditPasswordAction {
  public enum PasswordError: LocalizedError, Equatable {
    case emptyHostKey
    case emptyPassword

    public var errorDescription: String? {
      switch self {
      case .emptyHostKey:
        "缺少设备标识，无法保存密码。"
      case .emptyPassword:
        "请输入 Mac 登录密码。"
      }
    }
  }

  @discardableResult
  public static func save(
    password: String,
    for hostKey: String,
    store: HostPasswordStore = .shared
  ) throws -> StorageBackend {
    guard !hostKey.isEmpty else {
      throw PasswordError.emptyHostKey
    }
    guard !password.isEmpty else {
      throw PasswordError.emptyPassword
    }
    return try store.savePassword(password, for: hostKey)
  }

  @discardableResult
  public static func clear(
    for hostKey: String,
    store: HostPasswordStore = .shared
  ) -> Bool {
    guard !hostKey.isEmpty else { return false }
    store.deletePassword(for: hostKey)
    return !store.hasSavedPassword(for: hostKey)
  }
}

/// Lightweight sheet for editing a paired Mac's display name, pin state, prioritized connection addresses,
/// per-device quality settings, landscape Dynamic Island shortcuts, interaction mode, and Face ID unlock password.
public struct HostEditSheetView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  public let host: TrustedHost
  public let globalDefaultMode: InteractionMode
  public let currentCustomMode: InteractionMode?
  public let reconnectOnSave: Bool
  public let canSaveWithoutAddresses: Bool
  public let trustedStore: TrustedHostStore
  public let settings: AppSettings?
  public let passwordStore: HostPasswordStore
  public let onIslandShortcutsChanged: ((HostIslandShortcuts) -> Void)?
  public let onQualitySettingsChanged: ((HostQualitySettings) -> Void)?
  public let onSave: (
    _ customName: String?,
    _ addresses: [HostEndpoint],
    _ interactionMode: InteractionMode?,
    _ isPinned: Bool,
    _ shouldReconnect: Bool
  ) -> Void
  public let onRemove: (() -> Void)?

  @State private var nameDraft: String
  @State private var isPinned: Bool
  @State private var selectedMode: InteractionMode?
  @State private var addressDrafts: [EditableEndpointDraft]
  @State private var qualityDraft: HostQualitySettings
  @State private var islandShortcutsDraft: HostIslandShortcuts
  @State private var editingIslandSlot: IslandShortcutSlot? = nil
  @State private var biometricUnlockEnabled: Bool
  @State private var hasSavedPassword: Bool
  @State private var showingPasswordEditor = false
  @State private var showingClearPasswordConfirm = false
  @State private var macAddressDraft: String
  @State private var broadcastSubnetDraft: String
  @State private var autoReconnectAfterReboot: Bool
  @State private var isSendingWakePacket: Bool = false
  @State private var wakeFeedbackMessage: String? = nil
  @State private var wakeFeedbackIsError: Bool = false
  @State private var validationError: String?
  @State private var showingRemoveConfirm = false

  public init(
    host: TrustedHost,
    globalDefaultMode: InteractionMode,
    currentCustomMode: InteractionMode?,
    reconnectOnSave: Bool = false,
    canSaveWithoutAddresses: Bool = false,
    trustedStore: TrustedHostStore = TrustedHostStore(),
    settings: AppSettings? = nil,
    passwordStore: HostPasswordStore = .shared,
    initialIslandShortcuts: HostIslandShortcuts? = nil,
    initialQualitySettings: HostQualitySettings? = nil,
    onIslandShortcutsChanged: ((HostIslandShortcuts) -> Void)? = nil,
    onQualitySettingsChanged: ((HostQualitySettings) -> Void)? = nil,
    onSave: @escaping (String?, [HostEndpoint], InteractionMode?, Bool, Bool) -> Void,
    onRemove: (() -> Void)? = nil
  ) {
    self.host = host
    self.globalDefaultMode = globalDefaultMode
    self.currentCustomMode = currentCustomMode
    self.reconnectOnSave = reconnectOnSave
    self.canSaveWithoutAddresses = canSaveWithoutAddresses
    self.trustedStore = trustedStore
    self.settings = settings
    self.passwordStore = passwordStore
    self.onIslandShortcutsChanged = onIslandShortcutsChanged
    self.onQualitySettingsChanged = onQualitySettingsChanged
    self.onSave = onSave
    self.onRemove = onRemove
    self._nameDraft = State(initialValue: host.customName ?? "")
    self._isPinned = State(initialValue: host.isPinned)
    self._selectedMode = State(initialValue: currentCustomMode)
    let drafts = host.addresses.map { EditableEndpointDraft(endpoint: $0) }
    self._addressDrafts = State(initialValue: drafts.isEmpty ? [EditableEndpointDraft()] : drafts)
    let resolvedQuality = initialQualitySettings
      ?? settings?.qualitySettings(for: host.hostKey)
      ?? host.resolvedQualitySettings
    self._qualityDraft = State(initialValue: resolvedQuality)
    let resolvedShortcuts = initialIslandShortcuts
      ?? settings?.islandShortcuts(for: host.hostKey)
      ?? host.resolvedIslandShortcuts
    self._islandShortcutsDraft = State(initialValue: resolvedShortcuts)
    self._biometricUnlockEnabled = State(
      initialValue: passwordStore.isBiometricUnlockEnabled(for: host.hostKey)
    )
    self._hasSavedPassword = State(
      initialValue: passwordStore.hasSavedPassword(for: host.hostKey)
    )
    self._macAddressDraft = State(initialValue: host.macAddress ?? "")
    self._broadcastSubnetDraft = State(initialValue: host.broadcastSubnet ?? "")
    self._autoReconnectAfterReboot = State(initialValue: host.isAutoReconnectAfterRebootEnabled)
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var useRegularSheetLayout: Bool {
    UIDevice.current.userInterfaceIdiom == .pad || (horizontalSizeClass == .regular && verticalSizeClass != .compact)
  }

  private var resolvedEndpoints: [HostEndpoint] {
    var result: [HostEndpoint] = []
    var seen = Set<HostEndpoint>()
    for draft in addressDrafts {
      let trimmedHost = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedHost.isEmpty else { continue }
      let port = UInt16(draft.port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? Relay.defaultPort
      let endpoint = HostEndpoint(host: trimmedHost, port: port)
      if seen.insert(endpoint).inserted {
        result.append(endpoint)
      }
    }
    return result
  }

  private var canSave: Bool {
    !resolvedEndpoints.isEmpty || (canSaveWithoutAddresses && !host.hostKey.isEmpty)
  }

  public var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        headerBar

        ScrollView(showsIndicators: false) {
          VStack(alignment: .leading, spacing: 18) {
            identityAndPinSection
            addressesSection
            qualitySection
            islandShortcutsSection
            interactionModeSection
            biometricUnlockSection
            recoveryAndWakeSection

            if let validationError {
              Text(validationError)
                .font(.footnote)
                .foregroundStyle(VeilSurface.errorRed)
                .padding(.horizontal, 8)
                .transition(.opacity)
            }

            if onRemove != nil {
              removeDeviceSection
            }
          }
          .padding(.horizontal, 16)
          .padding(.top, 8)
          .padding(.bottom, 28)
          .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
          .frame(maxWidth: .infinity)
        }
        .veilCrispSheetScrollView()
      }

      if showingClearPasswordConfirm {
        VeilBottomCardModalOverlay(
          isDark: colorScheme == .dark,
          isInsideSheet: true,
          accessibilityIdentifier: "clearPasswordConfirmBottomCard",
          onDismissBackdrop: {
            withAnimation(VeilMotion.emphasis) {
              showingClearPasswordConfirm = false
            }
          }
        ) { isCompactLandscapeCard in
          VeilActionBottomCardContent(
            symbolName: "key.slash",
            symbolTint: VeilSurface.errorRed,
            title: "清除「\(host.displayName)」的已保存密码？",
            message: "清除后下次解锁该 Mac 锁屏时需要手动输入登录密码。",
            actions: [
              VeilBottomCardAction(
                title: "清除密码",
                role: .destructive,
                accessibilityIdentifier: "confirmClearPasswordButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  showingClearPasswordConfirm = false
                }
                _ = HostEditPasswordAction.clear(for: host.hostKey, store: passwordStore)
                withAnimation(VeilMotion.control) {
                  hasSavedPassword = passwordStore.hasSavedPassword(for: host.hostKey)
                }
              },
              VeilBottomCardAction(
                title: "取消",
                role: .cancel,
                accessibilityIdentifier: "cancelClearPasswordButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  showingClearPasswordConfirm = false
                }
              },
            ],
            isDark: colorScheme == .dark,
            isCompactLandscape: isCompactLandscapeCard
          )
        }
        .zIndex(10)
      } else if showingRemoveConfirm {
        VeilBottomCardModalOverlay(
          isDark: colorScheme == .dark,
          isInsideSheet: true,
          accessibilityIdentifier: "editRemoveHostConfirmBottomCard",
          onDismissBackdrop: {
            withAnimation(VeilMotion.emphasis) {
              showingRemoveConfirm = false
            }
          }
        ) { isCompactLandscapeCard in
          VeilActionBottomCardContent(
            symbolName: "trash",
            symbolTint: VeilSurface.errorRed,
            title: "移除「\(host.displayName)」？",
            message: "移除后将清除本地配对信息，下次连接需要重新配对。",
            actions: [
              VeilBottomCardAction(
                title: "移除设备",
                role: .destructive,
                accessibilityIdentifier: "confirmEditRemoveHostButton"
              ) {
                showingRemoveConfirm = false
                dismiss()
                onRemove?()
              },
              VeilBottomCardAction(
                title: "取消",
                role: .cancel,
                accessibilityIdentifier: "cancelEditRemoveHostButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  showingRemoveConfirm = false
                }
              },
            ],
            isDark: colorScheme == .dark,
            isCompactLandscape: isCompactLandscapeCard
          )
        }
        .zIndex(10)
      }
    }
    .animation(VeilMotion.emphasis, value: showingClearPasswordConfirm)
    .animation(VeilMotion.emphasis, value: showingRemoveConfirm)
    .frame(
      minWidth: useRegularSheetLayout ? 480 : nil,
      idealWidth: useRegularSheetLayout ? 500 : nil,
      minHeight: useRegularSheetLayout ? 560 : nil,
      idealHeight: useRegularSheetLayout ? 600 : nil
    )
    .veilSolidGroupedSheetCanvas()
    .sheet(isPresented: $showingPasswordEditor) {
      HostPasswordEditorSheet(
        hostDisplayName: host.displayName,
        hostKey: host.hostKey,
        biometryDisplayName: passwordStore.biometryKind.displayName,
        hasExistingPassword: hasSavedPassword,
        passwordStore: passwordStore
      ) {
        let nowHasSaved = passwordStore.hasSavedPassword(for: host.hostKey)
        if nowHasSaved && !hasSavedPassword {
          biometricUnlockEnabled = true
          passwordStore.setBiometricUnlockEnabled(true, for: host.hostKey)
        }
        withAnimation(VeilMotion.control) {
          hasSavedPassword = nowHasSaved
        }
      }
      .presentationDetents([.medium])
      .presentationDragIndicator(.visible)
    }
    .sheet(item: $editingIslandSlot) { slot in
      IslandShortcutSlotEditorSheet(
        slot: slot,
        slotCount: islandShortcutsDraft.slotCount,
        currentAction: islandShortcutsDraft.action(for: slot),
        muteHostAudio: settings?.muteHostAudio ?? true
      ) { newAction in
        withAnimation(VeilMotion.control) {
          islandShortcutsDraft = islandShortcutsDraft.updating(slot: slot, to: newAction)
        }
        persistIslandShortcutsImmediately(islandShortcutsDraft)
      }
      .veilLiquidGlassSheetDetents([.large], enabled: !useRegularSheetLayout && !isCompactLandscape)
      .modifier(
        AdaptiveSheetPresentationSizing(
          useRegularFitted: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscape
        )
      )
    }
  }

  // MARK: - Header

  private var headerBar: some View {
    SystemGlassContainer(spacing: 10) {
      HStack {
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .systemGlassCircle(interactive: true)
        }
        .buttonStyle(.veilCompactIcon)
        .accessibilityLabel("取消")
        .accessibilityIdentifier("editHostCancelButton")

        Spacer()

        Text("编辑设备")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)

        Spacer()

        Button {
          saveChanges()
        } label: {
          if #available(iOS 26.0, *) {
            Image(systemName: reconnectOnSave ? "arrow.clockwise" : "checkmark")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(canSave ? Color.white : Color(uiColor: .tertiaryLabel))
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: canSave, tint: canSave ? Color.accentColor : nil)
          } else {
            Image(systemName: reconnectOnSave ? "arrow.clockwise" : "checkmark")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(canSave ? Color.white : Color(uiColor: .tertiaryLabel))
              .frame(width: 36, height: 36)
              .background {
                if canSave {
                  Circle().fill(Color.accentColor)
                } else {
                  Circle().fill(.regularMaterial)
                }
              }
          }
        }
        .buttonStyle(.veilCompactIcon)
        .disabled(!canSave)
        .accessibilityLabel(reconnectOnSave ? "重连" : "保存")
        .accessibilityIdentifier("editHostSaveButton")
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, isCompactLandscape ? 6 : 10)
    .background(VeilSurface.groupedSheetBackground)
  }

  // MARK: - Sections

  private var identityAndPinSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("名称与置顶")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 12) {
          Text("显示名称")
            .font(.system(size: 16))
            .foregroundStyle(.primary)

          TextField(host.name, text: $nameDraft)
            .font(.system(size: 16))
            .multilineTextAlignment(.trailing)
            .foregroundStyle(.primary)
            .accessibilityIdentifier("editHostNameField")

          if !nameDraft.isEmpty {
            Button {
              withAnimation(VeilMotion.clearButton) {
                nameDraft = ""
              }
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.tertiary)
            }
            .buttonStyle(.veilCompactIcon)
          }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        Toggle(isOn: $isPinned) {
          HStack(spacing: 8) {
            Image(systemName: "pin.fill")
              .font(.system(size: 14))
              .foregroundStyle(isPinned ? Color.accentColor : .secondary)
            Text("置顶到首页最前")
              .font(.system(size: 16))
              .foregroundStyle(.primary)
          }
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("editHostPinToggle")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      if !host.hostKey.isEmpty {
        Text("原设备名：\(host.name) · 指纹 \(host.shortKey)")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
      }
    }
  }

  private var addressesSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("连接地址（按优先顺序）")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
        Spacer()
        Button {
          withAnimation(VeilMotion.control) {
            addressDrafts.append(EditableEndpointDraft())
            validationError = nil
          }
        } label: {
          Label("添加地址", systemImage: "plus")
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.veilControl)
        .accessibilityIdentifier("editHostAddAddressButton")
      }
      .padding(.horizontal, 6)

      VStack(spacing: 0) {
        ForEach(Array(addressDrafts.enumerated()), id: \.element.id) { index, draft in
          HStack(spacing: 8) {
            Text("\(index + 1)")
              .font(.system(size: 12, weight: .semibold).monospacedDigit())
              .foregroundStyle(.secondary)
              .frame(width: 20, height: 20)
              .background(VeilSurface.groupedSheetSubcardBackground, in: Circle())

            TextField("mac.local 或 192.168.1.20", text: hostBinding(at: index))
              .font(.system(size: 15.5))
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .keyboardType(.URL)
              .accessibilityIdentifier("editAddressHost_\(index)")

            HStack(spacing: 2) {
              Text(":")
                .font(.system(size: 15))
                .foregroundStyle(draft.port.isEmpty ? Color(uiColor: .tertiaryLabel) : .secondary)

              TextField("5988", text: $addressDrafts[index].port)
                .font(.system(size: 15))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 46, alignment: .trailing)
                .accessibilityIdentifier("editAddressPort_\(index)")
            }

            if addressDrafts.count > 1 {
              HStack(spacing: 2) {
                Button {
                  moveAddress(from: index, offset: -1)
                } label: {
                  Image(systemName: "chevron.up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(index == 0 ? Color(uiColor: .quaternaryLabel) : .secondary)
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.veilCompactIcon)
                .disabled(index == 0)

                Button {
                  moveAddress(from: index, offset: 1)
                } label: {
                  Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(index == addressDrafts.count - 1 ? Color(uiColor: .quaternaryLabel) : .secondary)
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.veilCompactIcon)
                .disabled(index == addressDrafts.count - 1)

                Button(role: .destructive) {
                  withAnimation(VeilMotion.control) {
                    _ = addressDrafts.remove(at: index)
                  }
                } label: {
                  Image(systemName: "minus.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(VeilSurface.errorRed)
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.veilCompactIcon)
              }
            } else if canSaveWithoutAddresses && (!draft.host.isEmpty || !draft.port.isEmpty) {
              Button {
                withAnimation(VeilMotion.clearButton) {
                  addressDrafts[index].host = ""
                  addressDrafts[index].port = ""
                }
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .font(.system(size: 15))
                  .foregroundStyle(.tertiary)
                  .frame(width: 26, height: 28)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.veilCompactIcon)
            }
          }
          .padding(.horizontal, 14)
          .frame(minHeight: 48)

          if index + 1 < addressDrafts.count {
            Divider().padding(.leading, 42)
          }
        }
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text(
        canSaveWithoutAddresses
          ? "支持直接粘贴「IP:端口」自动拆分；留空时将通过 Tailscale 或 Cloudflare 远程连接。"
          : "支持直接粘贴「IP:端口」自动拆分；连接与状态探测将按从上到下的顺序尝试，至少保留 1 条地址。"
      )
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
  }

  private var qualitySection: some View {
    let modeBinding = Binding<HostQualityMode>(
      get: { qualityDraft.mode },
      set: { newMode in
        withAnimation(VeilMotion.control) {
          qualityDraft.mode = newMode
        }
        persistQualitySettingsImmediately(qualityDraft)
      }
    )
    let scaleBinding = Binding<HostQualityScaleOption>(
      get: { qualityDraft.customScale },
      set: { newScale in
        qualityDraft.customScale = newScale
        persistQualitySettingsImmediately(qualityDraft)
      }
    )
    let fpsBinding = Binding<HostQualityFPSOption>(
      get: { qualityDraft.customFPS },
      set: { newFPS in
        qualityDraft.customFPS = newFPS
        persistQualitySettingsImmediately(qualityDraft)
      }
    )
    let bitrateBinding = Binding<HostQualityBitrateOption>(
      get: { qualityDraft.customBitrate },
      set: { newBitrate in
        qualityDraft.customBitrate = newBitrate
        persistQualitySettingsImmediately(qualityDraft)
      }
    )

    return VStack(alignment: .leading, spacing: 6) {
      Text("画质配置")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 12) {
          Text("画质模式")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer(minLength: 12)
          Picker("画质模式", selection: modeBinding) {
            ForEach(HostQualityMode.allCases) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .pickerStyle(.menu)
          .labelsHidden()
          .menuOrder(.fixed)
          .font(.system(size: 15))
          .tint(.secondary)
          .fixedSize(horizontal: true, vertical: false)
          .accessibilityIdentifier("editHostQualityModePicker")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        if qualityDraft.mode == .custom {
          Group {
            Divider().padding(.leading, 16)

            HStack(spacing: 12) {
              Text("清晰度缩放")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
              Spacer(minLength: 12)
              Picker("清晰度缩放", selection: scaleBinding) {
                ForEach(HostQualityScaleOption.allCases) { option in
                  Text(option.title).tag(option)
                }
              }
              .pickerStyle(.menu)
              .labelsHidden()
              .menuOrder(.fixed)
              .font(.system(size: 15))
              .tint(.secondary)
              .fixedSize(horizontal: true, vertical: false)
              .accessibilityIdentifier("editHostQualityScalePicker")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)

            Divider().padding(.leading, 16)

            HStack(spacing: 12) {
              Text("目标帧率")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
              Spacer(minLength: 12)
              Picker("目标帧率", selection: fpsBinding) {
                ForEach(HostQualityFPSOption.allCases) { option in
                  Text(option.title).tag(option)
                }
              }
              .pickerStyle(.menu)
              .labelsHidden()
              .menuOrder(.fixed)
              .font(.system(size: 15))
              .tint(.secondary)
              .fixedSize(horizontal: true, vertical: false)
              .accessibilityIdentifier("editHostQualityFPSPicker")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)

            Divider().padding(.leading, 16)

            HStack(spacing: 12) {
              Text("码率上限")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
              Spacer(minLength: 12)
              Picker("码率上限", selection: bitrateBinding) {
                ForEach(HostQualityBitrateOption.allCases) { option in
                  Text(option.title).tag(option)
                }
              }
              .pickerStyle(.menu)
              .labelsHidden()
              .menuOrder(.fixed)
              .font(.system(size: 15))
              .tint(.secondary)
              .fixedSize(horizontal: true, vertical: false)
              .accessibilityIdentifier("editHostQualityBitratePicker")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
          }
          .transition(.opacity)
        }
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text(qualityDraft.mode.subtitle)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
    .animation(VeilMotion.control, value: qualityDraft.mode)
  }

  private var islandShortcutsSection: some View {
    let slotCountBinding = Binding<IslandShortcutSlotCount>(
      get: { islandShortcutsDraft.slotCount },
      set: { newCount in
        guard islandShortcutsDraft.slotCount != newCount else { return }
        withAnimation(VeilMotion.control) {
          islandShortcutsDraft = islandShortcutsDraft.updating(slotCount: newCount)
        }
        persistIslandShortcutsImmediately(islandShortcutsDraft)
      }
    )

    return VStack(alignment: .leading, spacing: 6) {
      Text("横屏灵动岛快捷方式")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 12) {
          Text("槽位数量")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer(minLength: 12)
          Picker("槽位数量", selection: slotCountBinding) {
            ForEach(IslandShortcutSlotCount.allCases) { count in
              Text(count.title).tag(count)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .frame(width: 136)
          .accessibilityIdentifier("editHostIslandSlotCountPicker")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        IslandShortcutDiagramView(
          shortcuts: islandShortcutsDraft,
          muteHostAudio: settings?.muteHostAudio ?? true
        ) { slot in
          editingIslandSlot = slot
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("点击示意图中任意槽位可配置预设或自定义组合快捷键；连接中长按按钮也可直接替换。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
    .animation(VeilMotion.control, value: islandShortcutsDraft.slotCount)
  }

  private var interactionModeSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("单机操作方式")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      HStack {
        Text("操作方式")
          .font(.system(size: 16))
          .foregroundStyle(.primary)
        Spacer()
        Menu {
          Button {
            selectedMode = nil
          } label: {
            if selectedMode == nil {
              Label("跟随全局默认（\(globalDefaultMode.shortTitle)）", systemImage: "checkmark")
            } else {
              Text("跟随全局默认（\(globalDefaultMode.shortTitle)）")
            }
          }

          ForEach(InteractionMode.allCases) { mode in
            Button {
              selectedMode = mode
            } label: {
              if selectedMode == mode {
                Label(mode.title, systemImage: "checkmark")
              } else {
                Text(mode.title)
              }
            }
          }
        } label: {
          HStack(spacing: 4) {
            Text(selectedMode?.title ?? "跟随全局默认（\(globalDefaultMode.shortTitle)）")
              .font(.system(size: 15))
              .foregroundStyle(.secondary)
            Image(systemName: "chevron.up.chevron.down")
              .font(.system(size: 11.5, weight: .medium))
              .foregroundStyle(.secondary)
          }
          .padding(.vertical, 6)
          .contentShape(Rectangle())
        }
        .accessibilityIdentifier("editHostModeMenu")
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 48)
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var biometricUnlockSection: some View {
    let biometry = passwordStore.biometryKind
    let toggleTitle = biometry == .faceID ? "面容 ID 自动解锁" : "\(biometry.displayName)自动解锁"
    return VStack(alignment: .leading, spacing: 6) {
      Text("登录密码（\(biometry.displayName)解锁）")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Image(systemName: hasSavedPassword ? "checkmark.shield.fill" : "lock.fill")
            .font(.system(size: 15))
            .foregroundStyle(hasSavedPassword ? VeilSurface.onlineGreen : .secondary)

          Text(
            hasSavedPassword
              ? "已保存登录密码（\(biometry.displayName)解锁）"
              : "未保存登录密码"
          )
          .font(.system(size: 15.5))
          .foregroundStyle(.primary)

          Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("editHostSavedPasswordStatusRow")

        Divider().padding(.leading, 16)

        Toggle(isOn: $biometricUnlockEnabled) {
          HStack(spacing: 8) {
            Image(systemName: biometry.symbolName)
              .font(.system(size: 15))
              .foregroundStyle(biometricUnlockEnabled ? Color.accentColor : .secondary)
            Text(toggleTitle)
              .font(.system(size: 16))
              .foregroundStyle(.primary)
          }
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .onChange(of: biometricUnlockEnabled) { _, enabled in
          if !host.hostKey.isEmpty {
            passwordStore.setBiometricUnlockEnabled(enabled, for: host.hostKey)
          }
        }
        .accessibilityIdentifier("editHostBiometricToggle")

        Divider().padding(.leading, 16)

        Button {
          showingPasswordEditor = true
        } label: {
          HStack {
            Text(hasSavedPassword ? "修改密码" : "设置密码")
              .font(.system(size: 16))
              .foregroundStyle(host.hostKey.isEmpty ? Color.secondary : Color.accentColor)
            Spacer()
            Image(systemName: "chevron.right")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
        .buttonStyle(.veilRow)
        .disabled(host.hostKey.isEmpty)
        .accessibilityIdentifier("editHostChangePasswordButton")

        if hasSavedPassword {
          Divider().padding(.leading, 16)

          Button(role: .destructive) {
            showingClearPasswordConfirm = true
          } label: {
            HStack {
              Text("清除已保存密码")
                .font(.system(size: 16))
                .foregroundStyle(VeilSurface.errorRed)
              Spacer()
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
          }
          .buttonStyle(.veilRow)
          .accessibilityIdentifier("editHostClearSavedPasswordButton")
        }
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("密码以系统钥匙串保护存储（不会写入日志）。开启后在 Mac 锁屏时可通过\(biometry.displayName)自动填入解锁。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
  }

  private var recoveryAndWakeSection: some View {
    let trimmedMAC = macAddressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasValidMAC = WakeOnLANService.normalizeMACAddress(trimmedMAC) != nil

    return VStack(alignment: .leading, spacing: 6) {
      Text("网络唤醒与断线恢复")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 12) {
          Text("MAC 地址")
            .font(.system(size: 16))
            .foregroundStyle(.primary)

          TextField("AA:BB:CC:DD:EE:FF", text: $macAddressDraft)
            .font(.system(size: 15.5, design: .monospaced))
            .multilineTextAlignment(.trailing)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .foregroundStyle(.primary)
            .onChange(of: macAddressDraft) { _, _ in
              validationError = nil
              wakeFeedbackMessage = nil
            }
            .accessibilityIdentifier("editHostMacAddressField")

          if !macAddressDraft.isEmpty {
            Button {
              withAnimation(VeilMotion.clearButton) {
                macAddressDraft = ""
                wakeFeedbackMessage = nil
              }
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.tertiary)
            }
            .buttonStyle(.veilCompactIcon)
          }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        HStack(spacing: 12) {
          Text("广播子网")
            .font(.system(size: 16))
            .foregroundStyle(.primary)

          TextField("可选，如 192.168.1.255", text: $broadcastSubnetDraft)
            .font(.system(size: 15.5, design: .monospaced))
            .multilineTextAlignment(.trailing)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.numbersAndPunctuation)
            .foregroundStyle(.primary)
            .onChange(of: broadcastSubnetDraft) { _, _ in
              validationError = nil
              wakeFeedbackMessage = nil
            }
            .accessibilityIdentifier("editHostBroadcastSubnetField")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        Toggle(isOn: $autoReconnectAfterReboot) {
          HStack(spacing: 8) {
            Image(systemName: "arrow.trianglehead.2.clockwise")
              .font(.system(size: 14))
              .foregroundStyle(autoReconnectAfterReboot ? Color.accentColor : .secondary)
            Text("Mac 重启后自动重连（最长 5 分钟）")
              .font(.system(size: 15.5))
              .foregroundStyle(.primary)
          }
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("editHostRebootReconnectToggle")

        Divider().padding(.leading, 16)

        Button {
          Task { await sendWakePacketAction(reconnectAfterWake: reconnectOnSave) }
        } label: {
          HStack(spacing: 8) {
            if isSendingWakePacket {
              ProgressView()
                .controlSize(.small)
            } else {
              Image(systemName: "power")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(hasValidMAC ? Color.accentColor : .secondary)
            }
            Text(reconnectOnSave ? "唤醒并立即重连" : "发送唤醒魔术包（WoL）")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(hasValidMAC ? Color.accentColor : .secondary)
            Spacer()
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
        .buttonStyle(.veilRow)
        .disabled(!hasValidMAC || isSendingWakePacket)
        .accessibilityIdentifier("editHostWakeOnLANButton")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      if let wakeFeedbackMessage {
        Text(wakeFeedbackMessage)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(wakeFeedbackIsError ? VeilSurface.errorRed : VeilSurface.onlineGreen)
          .padding(.horizontal, 6)
          .transition(.opacity)
      }

      Text("填写 Mac 网卡 MAC 地址后，可在离线或睡眠时发送局域网魔术包唤醒；留空广播子网时将自动按本机局域网接口与主机 IP 推断。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
    .animation(VeilMotion.control, value: wakeFeedbackMessage)
  }

  private var removeDeviceSection: some View {
    Button(role: .destructive) {
      showingRemoveConfirm = true
    } label: {
      HStack {
        Spacer()
        Text("移除设备")
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(VeilSurface.errorRed)
        Spacer()
      }
      .frame(minHeight: 48)
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
    .buttonStyle(.veilRow)
    .padding(.top, 6)
    .accessibilityIdentifier("editHostRemoveButton")
  }

  // MARK: - Helpers

  private func hostBinding(at index: Int) -> Binding<String> {
    Binding(
      get: {
        guard addressDrafts.indices.contains(index) else { return "" }
        return addressDrafts[index].host
      },
      set: { newValue in
        guard addressDrafts.indices.contains(index) else { return }
        let parsed = EndpointInputParser.splitHostAndPort(newValue)
        if !parsed.port.isEmpty, newValue.contains(":") {
          addressDrafts[index].host = parsed.host
          addressDrafts[index].port = parsed.port
        } else {
          addressDrafts[index].host = newValue
        }
        validationError = nil
      }
    )
  }

  private func moveAddress(from index: Int, offset: Int) {
    let target = index + offset
    guard addressDrafts.indices.contains(index), addressDrafts.indices.contains(target) else { return }
    HapticFeedback.shared.impact(.light)
    withAnimation(VeilMotion.control) {
      addressDrafts.swapAt(index, target)
    }
  }

  private func persistIslandShortcutsImmediately(_ shortcuts: HostIslandShortcuts) {
    guard !host.hostKey.isEmpty else { return }
    settings?.setIslandShortcuts(shortcuts, for: host.hostKey)
    try? trustedStore.updateIslandShortcuts(hostKey: host.hostKey, shortcuts: shortcuts)
    onIslandShortcutsChanged?(shortcuts)
  }

  private func persistQualitySettingsImmediately(_ quality: HostQualitySettings) {
    guard !host.hostKey.isEmpty else { return }
    settings?.setQualitySettings(quality, for: host.hostKey)
    try? trustedStore.updateQualitySettings(hostKey: host.hostKey, quality: quality)
    onQualitySettingsChanged?(quality)
  }

  private func saveChanges() {
    let endpoints = resolvedEndpoints
    guard canSave else {
      withAnimation(VeilMotion.control) {
        validationError = canSaveWithoutAddresses
          ? "无法保存设备配置，请检查设备信息。"
          : "请至少填写 1 个有效连接地址。"
      }
      return
    }
    let trimmedMAC = macAddressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedMAC.isEmpty && WakeOnLANService.normalizeMACAddress(trimmedMAC) == nil {
      withAnimation(VeilMotion.control) {
        validationError = WakeOnLANError.invalidMACAddress.localizedDescription
      }
      return
    }
    let trimmedSubnet = broadcastSubnetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedSubnet.isEmpty && !WakeOnLANService.isValidIPv4(trimmedSubnet) {
      withAnimation(VeilMotion.control) {
        validationError = WakeOnLANError.invalidBroadcastAddress(trimmedSubnet).localizedDescription
      }
      return
    }
    if !host.hostKey.isEmpty {
      try? trustedStore.updateRecoveryConfig(
        hostKey: host.hostKey,
        macAddress: trimmedMAC.isEmpty ? nil : trimmedMAC,
        broadcastSubnet: trimmedSubnet.isEmpty ? nil : trimmedSubnet,
        autoReconnectAfterReboot: autoReconnectAfterReboot
      )
      persistIslandShortcutsImmediately(islandShortcutsDraft)
      persistQualitySettingsImmediately(qualityDraft)
      passwordStore.setBiometricUnlockEnabled(biometricUnlockEnabled, for: host.hostKey)
    }
    let trimmedName = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    dismiss()
    onSave(
      trimmedName.isEmpty ? nil : trimmedName,
      endpoints,
      selectedMode,
      isPinned,
      reconnectOnSave
    )
  }

  private func sendWakePacketAction(reconnectAfterWake: Bool) async {
    guard !isSendingWakePacket else { return }
    let trimmedMAC = macAddressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedSubnet = broadcastSubnetDraft.trimmingCharacters(in: .whitespacesAndNewlines)

    guard let normalizedMAC = WakeOnLANService.normalizeMACAddress(trimmedMAC) else {
      wakeFeedbackIsError = true
      wakeFeedbackMessage = WakeOnLANError.invalidMACAddress.localizedDescription
      return
    }
    if !trimmedSubnet.isEmpty && !WakeOnLANService.isValidIPv4(trimmedSubnet) {
      wakeFeedbackIsError = true
      wakeFeedbackMessage = WakeOnLANError.invalidBroadcastAddress(trimmedSubnet).localizedDescription
      return
    }

    isSendingWakePacket = true
    defer { isSendingWakePacket = false }
    do {
      let endpoints = resolvedEndpoints.isEmpty ? host.addresses : resolvedEndpoints
      let result = try await WakeOnLANService.sendWakePacket(
        macAddress: normalizedMAC,
        hostEndpoints: endpoints,
        customBroadcastSubnet: trimmedSubnet.isEmpty ? nil : trimmedSubnet
      )
      macAddressDraft = result.normalizedMAC
      if !host.hostKey.isEmpty {
        try? trustedStore.updateRecoveryConfig(
          hostKey: host.hostKey,
          macAddress: result.normalizedMAC,
          broadcastSubnet: trimmedSubnet.isEmpty ? nil : trimmedSubnet,
          autoReconnectAfterReboot: autoReconnectAfterReboot
        )
        try? trustedStore.recordWakeSent(hostKey: host.hostKey, at: result.sentAt)
      }
      HapticFeedback.shared.impact(.medium)
      wakeFeedbackIsError = false
      wakeFeedbackMessage = result.summaryText
      if reconnectAfterWake && canSave {
        try? await Task.sleep(for: .milliseconds(1_200))
        guard !Task.isCancelled else { return }
        saveChanges()
      }
    } catch {
      wakeFeedbackIsError = true
      wakeFeedbackMessage = error.localizedDescription
    }
  }
}

private struct HostPasswordEditorSheet: View {
  @Environment(\.dismiss) private var dismiss
  @FocusState private var isPasswordFieldFocused: Bool

  let hostDisplayName: String
  let hostKey: String
  let biometryDisplayName: String
  let hasExistingPassword: Bool
  let passwordStore: HostPasswordStore
  let onSaved: () -> Void

  @State private var passwordDraft: String = ""
  @State private var isPasswordRevealed: Bool = false
  @State private var errorMessage: String? = nil

  private var canSubmit: Bool {
    !passwordDraft.isEmpty && !hostKey.isEmpty
  }

  var body: some View {
    VStack(spacing: 0) {
      SystemGlassContainer(spacing: 10) {
        HStack {
          Button {
            passwordDraft = ""
            dismiss()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(.primary)
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true)
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("取消")

          Spacer()

          Text(hasExistingPassword ? "修改密码" : "设置密码")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.primary)

          Spacer()

          Button {
            savePassword()
          } label: {
            if #available(iOS 26.0, *) {
              Image(systemName: "checkmark")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(canSubmit ? Color.white : Color(uiColor: .tertiaryLabel))
                .frame(width: 36, height: 36)
                .systemGlassCircle(interactive: canSubmit, tint: canSubmit ? Color.accentColor : nil)
            } else {
              Image(systemName: "checkmark")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(canSubmit ? Color.white : Color(uiColor: .tertiaryLabel))
                .frame(width: 36, height: 36)
                .background {
                  if canSubmit {
                    Circle().fill(Color.accentColor)
                  } else {
                    Circle().fill(.regularMaterial)
                  }
                }
            }
          }
          .buttonStyle(.veilCompactIcon)
          .disabled(!canSubmit)
          .accessibilityLabel("保存密码")
          .accessibilityIdentifier("editHostPasswordSaveButton")
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 14)
      .padding(.bottom, 10)
      .background(VeilSurface.groupedSheetBackground)

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 12) {
          VStack(spacing: 0) {
            HStack(spacing: 10) {
              Group {
                if isPasswordRevealed {
                  TextField("输入「\(hostDisplayName)」登录密码", text: $passwordDraft)
                } else {
                  SecureField("输入「\(hostDisplayName)」登录密码", text: $passwordDraft)
                }
              }
              .font(.system(size: 16))
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .submitLabel(.done)
              .focused($isPasswordFieldFocused)
              .onSubmit {
                if canSubmit {
                  savePassword()
                }
              }
              .onChange(of: passwordDraft) { _, _ in
                errorMessage = nil
              }
              .accessibilityIdentifier("editHostPasswordSecureField")

              Button {
                isPasswordRevealed.toggle()
              } label: {
                Image(systemName: isPasswordRevealed ? "eye.slash" : "eye")
                  .font(.system(size: 15))
                  .foregroundStyle(.secondary)
                  .frame(width: 28, height: 28)
              }
              .buttonStyle(.veilCompactIcon)
              .accessibilityLabel(isPasswordRevealed ? "隐藏密码" : "显示密码")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
          }
          .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

          if let errorMessage {
            Text(errorMessage)
              .font(.footnote)
              .foregroundStyle(VeilSurface.errorRed)
              .padding(.horizontal, 6)
          }

          Text("新密码将直接加密存入系统钥匙串，供下次连接该 Mac 锁屏时通过\(biometryDisplayName)自动解锁使用。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 24)
      }
      .veilCrispSheetScrollView()
    }
    .veilSolidGroupedSheetCanvas()
    .onAppear {
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(120))
        isPasswordFieldFocused = true
      }
    }
    .onDisappear {
      passwordDraft = ""
      isPasswordRevealed = false
    }
  }

  private func savePassword() {
    do {
      _ = try HostEditPasswordAction.save(
        password: passwordDraft,
        for: hostKey,
        store: passwordStore
      )
      passwordDraft = ""
      isPasswordRevealed = false
      HapticFeedback.shared.impact(.light)
      onSaved()
      dismiss()
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}
