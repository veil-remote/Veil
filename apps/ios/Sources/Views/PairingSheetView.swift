import PinnaceProtocol
import SwiftUI
import UIKit

public struct PairingSheetView: View {
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  private enum FocusField: Hashable {
    case code
    case password
  }

  public let session: PinnaceSessionClient

  @State private var codeInput: String = ""
  @State private var passwordInput: String = ""
  @State private var lastAutoSubmittedCode: String = ""
  @State private var savePasswordForBiometric: Bool = true
  @FocusState private var focusedField: FocusField?

  public init(session: PinnaceSessionClient) {
    self.session = session
  }

  public var body: some View {
    ZStack {
      if #available(iOS 26.0, *) {
        Color.clear
          .ignoresSafeArea()
      } else {
        LinearGradient(
          colors: [
            Color(red: 22 / 255, green: 24 / 255, blue: 32 / 255),
            Color(red: 10 / 255, green: 11 / 255, blue: 15 / 255),
          ],
          startPoint: .top,
          endPoint: .bottom
        )
        .ignoresSafeArea()
      }

      VStack(spacing: 0) {
        headerBar

        if verticalSizeClass == .compact {
          ScrollView(showsIndicators: false) {
            stageContent
              .padding(.horizontal, 20)
              .padding(.vertical, 8)
              .frame(maxWidth: .infinity)
              .transition(.opacity.combined(with: .scale(0.98)))
          }
        } else {
          Spacer(minLength: 12)

          stageContent
            .padding(.horizontal, 20)
            .transition(.opacity.combined(with: .scale(0.98)))

          Spacer(minLength: 20)
        }
      }
      .animation(VeilMotion.panel, value: session.state)
    }
    .background(
      CompactHeightSheetConfigurator()
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    )
    .preferredColorScheme(.dark)
    .onAppear {
      updateFocus(for: session.state)
    }
    .onChange(of: session.state) { oldState, newState in
      updateFocus(for: newState)
      handleStateTransition(from: oldState, to: newState)
    }
  }

  @ViewBuilder
  private var stageContent: some View {
    switch session.state {
    case .connecting(let target):
      statusStageView(
        title: "正在连接 \(target)",
        subtitle: "正在建立安全连接…"
      )

    case .awaitingCodeEntry(let hostKey, let hostName, let errorText):
      codeEntryView(hostKey: hostKey, hostName: hostName, errorText: errorText, isVerifying: false)

    case .verifyingCode(let hostKey, let hostName):
      codeEntryView(hostKey: hostKey, hostName: hostName, errorText: nil, isVerifying: true)

    case .awaitingPassword(let user, _, let hostName, let errorText):
      passwordEntryView(user: user, hostName: hostName, errorText: errorText, isVerifying: false)

    case .verifyingPassword(let user, _, let hostName):
      passwordEntryView(user: user, hostName: hostName, errorText: nil, isVerifying: true)

    case .startingSession(let host):
      statusStageView(
        title: "正在准备 \(host.computerName)",
        subtitle: "配对成功，正在初始化屏幕…"
      )

    case .failed(let message):
      failedView(message: message)

    default:
      statusStageView(title: "正在连接…", subtitle: nil)
    }
  }

  // MARK: - Header

  private var headerBar: some View {
    SystemGlassContainer(spacing: 10) {
      HStack {
        Color.clear.frame(width: 36, height: 36)
        Spacer()
        Text("配对 Mac")
          .font(.system(size: 16.5, weight: .semibold))
          .foregroundStyle(.white)
        Spacer()
        Button {
          session.disconnect()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .systemGlassCircle(interactive: true)
        }
        .buttonStyle(.veilCompactIcon)
        .accessibilityLabel("取消")
        .accessibilityIdentifier("cancelPairingButton")
      }
    }
    .padding(.horizontal, 18)
    .padding(.top, verticalSizeClass == .compact ? 10 : 16)
    .padding(.bottom, verticalSizeClass == .compact ? 4 : 8)
  }

  // MARK: - Stages

  private func statusStageView(title: String, subtitle: String?) -> some View {
    VStack(spacing: 14) {
      ProgressView()
        .controlSize(.large)
        .tint(.white)

      Text(title)
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)

      if let subtitle {
        Text(subtitle)
          .font(.system(size: 14))
          .foregroundStyle(Color.white.opacity(0.65))
          .multilineTextAlignment(.center)
      }
    }
    .padding(24)
    .frame(maxWidth: 380)
    .systemGlassPanel(
      cornerRadius: 28,
      tint: Color(red: 24 / 255, green: 26 / 255, blue: 34 / 255).opacity(0.60)
    )
  }

  private func failedView(message: String) -> some View {
    VStack(spacing: 16) {
      Image(systemName: "wifi.exclamationmark")
        .font(.system(size: 36, weight: .medium))
        .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.37))

      Text("配对未完成")
        .font(.system(size: 19, weight: .semibold))
        .foregroundStyle(.white)

      Text(SessionTransitionPolicy.friendlyConnectionErrorMessage(message))
        .font(.system(size: 14))
        .foregroundStyle(Color.white.opacity(0.76))
        .multilineTextAlignment(.center)
        .lineLimit(3)
        .fixedSize(horizontal: false, vertical: true)

      HStack(spacing: 12) {
        Button {
          session.disconnect()
        } label: {
          Text("取消")
            .font(.system(size: 15.5, weight: .medium))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color.white.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.veilControl)

        Button {
          session.retryNow()
        } label: {
          Text("重试")
            .font(.system(size: 15.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.veilControl)
      }
      .padding(.top, 4)
    }
    .padding(22)
    .frame(maxWidth: 380)
    .systemGlassPanel(
      cornerRadius: 28,
      tint: Color(red: 24 / 255, green: 26 / 255, blue: 34 / 255).opacity(0.60)
    )
  }

  // MARK: - 6-Digit Segmented Code Entry

  @ViewBuilder
  private func codeEntryView(hostKey: String, hostName: String, errorText: String?, isVerifying: Bool) -> some View {
    VStack(spacing: 18) {
      VStack(spacing: 8) {
        Image(systemName: "key.viewfinder")
          .font(.system(size: 36, weight: .medium))
          .foregroundStyle(Color(red: 0.42, green: 0.74, blue: 1.0))

        Text("配对 \(hostName)")
          .font(.system(size: 20, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)

        Text("在 Mac 端 Veil 点击「添加新设备」，输入 6 位配对码")
          .font(.system(size: 13.5))
          .foregroundStyle(Color.white.opacity(0.68))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)

        if !hostKey.isEmpty {
          Text("指纹 \(String(hostKey.prefix(12)))")
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.45))
        }
      }

      segmentedCodeField(hasError: errorText != nil, isVerifying: isVerifying)

      if let errorText {
        Text(errorText)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.37))
          .multilineTextAlignment(.center)
          .transition(.opacity)
      }

      Button {
        guard codeInput.count == 6, !isVerifying else { return }
        lastAutoSubmittedCode = codeInput
        session.submitPairingCode(codeInput)
      } label: {
        HStack(spacing: 8) {
          if isVerifying {
            ProgressView()
              .controlSize(.small)
              .tint(.white)
          }
          Text(isVerifying ? "正在验证配对码…" : "验证配对码")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(codeInput.count == 6 || isVerifying ? .white : Color.white.opacity(0.42))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .background(
          (codeInput.count == 6 || isVerifying) ? Color.accentColor : Color.white.opacity(0.12),
          in: Capsule()
        )
      }
      .buttonStyle(.veilControl)
      .disabled(codeInput.count != 6 || isVerifying)
      .animation(VeilMotion.control, value: codeInput.count == 6 || isVerifying)
      .accessibilityIdentifier("submitCodeButton")
    }
    .padding(22)
    .frame(maxWidth: 380)
    .systemGlassPanel(
      cornerRadius: 28,
      tint: Color(red: 24 / 255, green: 26 / 255, blue: 34 / 255).opacity(0.60)
    )
    .animation(VeilMotion.control, value: errorText)
  }

  private func segmentedCodeField(hasError: Bool, isVerifying: Bool) -> some View {
    let digits = Array(codeInput)
    let activeIndex = min(digits.count, 5)

    return ZStack {
      TextField("", text: $codeInput)
        .keyboardType(.numberPad)
        .textContentType(.oneTimeCode)
        .focused($focusedField, equals: .code)
        .foregroundStyle(.clear)
        .tint(.clear)
        .opacity(0.015)
        .frame(height: 56)
        .disabled(isVerifying)
        .accessibilityIdentifier("pairingCodeField")
        .onChange(of: codeInput) { _, newValue in
          let filtered = String(newValue.filter(\.isNumber).prefix(6))
          if filtered != newValue {
            codeInput = filtered
          }
          if filtered.count < 6 {
            lastAutoSubmittedCode = ""
          }
          if filtered.count == 6,
             !isVerifying,
             filtered != lastAutoSubmittedCode,
             case .awaitingCodeEntry = session.state
          {
            lastAutoSubmittedCode = filtered
            HapticFeedback.shared.impact(.light)
            session.submitPairingCode(filtered)
          }
        }

      HStack(spacing: 8) {
        ForEach(0..<6, id: \.self) { index in
          let char = index < digits.count ? String(digits[index]) : ""
          let isCurrent = focusedField == .code && index == activeIndex && !isVerifying
          let borderColor: Color = if hasError {
            Color(red: 1.0, green: 0.42, blue: 0.37).opacity(0.85)
          } else if isCurrent {
            Color(red: 0.42, green: 0.74, blue: 1.0)
          } else if !char.isEmpty {
            Color.white.opacity(0.30)
          } else {
            Color.white.opacity(0.14)
          }

          RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(Color.white.opacity(isCurrent ? 0.13 : 0.08))
            .overlay(
              RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(borderColor, lineWidth: isCurrent ? 1.5 : 1.0)
            )
            .overlay {
              if !char.isEmpty {
                Text(char)
                  .font(.system(size: 25, weight: .semibold, design: .monospaced))
                  .foregroundStyle(.white)
                  .transition(.scale(scale: 0.85).combined(with: .opacity))
              } else if isCurrent {
                Capsule()
                  .fill(Color(red: 0.42, green: 0.74, blue: 1.0))
                  .frame(width: 2, height: 22)
              }
            }
            .frame(maxWidth: 48)
            .frame(height: 56)
            .animation(VeilMotion.micro, value: char)
        }
      }
      .contentShape(Rectangle())
      .onTapGesture {
        focusedField = .code
      }
    }
  }

  // MARK: - Password Entry

  @ViewBuilder
  private func passwordEntryView(user: MacUser, hostName: String, errorText: String?, isVerifying: Bool) -> some View {
    VStack(spacing: 16) {
      userAvatar(user: user)

      VStack(spacing: 4) {
        Text(user.name)
          .font(.system(size: 19, weight: .semibold))
          .foregroundStyle(.white)
        Text(hostName)
          .font(.system(size: 13.5))
          .foregroundStyle(Color.white.opacity(0.62))
      }

      Text("请输入 Mac 登录密码以完成授权")
        .font(.system(size: 13.5))
        .foregroundStyle(Color.white.opacity(0.68))
        .multilineTextAlignment(.center)

      SecureField("", text: $passwordInput, prompt: Text("Mac 登录密码").foregroundColor(Color.white.opacity(0.38)))
        .textContentType(.password)
        .submitLabel(.go)
        .focused($focusedField, equals: .password)
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(
              errorText != nil ? Color(red: 1.0, green: 0.42, blue: 0.37).opacity(0.75) : Color.white.opacity(0.16),
              lineWidth: 1
            )
        )
        .disabled(isVerifying)
        .accessibilityIdentifier("macPasswordField")
        .onSubmit {
          if !passwordInput.isEmpty && !isVerifying {
            session.submitPassword(passwordInput, saveForBiometricUnlock: savePasswordForBiometric)
          }
        }

      Toggle(isOn: $savePasswordForBiometric) {
        HStack(spacing: 8) {
          Image(systemName: HostPasswordStore.shared.biometryKind.symbolName)
            .font(.system(size: 14))
            .foregroundStyle(savePasswordForBiometric ? Color.accentColor : Color.white.opacity(0.55))
          Text("保存密码以用于面容解锁")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.86))
        }
      }
      .tint(Color.accentColor)
      .disabled(isVerifying)
      .padding(.horizontal, 14)
      .frame(height: 44)
      .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .accessibilityIdentifier("savePasswordForBiometricToggle")

      if let errorText {
        Text(errorText)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.37))
          .multilineTextAlignment(.center)
          .transition(.opacity)
      }

      Button {
        session.submitPassword(passwordInput, saveForBiometricUnlock: savePasswordForBiometric)
      } label: {
        HStack(spacing: 8) {
          if isVerifying {
            ProgressView()
              .controlSize(.small)
              .tint(.white)
          }
          Text(isVerifying ? "正在验证…" : "登录并信任此 Mac")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(!passwordInput.isEmpty || isVerifying ? .white : Color.white.opacity(0.42))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .background(
          (!passwordInput.isEmpty || isVerifying) ? Color.accentColor : Color.white.opacity(0.12),
          in: Capsule()
        )
      }
      .buttonStyle(.veilControl)
      .disabled(passwordInput.isEmpty || isVerifying)
      .animation(VeilMotion.control, value: passwordInput.isEmpty || isVerifying)
      .accessibilityIdentifier("submitPasswordButton")
    }
    .padding(22)
    .frame(maxWidth: 380)
    .systemGlassPanel(
      cornerRadius: 28,
      tint: Color(red: 24 / 255, green: 26 / 255, blue: 34 / 255).opacity(0.60)
    )
    .animation(VeilMotion.control, value: errorText)
  }

  @ViewBuilder
  private func userAvatar(user: MacUser) -> some View {
    if let jpeg = user.picture, let image = UIImage(data: jpeg) {
      Image(uiImage: image)
        .resizable()
        .scaledToFill()
        .frame(width: 64, height: 64)
        .clipShape(Circle())
    } else {
      Image(systemName: "person.crop.circle.fill")
        .font(.system(size: 60))
        .foregroundStyle(Color.white.opacity(0.72))
    }
  }

  private func updateFocus(for state: PinnaceSessionClient.State) {
    switch state {
    case .awaitingCodeEntry:
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(160))
        focusedField = .code
      }
    case .awaitingPassword:
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(160))
        focusedField = .password
      }
    default:
      break
    }
  }

  private func handleStateTransition(
    from oldState: PinnaceSessionClient.State,
    to newState: PinnaceSessionClient.State
  ) {
    if case .verifyingCode = oldState,
       case .awaitingCodeEntry(_, _, let error) = newState,
       error != nil
    {
      codeInput = ""
      lastAutoSubmittedCode = ""
    }
    if case .verifyingPassword = oldState,
       case .awaitingPassword(_, _, _, let error) = newState,
       error != nil
    {
      passwordInput = ""
    }
    if case .awaitingPassword = newState {
      let wasPasswordStage: Bool = switch oldState {
      case .awaitingPassword, .verifyingPassword:
        true
      default:
        false
      }
      if !wasPasswordStage {
        savePasswordForBiometric = true
      }
    }
  }
}
