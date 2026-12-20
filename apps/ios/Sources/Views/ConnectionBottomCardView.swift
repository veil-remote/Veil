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

/// Bottom-card presentation for mid-session transport interruption & auto-reconnect progress.
public struct ReconnectingBottomCardContent: View {
  public let attempt: Int
  public let reason: String
  public let recovery: HostRecoveryState
  public let canWakeHost: Bool
  public let isSendingWake: Bool
  public let wakeFeedback: String?
  public let isDark: Bool
  public let isCompactLandscape: Bool
  public let onRetryNow: () -> Void
  public let onWake: () -> Void
  public let onDisconnect: () -> Void

  public init(
    attempt: Int,
    reason: String,
    recovery: HostRecoveryState,
    canWakeHost: Bool,
    isSendingWake: Bool,
    wakeFeedback: String?,
    isDark: Bool,
    isCompactLandscape: Bool,
    onRetryNow: @escaping () -> Void,
    onWake: @escaping () -> Void,
    onDisconnect: @escaping () -> Void
  ) {
    self.attempt = attempt
    self.reason = reason
    self.recovery = recovery
    self.canWakeHost = canWakeHost
    self.isSendingWake = isSendingWake
    self.wakeFeedback = wakeFeedback
    self.isDark = isDark
    self.isCompactLandscape = isCompactLandscape
    self.onRetryNow = onRetryNow
    self.onWake = onWake
    self.onDisconnect = onDisconnect
  }

  public var body: some View {
    VStack(spacing: isCompactLandscape ? 12 : 14) {
      HStack(spacing: 12) {
        ZStack {
          Circle()
            .fill(VeilBottomCardPalette.pillFill(isDark: isDark))
            .frame(width: isCompactLandscape ? 36 : 42, height: isCompactLandscape ? 36 : 42)
          ProgressView()
            .controlSize(.small)
            .tint(isDark ? .white : .primary)
        }

        VStack(alignment: .leading, spacing: 3) {
          Text("连接中断，正在第 \(attempt) 次重连…")
            .font(.system(size: isCompactLandscape ? 15.5 : 17, weight: .semibold))
            .foregroundStyle(isDark ? Color.white : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.88)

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
          } else if !reason.isEmpty {
            Text(reason)
              .font(.system(size: 12.5))
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      if recovery.isActive && !reason.isEmpty {
        Text(reason)
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.leading)
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      if let wakeFeedback, !wakeFeedback.isEmpty {
        Text(wakeFeedback)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.leading)
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      HStack(spacing: 10) {
        Button(action: onDisconnect) {
          Text("断开")
            .font(.system(size: isCompactLandscape ? 14 : 15, weight: .semibold))
            .foregroundStyle(VeilSurface.errorRed)
            .frame(maxWidth: .infinity)
            .frame(height: isCompactLandscape ? 38 : 44)
            .background(VeilSurface.errorRed.opacity(isDark ? 0.22 : 0.12), in: Capsule())
        }
        .buttonStyle(.veilControl)
        .accessibilityIdentifier("reconnectDisconnectButton")

        if canWakeHost {
          Button(action: onWake) {
            HStack(spacing: 5) {
              if isSendingWake {
                ProgressView()
                  .controlSize(.mini)
                  .tint(isDark ? .white : .primary)
              }
              Text("唤醒 Mac")
                .font(.system(size: isCompactLandscape ? 14 : 15, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isDark ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: isCompactLandscape ? 38 : 44)
            .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Capsule())
          }
          .buttonStyle(.veilControl)
          .disabled(isSendingWake)
          .accessibilityIdentifier("reconnectWakeButton")
        }

        Button(action: onRetryNow) {
          Text("立即重试")
            .font(.system(size: isCompactLandscape ? 14 : 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: isCompactLandscape ? 38 : 44)
            .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.veilControl)
        .accessibilityIdentifier("reconnectRetryNowButton")
      }
    }
    .frame(maxWidth: .infinity)
  }
}
