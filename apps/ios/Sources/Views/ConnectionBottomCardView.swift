import os
import PinnaceProtocol
import SwiftUI
import UIKit

private let lockUnlockLog = Logger(subsystem: "com.veil.client", category: "LockUnlock")

/// Observes system keyboard frame changes relative to the main application window and exposes
/// animated keyboard height using Veil's zero-overshoot (`extraBounce: 0`) motion timing.
@MainActor
@Observable
public final class KeyboardHeightObserver {
  public private(set) var keyboardHeight: CGFloat = 0

  @ObservationIgnored
  nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []

  public init() {
    let nc = NotificationCenter.default
    observers.append(
      nc.addObserver(
        forName: UIResponder.keyboardWillChangeFrameNotification,
        object: nil,
        queue: .main
      ) { [weak self] note in
        let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        MainActor.assumeIsolated {
          self?.handleKeyboardFrameChange(endFrame: endFrame, duration: duration)
        }
      }
    )
    observers.append(
      nc.addObserver(
        forName: UIResponder.keyboardWillHideNotification,
        object: nil,
        queue: .main
      ) { [weak self] note in
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        MainActor.assumeIsolated {
          self?.applyHeight(0, duration: duration)
        }
      }
    )
  }

  deinit {
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  public func reset() {
    if keyboardHeight != 0 {
      withAnimation(VeilMotion.control) {
        keyboardHeight = 0
      }
    }
  }

  private func handleKeyboardFrameChange(endFrame: CGRect?, duration: Double) {
    guard let endFrame else { return }
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first(where: { $0.session.role == .windowApplication }) ?? scenes.first
    let mainWindows = scene?.windows.filter { !($0 is PassthroughHUDWindow) } ?? []
    let keyWindow = mainWindows.first(where: \.isKeyWindow) ?? mainWindows.first
    let windowBounds = keyWindow?.bounds ?? scene?.screen.bounds ?? CGRect(x: 0, y: 0, width: 402, height: 874)
    let converted = keyWindow?.convert(endFrame, from: nil) ?? endFrame
    let overlap = max(0, windowBounds.maxY - converted.minY)
    let resolvedHeight: CGFloat = overlap >= 20 ? overlap : 0
    applyHeight(resolvedHeight, duration: duration)
  }

  private func applyHeight(_ nextHeight: CGFloat, duration: Double) {
    guard abs(keyboardHeight - nextHeight) > 0.5 else { return }
    if duration <= 0.01 {
      keyboardHeight = nextHeight
      return
    }
    let clampedDuration = max(0.20, min(0.32, duration))
    withAnimation(.snappy(duration: clampedDuration, extraBounce: 0)) {
      keyboardHeight = nextHeight
    }
  }
}

/// Adaptive solid surface palette for Veil's bottom connection & lock-screen unlock card.
/// Light: pure `#FFFFFF`; Dark: `#1C1C1E` with zero outer border stroke.
public enum VeilBottomCardPalette {
  public static let darkSurface = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
  public static let lightSurface = Color.white
  public static let darkPillFill = Color(red: 44 / 255, green: 44 / 255, blue: 46 / 255)
  public static let lightPillFill = Color(red: 242 / 255, green: 242 / 255, blue: 247 / 255)

  public static func surfaceColor(isDark: Bool) -> Color {
    isDark ? darkSurface : lightSurface
  }

  public static func pillFill(isDark: Bool) -> Color {
    isDark ? darkPillFill : lightPillFill
  }
}

/// Geometry & concentric corner-radius policy for the bottom connection / lock-screen unlock card.
public enum VeilBottomCardLayout {
  public static func isCompactLandscape(
    containerSize: CGSize,
    verticalSizeClass: UserInterfaceSizeClass? = nil
  ) -> Bool {
    if verticalSizeClass == .compact {
      return true
    }
    return containerSize.height > 0 && containerSize.height < 480 && containerSize.width > containerSize.height
  }

  public static func cardMaxWidth(
    containerSize: CGSize,
    isRegularWidth: Bool,
    isCompactLandscape: Bool
  ) -> CGFloat? {
    let isLandscape = containerSize.width > containerSize.height
    if isCompactLandscape {
      let available = containerSize.width > 0 ? max(280, containerSize.width - 48) : 380
      return min(available, 380)
    }
    if isRegularWidth || isLandscape {
      let available = containerSize.width > 0 ? max(320, containerSize.width - 48) : 420
      return min(available, 420)
    }
    return nil
  }

  public static func cornerRadius(
    containerSize: CGSize,
    safeAreaBottom: CGFloat,
    isRegularWidth: Bool,
    isCompactLandscape: Bool? = nil
  ) -> CGFloat {
    let compactLandscape = isCompactLandscape ?? Self.isCompactLandscape(containerSize: containerSize)
    if compactLandscape {
      return 34
    }
    if isRegularWidth || safeAreaBottom <= 0 {
      return 32
    }
    return 42
  }

  public static func horizontalOuterPadding(
    containerSize: CGSize,
    isRegularWidth: Bool,
    isCompactLandscape: Bool? = nil
  ) -> CGFloat {
    let compactLandscape = isCompactLandscape ?? Self.isCompactLandscape(containerSize: containerSize)
    if compactLandscape {
      return 24
    }
    if isRegularWidth || containerSize.width > containerSize.height {
      return 20
    }
    return 10
  }

  public static func topInnerPadding(
    isCompactLandscape: Bool,
    keyboardHeight: CGFloat = 0
  ) -> CGFloat {
    if isCompactLandscape {
      return keyboardHeight > 0 ? 10 : 14
    }
    return 26
  }

  public static func bottomOuterPadding(
    keyboardHeight: CGFloat,
    safeAreaBottom: CGFloat
  ) -> CGFloat {
    if keyboardHeight > 0 {
      return keyboardHeight + 10
    }
    return safeAreaBottom > 0 ? 8 : 12
  }

  public static func bottomInnerPadding(
    keyboardHeight: CGFloat,
    safeAreaBottom: CGFloat,
    isCompactLandscape: Bool
  ) -> CGFloat {
    if isCompactLandscape {
      return keyboardHeight > 0 ? 10 : 12
    }
    if keyboardHeight > 0 {
      return 14
    }
    return safeAreaBottom > 0 ? 20 : 18
  }
}

/// Shared Pinnace-style solid bottom card container (`#FFFFFF` in Light, `#1C1C1E` in Dark, no outer stroke).
public struct VeilBottomCardShell<Content: View>: View {
  public let isDark: Bool
  public let cornerRadius: CGFloat
  public let maxWidth: CGFloat?
  public let horizontalOuterPadding: CGFloat
  public let bottomOuterPadding: CGFloat
  public let keyboardLiftOffset: CGFloat
  public let topInnerPadding: CGFloat
  public let horizontalInnerPadding: CGFloat
  public let bottomInnerPadding: CGFloat
  public let heroSurfaceID: String?
  public let heroNamespace: Namespace.ID?
  @ViewBuilder public let content: () -> Content

  public init(
    isDark: Bool,
    cornerRadius: CGFloat,
    maxWidth: CGFloat? = .infinity,
    horizontalOuterPadding: CGFloat,
    bottomOuterPadding: CGFloat,
    keyboardLiftOffset: CGFloat = 0,
    topInnerPadding: CGFloat = 26,
    horizontalInnerPadding: CGFloat = 20,
    bottomInnerPadding: CGFloat = 20,
    heroSurfaceID: String? = nil,
    heroNamespace: Namespace.ID? = nil,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.isDark = isDark
    self.cornerRadius = cornerRadius
    self.maxWidth = maxWidth
    self.horizontalOuterPadding = horizontalOuterPadding
    self.bottomOuterPadding = bottomOuterPadding
    self.keyboardLiftOffset = keyboardLiftOffset
    self.topInnerPadding = topInnerPadding
    self.horizontalInnerPadding = horizontalInnerPadding
    self.bottomInnerPadding = bottomInnerPadding
    self.heroSurfaceID = heroSurfaceID
    self.heroNamespace = heroNamespace
    self.content = content
  }

  public var body: some View {
    content()
      .padding(.top, topInnerPadding)
      .padding(.horizontal, horizontalInnerPadding)
      .padding(.bottom, bottomInnerPadding)
      .frame(maxWidth: maxWidth ?? .infinity)
      .background {
        cardBackgroundSurface
      }
      .shadow(
        color: Color.black.opacity(isDark ? 0.32 : 0.12),
        radius: 20,
        x: 0,
        y: 8
      )
      .environment(\.colorScheme, isDark ? .dark : .light)
      .padding(.horizontal, horizontalOuterPadding)
      .padding(.bottom, bottomOuterPadding)
      .offset(y: -keyboardLiftOffset)
      .frame(maxWidth: .infinity, alignment: .bottom)
  }

  @ViewBuilder
  private var cardBackgroundSurface: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    if let heroSurfaceID, let heroNamespace {
      shape
        .fill(VeilBottomCardPalette.surfaceColor(isDark: isDark))
        .matchedGeometryEffect(id: heroSurfaceID, in: heroNamespace)
    } else {
      shape
        .fill(VeilBottomCardPalette.surfaceColor(isDark: isDark))
    }
  }
}

/// Full-width capsule secondary action button (`#F2F2F7` / `#2C2C2E` fill with system-blue accent text).
public struct BottomCardCancelButton: View {
  public let title: String
  public let isDark: Bool
  public let isCompact: Bool
  public let action: () -> Void

  public init(
    title: String = "取消",
    isDark: Bool,
    isCompact: Bool = false,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.isDark = isDark
    self.isCompact = isCompact
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: isCompact ? 15 : 16.5, weight: .semibold))
        .foregroundStyle(Color.accentColor)
        .frame(maxWidth: .infinity)
        .frame(height: isCompact ? 40 : 50)
        .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Capsule())
    }
    .buttonStyle(.veilControl)
  }
}

/// Shared lock-screen unlock content rendered inside `VeilBottomCardShell` on both the home screen
/// and the mid-session fallback overlay.
public struct LockScreenUnlockCardContent: View {
  public let session: PinnaceSessionClient
  public let user: MacUser
  public let fallbackHostName: String
  public let hostKey: String
  public let isDark: Bool
  public let isCompactLandscape: Bool
  public let isKeyboardVisible: Bool
  public let isActiveContext: Bool
  public let dismissKeyboardTrigger: Int
  public let cancelTitle: String
  public let cancelAccessibilityIdentifier: String
  public let heroThumbID: String?
  public let heroTitleID: String?
  public let heroNamespace: Namespace.ID?
  public let morphNamespace: Namespace.ID?
  public let onAvatarFrameChanged: ((CGRect) -> Void)?
  public let onCancel: () -> Void

  @State private var password: String = ""
  @State private var allowBiometricUnlock: Bool = true
  @State private var hasSavedPassword: Bool = false
  @State private var biometryKind: HostBiometryKind = .passcodeOnly
  @State private var syncedCredentialHostKey: String? = nil
  @State private var isBiometricPromptRunning: Bool = false
  @State private var biometricVerified: Bool = false
  @State private var autoTriggeredKey: String? = nil
  @State private var biometricNotice: String?
  @State private var biometricTask: Task<Void, Never>?
  @FocusState private var isPasswordFocused: Bool

  private enum AvatarStatusState: Equatable {
    case locked
    case authenticating
    case verified
  }

  private struct ResolvedHeaderStatus: Equatable {
    let text: String
    let isError: Bool
    let isRoute: Bool
    let accessibilityID: String

    var textColor: Color {
      isError ? VeilSurface.errorRed : Color.secondary
    }
  }

  public init(
    session: PinnaceSessionClient,
    user: MacUser,
    fallbackHostName: String,
    hostKey: String,
    isDark: Bool,
    isCompactLandscape: Bool,
    isKeyboardVisible: Bool = false,
    isActiveContext: Bool = true,
    dismissKeyboardTrigger: Int = 0,
    cancelTitle: String = "取消",
    cancelAccessibilityIdentifier: String = "cancelConnectionButton",
    heroThumbID: String? = nil,
    heroTitleID: String? = nil,
    heroNamespace: Namespace.ID? = nil,
    morphNamespace: Namespace.ID? = nil,
    onAvatarFrameChanged: ((CGRect) -> Void)? = nil,
    onCancel: @escaping () -> Void
  ) {
    self.session = session
    self.user = user
    self.fallbackHostName = fallbackHostName
    self.hostKey = hostKey
    self.isDark = isDark
    self.isCompactLandscape = isCompactLandscape
    self.isKeyboardVisible = isKeyboardVisible
    self.isActiveContext = isActiveContext
    self.dismissKeyboardTrigger = dismissKeyboardTrigger
    self.cancelTitle = cancelTitle
    self.cancelAccessibilityIdentifier = cancelAccessibilityIdentifier
    self.heroThumbID = heroThumbID
    self.heroTitleID = heroTitleID
    self.heroNamespace = heroNamespace
    self.morphNamespace = morphNamespace
    self.onAvatarFrameChanged = onAvatarFrameChanged
    self.onCancel = onCancel
  }

  private var resolvedHostKey: String {
    if let active = session.activeHostKey, !active.isEmpty { return active }
    return hostKey
  }

  private var displayUserName: String {
    let trimmedName = user.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedName.isEmpty { return trimmedName }
    let trimmedComputer = user.computerName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedComputer.isEmpty { return trimmedComputer }
    return fallbackHostName.isEmpty ? "Mac" : fallbackHostName
  }

  private var canUseBiometricUnlock: Bool {
    guard !resolvedHostKey.isEmpty else { return false }
    guard biometryKind != .passcodeOnly else { return false }
    guard session.hostInfo?.features.contains(.unlock) ?? true else { return false }
    return allowBiometricUnlock && hasSavedPassword
  }

  private var autoTriggerKey: String {
    "\(session.currentUserConnectionEpoch)|\(session.reconnectRecoveryEpoch)|\(resolvedHostKey)|\(isActiveContext ? 1 : 0)"
  }

  private var avatarStatusState: AvatarStatusState {
    if biometricVerified || session.isUnlocking {
      return .verified
    }
    if isBiometricPromptRunning {
      return .authenticating
    }
    return .locked
  }

  private var connectedRouteCaption: String? {
    guard let routeSource = session.routeSource else { return nil }
    let addr = session.resolvedCompactWinningAddressDisplay
    if routeSource == .cloudflareRelay || addr.isEmpty {
      return routeSource.connectedStatusLabel
    }
    return "\(routeSource.connectedStatusLabel) · \(addr)"
  }

  /// Strictly single-slot, mutually-exclusive status subtitle under the user name so route caption
  /// and unlocking/error text can never overlap or ghost during Face ID approval transitions.
  private var resolvedHeaderStatus: ResolvedHeaderStatus? {
    if session.isUnlocking || biometricVerified {
      return ResolvedHeaderStatus(
        text: "正在解锁…",
        isError: false,
        isRoute: false,
        accessibilityID: "lockScreenStatusText"
      )
    }
    if let unlockError = session.unlockError, !unlockError.isEmpty {
      return ResolvedHeaderStatus(
        text: unlockError,
        isError: true,
        isRoute: false,
        accessibilityID: "lockScreenStatusText"
      )
    }
    if let biometricNotice, !biometricNotice.isEmpty {
      return ResolvedHeaderStatus(
        text: biometricNotice,
        isError: false,
        isRoute: false,
        accessibilityID: "lockScreenStatusText"
      )
    }
    if isBiometricPromptRunning {
      return ResolvedHeaderStatus(
        text: "正在验证\(biometryKind.displayName)…",
        isError: false,
        isRoute: false,
        accessibilityID: "lockScreenStatusText"
      )
    }
    if let caption = connectedRouteCaption {
      return ResolvedHeaderStatus(
        text: caption,
        isError: false,
        isRoute: true,
        accessibilityID: "lockScreenConnectionRoute"
      )
    }
    return nil
  }

  private var isUnlockBusyOrVerified: Bool {
    session.isUnlocking || biometricVerified || isBiometricPromptRunning
  }

  public var body: some View {
    let avatarSize: CGFloat = isCompactLandscape ? 44 : 74
    let fieldHeight: CGFloat = isCompactLandscape ? 40 : 48
    let showAvatar = !(isCompactLandscape && isKeyboardVisible)

    VStack(spacing: 0) {
      if showAvatar {
        userAvatar(size: avatarSize)
          .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("connectionForegroundSpace"))
          } action: { rect in
            if rect.width > 10, rect.height > 10 {
              onAvatarFrameChanged?(rect)
            }
          }

        Spacer().frame(height: isCompactLandscape ? 6 : 10)
      }

      unlockUserTitleView

      if let headerStatus = resolvedHeaderStatus {
        Spacer().frame(height: isCompactLandscape ? 2 : 4)

        unlockHeaderStatusSlot(headerStatus)
      }

      Spacer().frame(height: isCompactLandscape ? 9 : 16)

      HStack(spacing: 8) {
        SecureField(
          "",
          text: $password,
          prompt: Text("输入密码")
            .foregroundColor(isDark ? Color.white.opacity(0.36) : Color.black.opacity(0.34))
        )
        .textContentType(.password)
        .submitLabel(.go)
        .focused($isPasswordFocused)
        .font(.system(size: 16))
        .foregroundStyle(.primary)
        .tint(Color.accentColor)
        .disabled(isUnlockBusyOrVerified)
        .accessibilityIdentifier("lockScreenPasswordField")
        .onSubmit {
          submitManualUnlock()
        }

        Group {
          if biometricVerified && !session.isUnlocking {
            Image(systemName: "checkmark.circle.fill")
              .font(.system(size: 20, weight: .semibold))
              .foregroundStyle(VeilSurface.onlineGreen)
              .transition(.opacity)
          } else if isUnlockBusyOrVerified {
            ProgressView()
              .controlSize(.small)
          } else if !password.isEmpty {
            Button {
              submitManualUnlock()
            } label: {
              Image(systemName: "arrow.right.circle.fill")
                .font(.system(size: 24))
                .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.veilCompactIcon)
            .accessibilityLabel("解锁")
            .accessibilityIdentifier("lockScreenUnlockButton")
          } else if canUseBiometricUnlock {
            Button {
              triggerBiometricUnlock(isAuto: false)
            } label: {
              Image(systemName: biometryKind.symbolName)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
            }
            .buttonStyle(.veilCompactIcon)
            .accessibilityLabel("使用\(biometryKind.displayName)解锁")
            .accessibilityIdentifier("lockScreenBiometricButton")
          }
        }
        .animation(VeilMotion.control, value: isUnlockBusyOrVerified)
      }
      .padding(.leading, 18)
      .padding(.trailing, 12)
      .frame(height: fieldHeight)
      .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Capsule())

      if biometryKind != .passcodeOnly {
        Spacer().frame(height: isCompactLandscape ? 8 : 14)

        Button {
          HapticFeedback.shared.impact(.light)
          allowBiometricUnlock.toggle()
          if !resolvedHostKey.isEmpty {
            HostPasswordStore.shared.setBiometricUnlockEnabled(allowBiometricUnlock, for: resolvedHostKey)
          }
        } label: {
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: allowBiometricUnlock ? "checkmark.circle.fill" : "circle")
              .font(.system(size: 21))
              .foregroundStyle(allowBiometricUnlock ? Color.accentColor : Color.secondary.opacity(0.65))
              .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
              Text("允许使用\(biometryKind.displayName)解锁")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
              Text("密码会安全存储在这台设备上。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
          }
          .padding(.horizontal, 4)
          .contentShape(Rectangle())
        }
        .buttonStyle(.veilRow)
        .disabled(isUnlockBusyOrVerified)
        .accessibilityIdentifier("lockScreenBiometricToggle")
      }

      Spacer().frame(height: isCompactLandscape ? 10 : 18)

      unlockCancelActionView
        .accessibilityIdentifier(cancelAccessibilityIdentifier)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("screenLockedCard")
    .onAppear {
      syncCredentialPreferences(force: true)
      if session.controller != .you {
        session.takeControl()
      }
    }
    .onDisappear {
      biometricTask?.cancel()
      biometricTask = nil
      autoTriggeredKey = nil
      syncedCredentialHostKey = nil
      isBiometricPromptRunning = false
      biometricVerified = false
      isPasswordFocused = false
      password = ""
    }
    .onChange(of: dismissKeyboardTrigger) { _, _ in
      isPasswordFocused = false
    }
    .onChange(of: session.activeHostKey) { _, _ in
      syncCredentialPreferences(force: true)
    }
    .onChange(of: session.isUnlocking) { _, newValue in
      if !newValue && session.lockedUser != nil {
        biometricVerified = false
      }
    }
    .onChange(of: session.unlockError) { _, newValue in
      if newValue != nil {
        biometricVerified = false
      }
    }
    .onChange(of: session.savedCredentialInvalidatedSequence) { _, _ in
      syncCredentialPreferences(force: true)
      biometricVerified = false
      biometricNotice = nil
      isPasswordFocused = true
    }
    .task(id: autoTriggerKey) {
      await settleAndMaybeTriggerUnlock()
    }
  }

  @ViewBuilder
  private func userAvatar(size: CGFloat) -> some View {
    let state = avatarStatusState
    let badgeSize: CGFloat = isCompactLandscape ? 20 : 26
    let badgeIconSize: CGFloat = isCompactLandscape ? 10 : 12.5
    let ringColor: Color = switch state {
    case .verified:
      VeilSurface.onlineGreen.opacity(isDark ? 0.70 : 0.60)
    case .authenticating:
      Color.accentColor.opacity(isDark ? 0.50 : 0.40)
    case .locked:
      isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }
    let ringWidth: CGFloat = state == .verified ? 1.75 : 0.85

    let portrait = Group {
      if let jpeg = user.picture, let image = UIImage(data: jpeg) {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .clipShape(Circle())
      } else {
        ZStack {
          Circle()
            .fill(VeilBottomCardPalette.pillFill(isDark: isDark))
          Image(systemName: "person.fill")
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.45))
        }
        .frame(width: size, height: size)
      }
    }

    let baseAvatar = portrait
      .overlay {
        Circle()
          .stroke(ringColor, lineWidth: ringWidth)
      }
      .overlay(alignment: .bottomTrailing) {
        avatarStatusBadge(state: state, size: badgeSize, iconSize: badgeIconSize)
          .offset(x: isCompactLandscape ? 2 : 3, y: isCompactLandscape ? 2 : 3)
      }
      .scaleEffect(state == .verified ? 1.04 : 1.0)
      .animation(VeilMotion.control, value: state)

    if let heroThumbID, let heroNamespace {
      baseAvatar.matchedGeometryEffect(id: heroThumbID, in: heroNamespace)
    } else {
      baseAvatar
    }
  }

  private func avatarStatusBadge(state: AvatarStatusState, size: CGFloat, iconSize: CGFloat) -> some View {
    let symbolName: String = switch state {
    case .locked: "lock.fill"
    case .authenticating: biometryKind.symbolName
    case .verified: "checkmark"
    }
    let symbolColor: Color = switch state {
    case .locked:
      isDark ? Color.white.opacity(0.75) : Color.black.opacity(0.62)
    case .authenticating:
      Color.accentColor
    case .verified:
      .white
    }

    return ZStack {
      switch state {
      case .locked:
        Circle()
          .fill(VeilBottomCardPalette.pillFill(isDark: isDark))
      case .authenticating:
        Circle()
          .fill(VeilBottomCardPalette.surfaceColor(isDark: isDark))
        Circle()
          .fill(Color.accentColor.opacity(isDark ? 0.24 : 0.14))
      case .verified:
        Circle()
          .fill(VeilSurface.onlineGreen)
      }

      Image(systemName: symbolName)
        .font(.system(size: iconSize, weight: state == .verified ? .bold : .semibold))
        .foregroundStyle(symbolColor)
        .contentTransition(.symbolEffect(.replace))
    }
    .frame(width: size, height: size)
    .overlay {
      Circle()
        .stroke(VeilBottomCardPalette.surfaceColor(isDark: isDark), lineWidth: 2)
    }
    .shadow(color: Color.black.opacity(isDark ? 0.24 : 0.08), radius: 3, y: 1)
  }

  @ViewBuilder
  private var unlockUserTitleView: some View {
    let title = Text(displayUserName)
      .font(.system(size: isCompactLandscape ? 17 : 19, weight: .bold))
      .foregroundStyle(.primary)
      .lineLimit(1)
      .multilineTextAlignment(.center)
      .accessibilityIdentifier("lockScreenUserName")
    if let heroTitleID, let heroNamespace {
      title.matchedGeometryEffect(id: heroTitleID, in: heroNamespace, properties: .position)
    } else {
      title
    }
  }

  private func unlockHeaderStatusSlot(_ status: ResolvedHeaderStatus) -> some View {
    Text(status.text)
      .font(.system(size: status.isRoute ? 12 : 13, weight: .medium).monospacedDigit())
      .foregroundStyle(status.textColor)
      .lineLimit(status.isError ? 2 : 1)
      .truncationMode(.middle)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .frame(minHeight: 18)
      .contentTransition(.identity)
      .transaction { $0.animation = nil }
      .accessibilityIdentifier(status.accessibilityID)
  }

  @ViewBuilder
  private var unlockCancelActionView: some View {
    let button = BottomCardCancelButton(
      title: cancelTitle,
      isDark: isDark,
      isCompact: isCompactLandscape
    ) {
      biometricTask?.cancel()
      biometricTask = nil
      isPasswordFocused = false
      onCancel()
    }
    if let morphNamespace {
      button.matchedGeometryEffect(id: "cardAction", in: morphNamespace)
    } else {
      button
    }
  }

  private func syncCredentialPreferences(force: Bool = false) {
    let key = resolvedHostKey
    if !force && syncedCredentialHostKey == key {
      return
    }
    let resolvedBiometry = HostPasswordStore.shared.biometryKind
    biometryKind = resolvedBiometry
    guard !key.isEmpty else {
      syncedCredentialHostKey = nil
      hasSavedPassword = false
      allowBiometricUnlock = resolvedBiometry != .passcodeOnly
      return
    }
    syncedCredentialHostKey = key
    hasSavedPassword = HostPasswordStore.shared.hasSavedPassword(for: key)
    allowBiometricUnlock = HostPasswordStore.shared.isBiometricUnlockEnabled(for: key)
  }

  private func submitManualUnlock() {
    guard !password.isEmpty, !session.isUnlocking, !isBiometricPromptRunning else { return }
    biometricNotice = nil
    let key = resolvedHostKey
    if !key.isEmpty {
      HostPasswordStore.shared.setBiometricUnlockEnabled(allowBiometricUnlock, for: key)
    }
    session.unlockScreen(password: password, source: .manual)
  }

  private func settleAndMaybeTriggerUnlock() async {
    syncCredentialPreferences()
    guard isActiveContext,
          session.isActiveStreamingSession,
          session.lockedUser != nil,
          !session.isInteractivePairingState
    else { return }

    try? await Task.sleep(for: .milliseconds(60))
    guard !Task.isCancelled,
          isActiveContext,
          session.isActiveStreamingSession,
          session.lockedUser != nil,
          !session.isInteractivePairingState,
          !session.isUnlocking,
          !isBiometricPromptRunning
    else { return }

    let currentKey = autoTriggerKey
    let shouldAuto = (autoTriggeredKey != currentKey) && canUseBiometricUnlock
    lockUnlockLog.notice(
      "settleAndMaybeTriggerUnlock shouldAuto=\(shouldAuto) hasSaved=\(self.hasSavedPassword) allowBio=\(self.allowBiometricUnlock) kind=\(self.biometryKind.symbolName, privacy: .public) hostPrefix=\(String(self.resolvedHostKey.prefix(8)), privacy: .public)"
    )

    if shouldAuto {
      autoTriggeredKey = currentKey
      isPasswordFocused = false
      await performBiometricUnlock(isAuto: true)
    } else if !isBiometricPromptRunning {
      isPasswordFocused = true
    }
  }

  private func triggerBiometricUnlock(isAuto: Bool) {
    biometricTask?.cancel()
    biometricTask = Task { @MainActor in
      await performBiometricUnlock(isAuto: isAuto)
    }
  }

  private func performBiometricUnlock(isAuto: Bool) async {
    let key = resolvedHostKey
    guard !key.isEmpty,
          session.isActiveStreamingSession,
          session.lockedUser != nil,
          !isBiometricPromptRunning,
          !session.isUnlocking
    else { return }

    isPasswordFocused = false
    biometricNotice = nil
    isBiometricPromptRunning = true
    defer { isBiometricPromptRunning = false }

    let hostName = session.hostInfo?.computerName ?? fallbackHostName
    let reason = "验证身份以解锁「\(hostName.isEmpty ? "Mac" : hostName)」"
    lockUnlockLog.notice("performBiometricUnlock isAuto=\(isAuto) hostPrefix=\(String(key.prefix(8)), privacy: .public)")
    let result = await HostPasswordStore.shared.loadPassword(for: key, reason: reason)
    guard !Task.isCancelled,
          resolvedHostKey == key,
          session.isActiveStreamingSession,
          session.lockedUser != nil
    else { return }

    switch result {
    case .unlocked(let savedPassword):
      lockUnlockLog.notice("performBiometricUnlock result=unlocked; sending unlockScreen")
      biometricVerified = true
      session.unlockScreen(password: savedPassword, source: .savedBiometric)
      if !session.isUnlocking {
        biometricVerified = false
      }
    case .cancelled:
      lockUnlockLog.notice("performBiometricUnlock result=cancelled")
      biometricNotice = "已取消\(biometryKind.displayName)验证，请输入密码或点击重试。"
      isPasswordFocused = true
    case .failed(let message):
      lockUnlockLog.notice("performBiometricUnlock result=failed")
      biometricNotice = message ?? "\(biometryKind.displayName)验证未通过，请输入密码。"
      isPasswordFocused = true
    case .notFound:
      lockUnlockLog.notice("performBiometricUnlock result=notFound isAuto=\(isAuto)")
      syncCredentialPreferences(force: true)
      biometricNotice = isAuto
        ? "未读取到已保存的密码，请重新输入一次 Mac 登录密码。"
        : "未找到已保存密码，请输入密码。"
      isPasswordFocused = true
    }
  }
}

/// Observes the hosting `UIWindowScene` userInterfaceStyle directly so overlays nested inside
/// forced-dark containers (such as `SessionContainerView`) still match the system Light/Dark setting.
struct SystemColorSchemeObserverView: UIViewRepresentable {
  @Binding var colorScheme: ColorScheme

  final class Coordinator {
    weak var observedScene: UIWindowScene?
    var registration: (any UITraitChangeRegistration)?
  }

  final class AnchorView: UIView {
    var onWindowMoved: ((UIWindowScene?) -> Void)?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      onWindowMoved?(window?.windowScene)
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeUIView(context: Context) -> AnchorView {
    let view = AnchorView(frame: .zero)
    view.isHidden = true
    view.isUserInteractionEnabled = false
    let binding = _colorScheme
    view.onWindowMoved = { [weak coordinator = context.coordinator] scene in
      guard let coordinator else { return }
      Task { @MainActor in
        Self.attach(to: scene, coordinator: coordinator) { next in
          if binding.wrappedValue != next {
            binding.wrappedValue = next
          }
        }
      }
    }
    return view
  }

  func updateUIView(_ uiView: AnchorView, context: Context) {
    let binding = _colorScheme
    Self.attach(to: uiView.window?.windowScene, coordinator: context.coordinator) { next in
      if binding.wrappedValue != next {
        binding.wrappedValue = next
      }
    }
  }

  static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
    if let scene = coordinator.observedScene, let registration = coordinator.registration {
      scene.unregisterForTraitChanges(registration)
    }
    coordinator.observedScene = nil
    coordinator.registration = nil
  }

  static func currentSystemColorScheme() -> ColorScheme {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first(where: { $0.session.role == .windowApplication }) ?? scenes.first
    let style = scene?.traitCollection.userInterfaceStyle ?? .light
    return style == .dark ? .dark : .light
  }

  @MainActor
  private static func attach(
    to scene: UIWindowScene?,
    coordinator: Coordinator,
    update: @escaping @MainActor (ColorScheme) -> Void
  ) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let targetScene = scene ?? scenes.first(where: { $0.session.role == .windowApplication }) ?? scenes.first
    guard let targetScene else { return }
    let resolved: ColorScheme = targetScene.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    update(resolved)

    if coordinator.observedScene === targetScene, coordinator.registration != nil {
      return
    }
    if let oldScene = coordinator.observedScene, let oldReg = coordinator.registration {
      oldScene.unregisterForTraitChanges(oldReg)
    }
    coordinator.observedScene = targetScene
    coordinator.registration = targetScene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (env: UIWindowScene, _) in
      let next: ColorScheme = env.traitCollection.userInterfaceStyle == .dark ? .dark : .light
      Task { @MainActor in
        update(next)
      }
    }
  }
}

/// Standalone reusable Wake-on-LAN + reconnect pill action styled for `VeilBottomCardShell` failure cards.
public struct BottomCardWakeAndReconnectButton: View {
  public let host: TrustedHost
  public let isDark: Bool
  public let isCompact: Bool
  public let store: TrustedHostStore
  public let onReconnect: () -> Void

  @State private var isWaking = false
  @State private var statusNotice: String?

  public init(
    host: TrustedHost,
    isDark: Bool,
    isCompact: Bool = false,
    store: TrustedHostStore = TrustedHostStore(),
    onReconnect: @escaping () -> Void
  ) {
    self.host = host
    self.isDark = isDark
    self.isCompact = isCompact
    self.store = store
    self.onReconnect = onReconnect
  }

  public var body: some View {
    VStack(spacing: 6) {
      Button {
        Task { await wakeAndReconnect() }
      } label: {
        HStack(spacing: 7) {
          if isWaking {
            ProgressView()
              .controlSize(.small)
          } else {
            Image(systemName: "power")
              .font(.system(size: 14, weight: .semibold))
          }
          Text(isWaking ? "正在发送唤醒包…" : "唤醒并重连")
            .font(.system(size: isCompact ? 14.5 : 15, weight: .semibold))
        }
        .foregroundStyle(Color.accentColor)
        .frame(maxWidth: .infinity)
        .frame(height: isCompact ? 38 : 46)
        .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Capsule())
      }
      .buttonStyle(.veilControl)
      .disabled(isWaking || !host.hasValidMACAddress)
      .accessibilityIdentifier("bottomCardWakeAndReconnectButton")

      if let statusNotice {
        Text(statusNotice)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
  }

  private func wakeAndReconnect() async {
    guard !isWaking else { return }
    isWaking = true
    defer { isWaking = false }
    let result = await HostRecoveryService.sendWakeOnLAN(for: host, store: store)
    switch result {
    case .success:
      HapticFeedback.shared.impact(.medium)
      statusNotice = "已发送魔术包，正在重连…"
      try? await Task.sleep(for: .milliseconds(1_200))
      guard !Task.isCancelled else { return }
      onReconnect()
    case .failure(let error):
      statusNotice = error.localizedDescription
    }
  }
}

/// Action descriptor for `VeilActionBottomCardContent`.
public struct VeilBottomCardAction: Identifiable {
  public enum Role {
    case primary
    case secondary
    case destructive
    case cancel
  }

  public let id: String
  public let title: String
  public let role: Role
  public let isLoading: Bool
  public let isDisabled: Bool
  public let accessibilityIdentifier: String?
  public let action: () -> Void

  public init(
    id: String? = nil,
    title: String,
    role: Role = .secondary,
    isLoading: Bool = false,
    isDisabled: Bool = false,
    accessibilityIdentifier: String? = nil,
    action: @escaping () -> Void
  ) {
    self.id = id ?? accessibilityIdentifier ?? title
    self.title = title
    self.role = role
    self.isLoading = isLoading
    self.isDisabled = isDisabled
    self.accessibilityIdentifier = accessibilityIdentifier
    self.action = action
  }
}

/// Shared modal overlay presenting any confirmation, error, or recovery prompt in the exact same
/// bottom-anchored `VeilBottomCardShell` geometry and zero-overshoot motion as connection/unlock cards.
public struct VeilBottomCardModalOverlay<Content: View>: View {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  public let isDark: Bool
  public let isInsideSheet: Bool
  public let dimOpacity: Double
  public let accessibilityIdentifier: String?
  public let onDismissBackdrop: (() -> Void)?
  @ViewBuilder public let content: (_ isCompactLandscape: Bool) -> Content

  public init(
    isDark: Bool,
    isInsideSheet: Bool = false,
    dimOpacity: Double = 0.28,
    accessibilityIdentifier: String? = nil,
    onDismissBackdrop: (() -> Void)? = nil,
    @ViewBuilder content: @escaping (_ isCompactLandscape: Bool) -> Content
  ) {
    self.isDark = isDark
    self.isInsideSheet = isInsideSheet
    self.dimOpacity = dimOpacity
    self.accessibilityIdentifier = accessibilityIdentifier
    self.onDismissBackdrop = onDismissBackdrop
    self.content = content
  }

  public var body: some View {
    GeometryReader { geo in
      let containerSize = geo.size
      let isCompactLandscape = VeilBottomCardLayout.isCompactLandscape(
        containerSize: containerSize,
        verticalSizeClass: verticalSizeClass
      )
      let isRegularWidth = UIDevice.current.userInterfaceIdiom == .pad
        || (horizontalSizeClass == .regular && verticalSizeClass != .compact)
      let fallbackBottom = isInsideSheet ? 0 : SessionSafeAreaMetrics.currentWindowFallback().bottomInset
      let safeAreaBottom = max(geo.safeAreaInsets.bottom, fallbackBottom)
      let rawCornerRadius = VeilBottomCardLayout.cornerRadius(
        containerSize: containerSize,
        safeAreaBottom: safeAreaBottom,
        isRegularWidth: isRegularWidth,
        isCompactLandscape: isCompactLandscape
      )
      let cornerRadius = isInsideSheet ? min(32, rawCornerRadius) : rawCornerRadius
      let horizontalOuterPad = isInsideSheet
        ? (isCompactLandscape ? 20 : 14)
        : VeilBottomCardLayout.horizontalOuterPadding(
            containerSize: containerSize,
            isRegularWidth: isRegularWidth,
            isCompactLandscape: isCompactLandscape
          )
      let cardMaxWidth = VeilBottomCardLayout.cardMaxWidth(
        containerSize: containerSize,
        isRegularWidth: isRegularWidth,
        isCompactLandscape: isCompactLandscape
      )
      let bottomOuterPad = isInsideSheet
        ? (safeAreaBottom > 0 ? 8 : 12)
        : VeilBottomCardLayout.bottomOuterPadding(
            keyboardHeight: 0,
            safeAreaBottom: safeAreaBottom
          )
      let topInnerPad: CGFloat = isCompactLandscape ? 16 : (isInsideSheet ? 22 : 24)
      let bottomInnerPad: CGFloat = isCompactLandscape
        ? 14
        : (isInsideSheet ? (safeAreaBottom > 0 ? 18 : 16) : VeilBottomCardLayout.bottomInnerPadding(
            keyboardHeight: 0,
            safeAreaBottom: safeAreaBottom,
            isCompactLandscape: isCompactLandscape
          ))

      ZStack(alignment: .bottom) {
        Color.black.opacity(dimOpacity)
          .ignoresSafeArea()
          .contentShape(Rectangle())
          .onTapGesture {
            onDismissBackdrop?()
          }

        VeilBottomCardShell(
          isDark: isDark,
          cornerRadius: cornerRadius,
          maxWidth: cardMaxWidth,
          horizontalOuterPadding: horizontalOuterPad,
          bottomOuterPadding: bottomOuterPad,
          keyboardLiftOffset: 0,
          topInnerPadding: topInnerPad,
          horizontalInnerPadding: isCompactLandscape ? 18 : 20,
          bottomInnerPadding: bottomInnerPad
        ) {
          content(isCompactLandscape)
        }
        .accessibilityElement(children: .contain)
        .modifier(OptionalAccessibilityIDModifier(identifier: accessibilityIdentifier))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
    .ignoresSafeArea(edges: isInsideSheet ? [] : .all)
    .transition(.opacity.combined(with: .move(edge: .bottom)))
  }
}

private struct OptionalAccessibilityIDModifier: ViewModifier {
  let identifier: String?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let identifier, !identifier.isEmpty {
      content.accessibilityIdentifier(identifier)
    } else {
      content
    }
  }
}

/// Compact confirmation / error bottom card content with zero outer border and capsule pill actions.
public struct VeilActionBottomCardContent: View {
  public let symbolName: String?
  public let symbolTint: Color
  public let title: String
  public let message: String?
  public let actions: [VeilBottomCardAction]
  public let isDark: Bool
  public let isCompactLandscape: Bool

  public init(
    symbolName: String? = nil,
    symbolTint: Color = .accentColor,
    title: String,
    message: String? = nil,
    actions: [VeilBottomCardAction],
    isDark: Bool,
    isCompactLandscape: Bool
  ) {
    self.symbolName = symbolName
    self.symbolTint = symbolTint
    self.title = title
    self.message = message
    self.actions = actions
    self.isDark = isDark
    self.isCompactLandscape = isCompactLandscape
  }

  public var body: some View {
    VStack(spacing: isCompactLandscape ? 12 : 16) {
      if isCompactLandscape {
        HStack(spacing: 12) {
          if let symbolName {
            symbolBadge(symbolName, size: 36, iconSize: 16)
          }
          VStack(alignment: .leading, spacing: 3) {
            Text(title)
              .font(.system(size: 16, weight: .semibold))
              .foregroundStyle(isDark ? Color.white : Color.primary)
              .lineLimit(2)
              .multilineTextAlignment(.leading)

            if let message, !message.isEmpty {
              Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        VStack(spacing: 8) {
          if let symbolName {
            symbolBadge(symbolName, size: 42, iconSize: 18)
              .padding(.bottom, 2)
          }

          Text(title)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(isDark ? Color.white : Color.primary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

          if let message, !message.isEmpty {
            Text(message)
              .font(.system(size: 13.5))
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity)
      }

      if isCompactLandscape && actions.count <= 3 {
        HStack(spacing: 10) {
          ForEach(Array(actions.reversed())) { item in
            actionButton(item, compact: true)
          }
        }
      } else {
        VStack(spacing: 10) {
          ForEach(actions) { item in
            actionButton(item, compact: false)
          }
        }
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func symbolBadge(_ name: String, size: CGFloat, iconSize: CGFloat) -> some View {
    ZStack {
      Circle()
        .fill(symbolTint.opacity(isDark ? 0.18 : 0.12))
        .frame(width: size, height: size)
      Image(systemName: name)
        .font(.system(size: iconSize, weight: .semibold))
        .foregroundStyle(symbolTint)
    }
  }

  private func actionButton(_ item: VeilBottomCardAction, compact: Bool) -> some View {
    let background: Color = switch item.role {
    case .primary:
      Color.accentColor
    case .destructive:
      VeilSurface.errorRed.opacity(isDark ? 0.22 : 0.12)
    case .secondary, .cancel:
      VeilBottomCardPalette.pillFill(isDark: isDark)
    }
    let foreground: Color = switch item.role {
    case .primary:
      .white
    case .destructive:
      VeilSurface.errorRed
    case .secondary:
      isDark ? .white : .primary
    case .cancel:
      isDark ? Color.white.opacity(0.88) : .primary
    }

    return Button(action: item.action) {
      HStack(spacing: 6) {
        if item.isLoading {
          ProgressView()
            .controlSize(.small)
            .tint(foreground)
        }
        Text(item.title)
          .font(.system(size: compact ? 14 : 15.5, weight: item.role == .cancel ? .medium : .semibold))
          .lineLimit(1)
          .minimumScaleFactor(0.85)
      }
      .foregroundStyle(foreground)
      .frame(maxWidth: .infinity)
      .frame(height: compact ? 38 : 46)
      .background(background, in: Capsule())
    }
    .buttonStyle(.veilControl)
    .disabled(item.isDisabled || item.isLoading)
    .modifier(OptionalAccessibilityIDModifier(identifier: item.accessibilityIdentifier))
  }
}

/// Shared `16:10` preview thumbnail used identically by host list cards, initial connecting card,
/// and mid-session reconnecting / failure bottom cards.
public struct VeilConnectionPreviewThumbnail: View {
  public enum FallbackBadge: Equatable, Sendable {
    case locked
    case online
    case offline
    case unconfirmed
    case reconnecting
    case failed
  }

  public let previewImage: UIImage?
  public let badge: FallbackBadge
  public let isDark: Bool

  public init(
    previewImage: UIImage?,
    badge: FallbackBadge = .unconfirmed,
    isDark: Bool
  ) {
    self.previewImage = previewImage
    self.badge = badge
    self.isDark = isDark
  }

  public var body: some View {
    if let previewImage {
      Image(uiImage: previewImage)
        .resizable()
        .scaledToFill()
    } else {
      ZStack {
        LinearGradient(
          colors: [
            Color(red: 38 / 255, green: 42 / 255, blue: 52 / 255),
            Color(red: 22 / 255, green: 24 / 255, blue: 32 / 255),
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )

        LinearGradient(
          colors: [
            Color.white.opacity(0.06),
            Color.clear,
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )

        VStack(spacing: 5) {
          Image(systemName: "desktopcomputer")
            .font(.system(size: isDark ? 24 : 20, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.62))

          switch badge {
          case .locked:
            HStack(spacing: 3) {
              Image(systemName: "lock.fill")
                .font(.system(size: 8.5, weight: .semibold))
              Text("已锁屏")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.68))
          case .online:
            HStack(spacing: 4) {
              Circle()
                .fill(VeilSurface.onlineGreen)
                .frame(width: 5, height: 5)
              Text("在线")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.68))
          case .reconnecting:
            HStack(spacing: 4) {
              Circle()
                .fill(Color.orange)
                .frame(width: 5, height: 5)
              Text("重连中")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.68))
          case .failed:
            HStack(spacing: 4) {
              Circle()
                .fill(VeilSurface.errorRed)
                .frame(width: 5, height: 5)
              Text("已中断")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.68))
          case .offline, .unconfirmed:
            HStack(spacing: 4) {
              Circle()
                .fill(Color.white.opacity(0.32))
                .frame(width: 5, height: 5)
              Text(badge == .offline ? "离线" : "未确认")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.48))
          }
        }
        .padding(.horizontal, 6)
      }
    }
  }
}

/// Unified bottom-card content rendered inside `VeilBottomCardShell` across BOTH:
/// 1) Initial connecting / failed bottom card in `HostListView`
/// 2) Mid-session network-switch / reconnect / timeout-failed bottom card in `SessionContainerView`
public struct ConnectionBottomCardContent: View {
  public enum Mode {
    case connecting(statusText: String, onCancel: () -> Void)
    case hostListFailed(
      message: String,
      wakeHost: TrustedHost?,
      wakeStore: TrustedHostStore,
      onEditAddress: () -> Void,
      onRetry: () -> Void,
      onDismiss: () -> Void
    )
    case sessionReconnecting(
      statusText: String,
      reasonDetail: String,
      recovery: HostRecoveryState,
      canWakeHost: Bool,
      isSendingWake: Bool,
      wakeFeedback: String?,
      onRetryNow: () -> Void,
      onWake: () -> Void,
      onDisconnect: () -> Void
    )
    case sessionFailed(
      message: String,
      canWakeHost: Bool,
      isSendingWake: Bool,
      wakeFeedback: String?,
      onRetryNow: () -> Void,
      onWake: () -> Void,
      onDisconnect: () -> Void
    )
  }

  public let hostName: String
  public let previewImage: UIImage?
  public let fallbackBadge: VeilConnectionPreviewThumbnail.FallbackBadge
  public let routeText: String?
  public let mode: Mode
  public let isDark: Bool
  public let isCompactLandscape: Bool
  public let isZooming: Bool
  public let heroThumbID: String?
  public let heroTitleID: String?
  public let heroNamespace: Namespace.ID?
  public let morphNamespace: Namespace.ID?
  public let thumbnailCoordinateSpaceName: String?
  public let onThumbnailFrameChanged: ((CGRect) -> Void)?

  public init(
    hostName: String,
    previewImage: UIImage?,
    fallbackBadge: VeilConnectionPreviewThumbnail.FallbackBadge = .unconfirmed,
    routeText: String?,
    mode: Mode,
    isDark: Bool,
    isCompactLandscape: Bool,
    isZooming: Bool = false,
    heroThumbID: String? = nil,
    heroTitleID: String? = nil,
    heroNamespace: Namespace.ID? = nil,
    morphNamespace: Namespace.ID? = nil,
    thumbnailCoordinateSpaceName: String? = nil,
    onThumbnailFrameChanged: ((CGRect) -> Void)? = nil
  ) {
    self.hostName = hostName
    self.previewImage = previewImage
    self.fallbackBadge = fallbackBadge
    self.routeText = routeText
    self.mode = mode
    self.isDark = isDark
    self.isCompactLandscape = isCompactLandscape
    self.isZooming = isZooming
    self.heroThumbID = heroThumbID
    self.heroTitleID = heroTitleID
    self.heroNamespace = heroNamespace
    self.morphNamespace = morphNamespace
    self.thumbnailCoordinateSpaceName = thumbnailCoordinateSpaceName
    self.onThumbnailFrameChanged = onThumbnailFrameChanged
  }

  private var isFailureMode: Bool {
    switch mode {
    case .hostListFailed, .sessionFailed: true
    case .connecting, .sessionReconnecting: false
    }
  }

  public var body: some View {
    let thumbW: CGFloat = isCompactLandscape ? 112 : 168
    let thumbH: CGFloat = thumbW * (10.0 / 16.0)

    ZStack(alignment: .topTrailing) {
      VStack(spacing: 0) {
        thumbnailBox(width: thumbW, height: thumbH)

        if let routeText, !routeText.isEmpty {
          Spacer().frame(height: isCompactLandscape ? 6 : 10)

          Text(routeText)
            .font(.system(size: isCompactLandscape ? 12 : 12.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityIdentifier("bottomCardConnectionRoute")
        }

        Spacer().frame(height: isCompactLandscape ? 8 : 12)

        titleView

        Spacer().frame(height: isCompactLandscape ? 5 : 8)

        statusAndActionsSection
      }
      .frame(maxWidth: .infinity)

      if case .hostListFailed(_, _, _, _, _, let onDismiss) = mode {
        Button(action: onDismiss) {
          Image(systemName: "xmark")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 28)
            .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Circle())
        }
        .buttonStyle(.veilCompactIcon)
        .offset(y: -6)
        .accessibilityLabel("关闭")
        .accessibilityIdentifier("dismissFailedCardButton")
      }
    }
    .transition(.opacity)
  }

  @ViewBuilder
  private func thumbnailBox(width: CGFloat, height: CGFloat) -> some View {
    let base = Color.clear
      .frame(width: width, height: height)
      .overlay {
        VeilConnectionPreviewThumbnail(
          previewImage: previewImage,
          badge: fallbackBadge,
          isDark: isDark
        )
        .opacity(isFailureMode ? 0.72 : 1.0)
      }
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 0.75)
      )
      .shadow(color: Color.black.opacity(isDark ? 0.24 : 0.08), radius: 10, y: 4)
      .opacity(isZooming ? 0 : 1)
      .accessibilityIdentifier("connectionHeroThumbnail")

    let geometryTracked = Group {
      if let spaceName = thumbnailCoordinateSpaceName, let onThumbnailFrameChanged {
        base.onGeometryChange(for: CGRect.self) { proxy in
          proxy.frame(in: .named(spaceName))
        } action: { rect in
          if rect.width > 10, rect.height > 10 {
            onThumbnailFrameChanged(rect)
          }
        }
      } else {
        base
      }
    }

    if let heroThumbID, let heroNamespace {
      geometryTracked.matchedGeometryEffect(id: heroThumbID, in: heroNamespace)
    } else {
      geometryTracked
    }
  }

  @ViewBuilder
  private var titleView: some View {
    let base = Text(hostName)
      .font(.system(size: isCompactLandscape ? 17 : 19, weight: .semibold))
      .foregroundStyle(.primary)
      .lineLimit(1)
      .frame(height: isCompactLandscape ? 21 : 24)

    if let heroTitleID, let heroNamespace {
      base.matchedGeometryEffect(id: heroTitleID, in: heroNamespace, properties: .position)
    } else {
      base
    }
  }

  @ViewBuilder
  private var statusAndActionsSection: some View {
    switch mode {
    case .connecting(let statusText, let onCancel):
      statusRow(text: statusText)
        .modifier(OptionalMatchedGeometryModifier(id: "cardStatus", namespace: morphNamespace, properties: .position))
        .accessibilityIdentifier("bottomCardConnectionStatus")

      Spacer().frame(height: isCompactLandscape ? 12 : 20)

      BottomCardCancelButton(
        title: "取消",
        isDark: isDark,
        isCompact: isCompactLandscape,
        action: onCancel
      )
      .modifier(OptionalMatchedGeometryModifier(id: "cardAction", namespace: morphNamespace))
      .accessibilityIdentifier("cancelConnectionButton")

    case .hostListFailed(let message, let wakeHost, let wakeStore, let onEditAddress, let onRetry, _):
      errorRow(message: message)
        .modifier(OptionalMatchedGeometryModifier(id: "cardStatus", namespace: morphNamespace, properties: .position))
        .transition(.opacity)
        .accessibilityIdentifier("bottomCardConnectionError")

      Spacer().frame(height: isCompactLandscape ? 12 : 18)

      VStack(spacing: isCompactLandscape ? 8 : 10) {
        if let wakeHost, wakeHost.hasValidMACAddress {
          BottomCardWakeAndReconnectButton(
            host: wakeHost,
            isDark: isDark,
            isCompact: isCompactLandscape,
            store: wakeStore,
            onReconnect: onRetry
          )
        }

        HStack(spacing: 10) {
          Button(action: onEditAddress) {
            Text("修改地址")
              .font(.system(size: isCompactLandscape ? 14.5 : 15, weight: .semibold))
              .foregroundStyle(.primary)
              .frame(maxWidth: .infinity)
              .frame(height: isCompactLandscape ? 40 : 48)
              .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Capsule())
          }
          .buttonStyle(.veilControl)
          .accessibilityIdentifier("editFailedAddressButton")

          Button(action: onRetry) {
            Text("重试")
              .font(.system(size: isCompactLandscape ? 14.5 : 15, weight: .semibold))
              .foregroundStyle(.white)
              .frame(maxWidth: .infinity)
              .frame(height: isCompactLandscape ? 40 : 48)
              .background(Color.accentColor, in: Capsule())
          }
          .buttonStyle(.veilControl)
          .accessibilityIdentifier("retryFailedConnectionButton")
        }
      }
      .modifier(OptionalMatchedGeometryModifier(id: "cardAction", namespace: morphNamespace))
      .transition(.opacity)

    case .sessionReconnecting(
      let statusText,
      let reasonDetail,
      let recovery,
      let canWakeHost,
      let isSendingWake,
      let wakeFeedback,
      let onRetryNow,
      let onWake,
      let onDisconnect
    ):
      VStack(spacing: 4) {
        statusRow(text: statusText)
          .accessibilityIdentifier("bottomCardConnectionStatus")

        if recovery.isActive {
          TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let elapsedText = recovery.formattedElapsedAndWindow(at: context.date)
            let probeText = recovery.isProbingNow
              ? "正在探测…"
              : "\(recovery.secondsUntilNextProbe(at: context.date)) 秒后重试"
            Text("已持续 \(elapsedText) · \(probeText)")
              .font(.system(size: 12).monospacedDigit())
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        } else if !reasonDetail.isEmpty {
          Text(reasonDetail)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }

        if let wakeFeedback, !wakeFeedback.isEmpty {
          Text(wakeFeedback)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }

      Spacer().frame(height: isCompactLandscape ? 12 : 18)

      sessionRecoveryActions(
        primaryTitle: "立即重试",
        canWakeHost: canWakeHost,
        wakeButtonTitle: isSendingWake ? "正在发送唤醒包…" : "唤醒 Mac",
        isSendingWake: isSendingWake,
        onDisconnect: onDisconnect,
        onWake: onWake,
        onPrimary: onRetryNow
      )

    case .sessionFailed(
      let message,
      let canWakeHost,
      let isSendingWake,
      let wakeFeedback,
      let onRetryNow,
      let onWake,
      let onDisconnect
    ):
      VStack(spacing: 4) {
        errorRow(message: message)
          .accessibilityIdentifier("bottomCardConnectionError")

        if let wakeFeedback, !wakeFeedback.isEmpty {
          Text(wakeFeedback)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }

      Spacer().frame(height: isCompactLandscape ? 12 : 18)

      sessionRecoveryActions(
        primaryTitle: "重试",
        canWakeHost: canWakeHost,
        wakeButtonTitle: isSendingWake ? "正在发送唤醒包…" : "唤醒并重连",
        isSendingWake: isSendingWake,
        onDisconnect: onDisconnect,
        onWake: onWake,
        onPrimary: onRetryNow
      )
    }
  }

  private func statusRow(text: String) -> some View {
    HStack(spacing: 7) {
      ProgressView()
        .controlSize(.small)
      Text(text)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.secondary)
        .contentTransition(.opacity)
    }
    .frame(height: 20)
    .clipped()
    .animation(VeilMotion.control, value: text)
  }

  private func errorRow(message: String) -> some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 13))
        .foregroundStyle(VeilSurface.errorRed)
        .padding(.top, 2)
      Text(message)
        .font(.system(size: isCompactLandscape ? 13 : 13.5, weight: .medium))
        .foregroundStyle(.primary.opacity(0.86))
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 6)
  }

  private func sessionRecoveryActions(
    primaryTitle: String,
    canWakeHost: Bool,
    wakeButtonTitle: String,
    isSendingWake: Bool,
    onDisconnect: @escaping () -> Void,
    onWake: @escaping () -> Void,
    onPrimary: @escaping () -> Void
  ) -> some View {
    VStack(spacing: isCompactLandscape ? 8 : 10) {
      if canWakeHost {
        Button(action: onWake) {
          HStack(spacing: 7) {
            if isSendingWake {
              ProgressView()
                .controlSize(.small)
            } else {
              Image(systemName: "power")
                .font(.system(size: 14, weight: .semibold))
            }
            Text(wakeButtonTitle)
              .font(.system(size: isCompactLandscape ? 14.5 : 15, weight: .semibold))
              .lineLimit(1)
              .minimumScaleFactor(0.85)
          }
          .foregroundStyle(Color.accentColor)
          .frame(maxWidth: .infinity)
          .frame(height: isCompactLandscape ? 38 : 46)
          .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Capsule())
        }
        .buttonStyle(.veilControl)
        .disabled(isSendingWake)
        .accessibilityIdentifier("reconnectWakeButton")
      }

      HStack(spacing: 10) {
        Button(action: onDisconnect) {
          Text("断开")
            .font(.system(size: isCompactLandscape ? 14.5 : 15, weight: .semibold))
            .foregroundStyle(VeilSurface.errorRed)
            .frame(maxWidth: .infinity)
            .frame(height: isCompactLandscape ? 40 : 48)
            .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Capsule())
        }
        .buttonStyle(.veilControl)
        .accessibilityIdentifier("reconnectDisconnectButton")

        Button(action: onPrimary) {
          Text(primaryTitle)
            .font(.system(size: isCompactLandscape ? 14.5 : 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: isCompactLandscape ? 40 : 48)
            .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.veilControl)
        .accessibilityIdentifier("reconnectRetryNowButton")
      }
    }
  }
}

private struct OptionalMatchedGeometryModifier: ViewModifier {
  let id: String
  let namespace: Namespace.ID?
  var properties: MatchedGeometryProperties = .frame

  @ViewBuilder
  func body(content: Content) -> some View {
    if let namespace {
      content.matchedGeometryEffect(id: id, in: namespace, properties: properties)
    } else {
      content
    }
  }
}
