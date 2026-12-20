import Foundation
import PinnaceProtocol
import SwiftUI
import UIKit

extension Notification.Name {
  public static let veilOpenMacAuthApproval = Notification.Name("veil.openMacAuthApproval")
}

/// Face ID / Touch ID gated credential approval sheet for Mac lock-screen unlock and
/// macOS password prompts (Safari, Passwords, System Settings, sudo).
public struct MacAuthApprovalSheetView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  public let session: PinnaceSessionClient
  public let showsCloseButton: Bool
  public let isAutoPresentedForPrompt: Bool

  @State private var biometryKind: HostBiometryKind = HostPasswordStore.shared.biometryKind
  @State private var hasSavedPassword: Bool = false
  @State private var autoSubmitWithReturn: Bool = true
  @State private var isAuthenticating: Bool = false
  @State private var newPasswordDraft: String = ""
  @State private var oneTimePromptPassword: String = ""
  @State private var saveOneTimePasswordToKeychain: Bool = true
  @State private var feedbackMessage: String?
  @State private var feedbackIsError: Bool = false
  @State private var showingDeleteConfirm: Bool = false

  public init(
    session: PinnaceSessionClient,
    showsCloseButton: Bool = true,
    isAutoPresentedForPrompt: Bool = false
  ) {
    self.session = session
    self.showsCloseButton = showsCloseButton
    self.isAutoPresentedForPrompt = isAutoPresentedForPrompt
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var resolvedHostKey: String {
    session.activeHostKey ?? ""
  }

  private var hostDisplayName: String {
    let name = session.activeTrustedHost?.displayName
      ?? session.hostInfo?.computerName
      ?? session.activeEndpoint?.host
      ?? "Mac"
    return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Mac" : name
  }

  public var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        if showsCloseButton {
          headerBar
        }

        ScrollView(showsIndicators: false) {
          VStack(alignment: .leading, spacing: 18) {
            if let activePrompt = session.activeAuthPrompt {
              activePromptApprovalCard(activePrompt)
                .transition(.opacity)
            }

            if !isAutoPresentedForPrompt || session.activeAuthPrompt == nil {
              hostStatusCard

              if session.lockedUser != nil {
                lockScreenUnlockCard
              }

              promptAutofillCard

              credentialManagementCard
            }

            if let feedbackMessage {
              feedbackBanner(text: feedbackMessage, isError: feedbackIsError)
                .transition(.opacity)
            }

            if !isAutoPresentedForPrompt || session.activeAuthPrompt == nil {
              protocolScopeFooter
            }
          }
          .padding(.horizontal, 16)
          .padding(.top, showsCloseButton ? 8 : 14)
          .padding(.bottom, 28)
          .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
          .frame(maxWidth: .infinity)
        }
      }

      if showingDeleteConfirm {
        VeilBottomCardModalOverlay(
          isDark: colorScheme == .dark,
          isInsideSheet: true,
          accessibilityIdentifier: "authClearPasswordConfirmBottomCard",
          onDismissBackdrop: {
            withAnimation(VeilMotion.emphasis) {
              showingDeleteConfirm = false
            }
          }
        ) { isCompactLandscapeCard in
          VeilActionBottomCardContent(
            symbolName: "key.slash",
            symbolTint: VeilSurface.errorRed,
            title: "清除「\(hostDisplayName)」的已保存密码？",
            message: "清除后，锁屏解锁和系统密码框安全填入需要重新输入密码。",
            actions: [
              VeilBottomCardAction(
                title: "清除密码",
                role: .destructive,
                accessibilityIdentifier: "confirmAuthClearPasswordButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  showingDeleteConfirm = false
                }
                deleteSavedCredential()
              },
              VeilBottomCardAction(
                title: "取消",
                role: .cancel,
                accessibilityIdentifier: "cancelAuthClearPasswordButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  showingDeleteConfirm = false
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
    .animation(VeilMotion.control, value: feedbackMessage)
    .animation(VeilMotion.control, value: hasSavedPassword)
    .animation(VeilMotion.control, value: session.activeAuthPrompt?.id)
    .animation(VeilMotion.emphasis, value: showingDeleteConfirm)
    .navigationTitle("面容 ID 批准")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(showsCloseButton ? .hidden : .visible, for: .navigationBar)
    .veilLiquidGlassSheetCanvas()
    .onAppear {
      refreshCredentialState()
    }
    .onChange(of: session.activeHostKey) { _, _ in
      refreshCredentialState()
    }
    .onChange(of: session.activeAuthPrompt?.id) { _, newID in
      if isAutoPresentedForPrompt && newID == nil {
        dismiss()
      }
    }
    .onChange(of: session.latestAuthPromptOutcome) { _, outcome in
      guard let outcome, !outcome.ok else { return }
      feedbackIsError = true
      feedbackMessage = outcome.localizedReason ?? "Mac 端认证代批未能完成，请在 Mac 上查看。"
    }
  }

  // MARK: - Header

  private var headerBar: some View {
    SystemGlassContainer(spacing: 10) {
      ZStack {
        Text("面容 ID 批准")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)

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
          .accessibilityLabel("关闭")
          .accessibilityIdentifier("macAuthApprovalCloseButton")

          Spacer()
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, isCompactLandscape ? 6 : 10)
  }

  // MARK: - Cards

  private var hostStatusCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("当前主机与凭据状态")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack {
          Text("目标 Mac")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          Text(hostDisplayName)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 46)

        Divider().padding(.leading, 16)

        HStack {
          Text("生物识别保护")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          HStack(spacing: 6) {
            Image(systemName: biometryKind.symbolName)
              .font(.system(size: 14, weight: .medium))
            Text(hasSavedPassword ? "已保存（\(biometryKind.displayName)保护）" : "未保存密码")
              .font(.system(size: 14.5))
          }
          .foregroundStyle(hasSavedPassword ? VeilSurface.onlineGreen : .secondary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 46)
      }
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var lockScreenUnlockCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Mac 锁屏解锁")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(alignment: .leading, spacing: 12) {
        Text("检测到「\(hostDisplayName)」当前处于锁屏状态，可通过\(biometryKind.displayName)直接解锁。")
          .font(.system(size: 14))
          .foregroundStyle(.secondary)

        Button {
          Task { await approveLockScreenUnlock() }
        } label: {
          HStack(spacing: 8) {
            if isAuthenticating || session.isUnlocking {
              ProgressView()
                .controlSize(.small)
                .tint(.white)
            } else {
              Image(systemName: biometryKind.symbolName)
                .font(.system(size: 16, weight: .semibold))
            }
            Text("使用\(biometryKind.displayName)解锁锁屏")
              .font(.system(size: 15.5, weight: .semibold))
          }
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .frame(height: 46)
          .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.veilControl)
        .disabled(!hasSavedPassword || isAuthenticating || session.isUnlocking)
        .opacity((!hasSavedPassword || isAuthenticating || session.isUnlocking) ? 0.52 : 1.0)
        .accessibilityIdentifier("macAuthLockUnlockButton")
      }
      .padding(16)
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var promptAutofillCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Safari / 密码 / 系统弹窗安全填密")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 8) {
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.shield.fill")
              .font(.system(size: 18))
              .foregroundStyle(Color.accentColor)
            Text("在 Mac 画面点击 Safari、密码 App、系统设置或终端密码输入框聚焦后，点击下方按钮通过\(biometryKind.displayName)验证并安全填入登录密码。")
              .font(.system(size: 13.5))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .padding(16)

        Divider().padding(.leading, 16)

        Toggle(isOn: $autoSubmitWithReturn) {
          Text("填入后自动按回车提交")
            .font(.system(size: 15.5))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityIdentifier("macAuthAutoReturnToggle")

        Divider().padding(.leading, 16)

        VStack(spacing: 0) {
          Button {
            Task { await approvePasswordPromptAutofill() }
          } label: {
            HStack(spacing: 8) {
              if isAuthenticating {
                ProgressView()
                  .controlSize(.small)
                  .tint(.white)
              } else {
                Image(systemName: biometryKind.symbolName)
                  .font(.system(size: 16, weight: .semibold))
              }
              Text("\(biometryKind.displayName)验证并批准填密")
                .font(.system(size: 15.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color.accentColor, in: Capsule())
          }
          .buttonStyle(.veilControl)
          .disabled(!hasSavedPassword || !session.isActiveStreamingSession || isAuthenticating)
          .opacity((!hasSavedPassword || !session.isActiveStreamingSession || isAuthenticating) ? 0.50 : 1.0)
          .accessibilityIdentifier("macAuthApproveAutofillButton")
        }
        .padding(16)
      }
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var credentialManagementCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("钥匙串凭据管理")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      if hasSavedPassword {
        VStack(spacing: 0) {
          HStack {
            Text("密钥访问控制")
              .font(.system(size: 15.5))
              .foregroundStyle(.primary)
            Spacer()
            Text("仅限本机 · 需\(biometryKind.displayName)")
              .font(.system(size: 13.5))
              .foregroundStyle(.secondary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 46)

          Divider().padding(.leading, 16)

          Button(role: .destructive) {
            showingDeleteConfirm = true
          } label: {
            HStack {
              Text("清除已保存的 Mac 密码")
                .font(.system(size: 15.5))
                .foregroundStyle(VeilSurface.errorRed)
              Spacer()
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
          }
          .buttonStyle(.veilRow)
          .accessibilityIdentifier("macAuthClearPasswordButton")
        }
        .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      } else {
        VStack(spacing: 12) {
          SecureField("输入 Mac 登录或管理员密码", text: $newPasswordDraft)
            .textContentType(.password)
            .font(.system(size: 15.5))
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(VeilSurface.sheetSubcardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityIdentifier("macAuthSavePasswordField")

          Button {
            saveNewPassword()
          } label: {
            Text("加密存入 iPhone 钥匙串")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.primary)
              .frame(maxWidth: .infinity)
              .frame(height: 42)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
          .buttonStyle(.veilControl)
          .disabled(newPasswordDraft.isEmpty || resolvedHostKey.isEmpty)
          .opacity((newPasswordDraft.isEmpty || resolvedHostKey.isEmpty) ? 0.5 : 1.0)
          .accessibilityIdentifier("macAuthSavePasswordButton")
        }
        .padding(16)
        .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      }
    }
  }

  private func feedbackBanner(text: String, isError: Bool) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .font(.system(size: 14))
        .foregroundStyle(isError ? VeilSurface.errorRed : VeilSurface.onlineGreen)
        .padding(.top, 2)
      Text(text)
        .font(.system(size: 13.5))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(14)
    .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private var protocolScopeFooter: some View {
    Text(
      session.supportsAuthApproval
        ? "说明：Veil 已订阅 Mac 端系统认证弹窗（密码、Safari 自动填充与终端 sudo）。通过\(biometryKind.displayName)验权后，仅将钥匙串密码通过加密通道提交给当前弹窗，绝不明文落盘或写入日志。"
        : "协议说明：当前 Mac 宿主暂未声明实时认证弹窗感知能力。Veil 可在钥匙串生物识别鉴权后，于您主动确认时将密码安全填入当前聚焦的 Mac 密码输入框，绝不明文落盘。"
    )
    .font(.system(size: 12))
    .foregroundStyle(.secondary)
    .padding(.horizontal, 6)
  }

  private func activePromptApprovalCard(_ prompt: AuthPromptInfo) -> some View {
    let badge = Self.promptBadge(for: prompt.kind)
    let isBusy = isAuthenticating || session.isRespondingToAuthPrompt
    let isController = session.controller == .you
    let trimmedReason = prompt.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    return VStack(alignment: .leading, spacing: 6) {
      Text("Mac 认证请求")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .center, spacing: 12) {
          Image(systemName: badge.symbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 40, height: 40)
            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

          VStack(alignment: .leading, spacing: 3) {
            Text(prompt.appName.isEmpty ? "macOS 认证" : prompt.appName)
              .font(.system(size: 17, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)

            Text(badge.title)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }

          Spacer(minLength: 0)
        }

        if !trimmedReason.isEmpty {
          Text(trimmedReason)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        if !isController {
          HStack(spacing: 8) {
            Text("当前为观察模式，接管控制权后可远程批准。")
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Button("接管") {
              HapticFeedback.shared.impact(.light)
              session.takeControl()
            }
            .font(.system(size: 13, weight: .semibold))
            .buttonStyle(.veilControl)
          }
          .padding(12)
          .background(VeilSurface.sheetSubcardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }

        if hasSavedPassword {
          Button {
            Task { await approveActivePromptWithBiometry(prompt) }
          } label: {
            HStack(spacing: 8) {
              if isBusy {
                ProgressView()
                  .controlSize(.small)
                  .tint(.white)
              } else {
                Image(systemName: biometryKind.symbolName)
                  .font(.system(size: 16, weight: .semibold))
              }
              Text("使用\(biometryKind.displayName)批准")
                .font(.system(size: 15.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color.accentColor, in: Capsule())
          }
          .buttonStyle(.veilControl)
          .disabled(isBusy || !isController || !session.isActiveStreamingSession)
          .opacity((isBusy || !isController || !session.isActiveStreamingSession) ? 0.50 : 1.0)
          .accessibilityIdentifier("macAuthApproveActivePromptButton")
        } else {
          VStack(alignment: .leading, spacing: 10) {
            SecureField("输入 Mac 登录密码以批准", text: $oneTimePromptPassword)
              .textContentType(.password)
              .font(.system(size: 15.5))
              .padding(.horizontal, 14)
              .frame(height: 44)
              .background(VeilSurface.sheetSubcardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
              .accessibilityIdentifier("macAuthOneTimePasswordField")

            if !resolvedHostKey.isEmpty {
              Toggle(isOn: $saveOneTimePasswordToKeychain) {
                Text("同时加密存入钥匙串（\(biometryKind.displayName)保护）")
                  .font(.system(size: 13.5))
                  .foregroundStyle(.secondary)
              }
              .tint(Color.accentColor)
            }

            Button {
              approveActivePromptWithTypedPassword(prompt)
            } label: {
              HStack(spacing: 8) {
                if isBusy {
                  ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                } else {
                  Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 16, weight: .semibold))
                }
                Text("批准此次认证")
                  .font(.system(size: 15.5, weight: .semibold))
              }
              .foregroundStyle(.white)
              .frame(maxWidth: .infinity)
              .frame(height: 46)
              .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.veilControl)
            .disabled(oneTimePromptPassword.isEmpty || isBusy || !isController || !session.isActiveStreamingSession)
            .opacity((oneTimePromptPassword.isEmpty || isBusy || !isController || !session.isActiveStreamingSession) ? 0.50 : 1.0)
            .accessibilityIdentifier("macAuthApproveOneTimePromptButton")
          }
        }

        Button {
          cancelActivePrompt(prompt)
        } label: {
          Text("取消 Mac 认证弹窗")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(VeilSurface.sheetSubcardBackground, in: Capsule())
        }
        .buttonStyle(.veilControl)
        .disabled(isBusy || !isController || !session.isActiveStreamingSession)
        .opacity((isBusy || !isController || !session.isActiveStreamingSession) ? 0.50 : 1.0)
        .accessibilityIdentifier("macAuthCancelActivePromptButton")
      }
      .padding(16)
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private static func promptBadge(for kind: AuthPromptKind) -> (title: String, symbol: String) {
    switch kind {
    case .touchID: ("触控 ID 认证", "touchid")
    case .password: ("系统密码认证", "key.fill")
    case .safariPasswords: ("密码自动填充", "lock.shield.fill")
    case .sudo: ("终端管理员权限 (sudo)", "terminal.fill")
    }
  }

  // MARK: - Actions

  private func refreshCredentialState() {
    biometryKind = HostPasswordStore.shared.biometryKind
    hasSavedPassword = !resolvedHostKey.isEmpty && HostPasswordStore.shared.hasSavedPassword(for: resolvedHostKey)
  }

  private func saveNewPassword() {
    guard !resolvedHostKey.isEmpty, !newPasswordDraft.isEmpty else { return }
    let pwd = newPasswordDraft
    newPasswordDraft = ""
    do {
      _ = try HostPasswordStore.shared.savePassword(pwd, for: resolvedHostKey)
      HostPasswordStore.shared.setBiometricUnlockEnabled(true, for: resolvedHostKey)
      refreshCredentialState()
      HapticFeedback.shared.impact(.light)
      feedbackIsError = false
      feedbackMessage = "已通过\(biometryKind.displayName)保护存入钥匙串。"
    } catch {
      feedbackIsError = true
      feedbackMessage = "保存密码失败，请重试。"
    }
  }

  private func deleteSavedCredential() {
    guard !resolvedHostKey.isEmpty else { return }
    HostPasswordStore.shared.deletePassword(for: resolvedHostKey)
    refreshCredentialState()
    HapticFeedback.shared.impact(.light)
    feedbackIsError = false
    feedbackMessage = "已清除该设备的保存密码。"
  }

  private func approveLockScreenUnlock() async {
    guard !resolvedHostKey.isEmpty, !isAuthenticating else { return }
    isAuthenticating = true
    defer { isAuthenticating = false }

    let reason = "验证\(biometryKind.displayName)以解锁「\(hostDisplayName)」"
    let result = await HostPasswordStore.shared.loadPassword(for: resolvedHostKey, reason: reason)
    switch result {
    case .unlocked(let pwd):
      session.unlockScreen(password: pwd, source: .savedBiometric)
      HapticFeedback.shared.impact(.medium)
      feedbackIsError = false
      feedbackMessage = "已发送锁屏解锁请求。"
    case .cancelled:
      feedbackIsError = false
      feedbackMessage = "已取消\(biometryKind.displayName)验证。"
    case .failed(let message):
      feedbackIsError = true
      feedbackMessage = message ?? "\(biometryKind.displayName)验证未通过。"
    case .notFound:
      refreshCredentialState()
      feedbackIsError = true
      feedbackMessage = "未找到已保存密码，请先在下方录入密码。"
    }
  }

  private func approvePasswordPromptAutofill() async {
    guard !resolvedHostKey.isEmpty, session.isActiveStreamingSession, !isAuthenticating else { return }
    isAuthenticating = true
    defer { isAuthenticating = false }

    let reason = "验证\(biometryKind.displayName)以批准「\(hostDisplayName)」上的密码弹窗"
    let result = await HostPasswordStore.shared.loadPassword(for: resolvedHostKey, reason: reason)
    switch result {
    case .unlocked(let pwd):
      let sent = session.autofillAuthenticatedPassword(pwd, pressReturn: autoSubmitWithReturn)
      if sent {
        HapticFeedback.shared.impact(.medium)
        feedbackIsError = false
        feedbackMessage = autoSubmitWithReturn
          ? "已验证并通过安全通道填入密码且提交。"
          : "已验证并安全填入密码到当前聚焦输入框。"
      } else {
        feedbackIsError = true
        feedbackMessage = "当前未连接到 Mac，未能发送。"
      }
    case .cancelled:
      feedbackIsError = false
      feedbackMessage = "已取消\(biometryKind.displayName)验证，未发送任何凭据。"
    case .failed(let message):
      feedbackIsError = true
      feedbackMessage = message ?? "\(biometryKind.displayName)验证未通过，未发送凭据。"
    case .notFound:
      refreshCredentialState()
      feedbackIsError = true
      feedbackMessage = "未找到已保存密码，请先在下方录入密码。"
    }
  }

  private func approveActivePromptWithBiometry(_ prompt: AuthPromptInfo) async {
    guard !resolvedHostKey.isEmpty, session.isActiveStreamingSession, !isAuthenticating else { return }
    isAuthenticating = true
    defer { isAuthenticating = false }

    let appLabel = prompt.appName.isEmpty ? "macOS" : prompt.appName
    let reason = "验证\(biometryKind.displayName)以批准「\(appLabel)」的认证请求"
    let result = await HostPasswordStore.shared.loadPassword(for: resolvedHostKey, reason: reason)
    switch result {
    case .unlocked(let pwd):
      if session.respondToAuthPrompt(id: prompt.id, approved: true, password: pwd) {
        HapticFeedback.shared.impact(.medium)
        feedbackIsError = false
        feedbackMessage = "已提交\(biometryKind.displayName)认证批准，正在等待 Mac 确认…"
      }
    case .cancelled:
      feedbackIsError = false
      feedbackMessage = "已取消\(biometryKind.displayName)验证，Mac 弹窗保持打开。"
    case .failed(let message):
      feedbackIsError = true
      feedbackMessage = message ?? "\(biometryKind.displayName)验证未通过，未发送凭据。"
    case .notFound:
      refreshCredentialState()
      feedbackIsError = true
      feedbackMessage = "未找到已保存密码，请直接输入密码或先录入钥匙串。"
    }
  }

  private func approveActivePromptWithTypedPassword(_ prompt: AuthPromptInfo) {
    guard !oneTimePromptPassword.isEmpty, session.isActiveStreamingSession else { return }
    let pwd = oneTimePromptPassword
    oneTimePromptPassword = ""
    if saveOneTimePasswordToKeychain, !resolvedHostKey.isEmpty {
      if (try? HostPasswordStore.shared.savePassword(pwd, for: resolvedHostKey)) != nil {
        HostPasswordStore.shared.setBiometricUnlockEnabled(true, for: resolvedHostKey)
        refreshCredentialState()
      }
    }
    if session.respondToAuthPrompt(id: prompt.id, approved: true, password: pwd) {
      HapticFeedback.shared.impact(.medium)
      feedbackIsError = false
      feedbackMessage = "已发送认证密码，正在等待 Mac 确认…"
    }
  }

  private func cancelActivePrompt(_ prompt: AuthPromptInfo) {
    guard session.isActiveStreamingSession else { return }
    if session.respondToAuthPrompt(id: prompt.id, approved: false, password: nil) {
      HapticFeedback.shared.impact(.light)
      feedbackIsError = false
      feedbackMessage = "已请求取消 Mac 认证弹窗。"
    }
  }
}
