import CoreGraphics
import Foundation
import Observation
import os
import PinnaceProtocol
import SwiftUI
import UIKit

private let externalLog = Logger(subsystem: "com.veil.client", category: "ExternalDisplay")

/// Diagnostics snapshot surfaced in `SessionDiagnosticsSheet` for one-tap external display self-checks.
public struct ExternalDisplayDiagnosticsSnapshot: Equatable, Sendable {
  public let screenCount: Int
  public let connectedSceneRoles: [String]
  public let isSceneDelegateAttached: Bool
  public let isExternalDisplayConnected: Bool
  public let isOutputtingToExternalDisplay: Bool
  public let isSceneAccessoryRegistered: Bool
  public let isSceneAccessoryAvailable: Bool
  public let sceneAccessoryStatusLabel: String
  public let externalResolutionLabel: String
  public let renderTargetLabel: String
  public let lastConfigurationRequestRole: String?
  public let externalWindowFrameLabel: String
  public let isExternalWindowHidden: Bool
  public let isVideoMountedOnExternalHost: Bool
  public let videoViewBoundsLabel: String
  public let displayLayerStatusLabel: String
  public let displayLayerRequiresFlush: Bool
  public let displayLayerErrorLabel: String?
  public let displayLayerReadyForDisplay: Bool
  public let enqueuedFrames: Int
  public let externalSwapchainEnqueuedFrames: Int
  public let liveDecodeFPS: Double
  public let liveDisplayFPS: Double
  public let lastFrameResolutionLabel: String
  public let lastFrameDate: Date?
  public let lastFrameAgeLabel: String
  public let lastRequestedResizeLabel: String

  public init(
    screenCount: Int,
    connectedSceneRoles: [String],
    isSceneDelegateAttached: Bool,
    isExternalDisplayConnected: Bool,
    isOutputtingToExternalDisplay: Bool,
    isSceneAccessoryRegistered: Bool,
    isSceneAccessoryAvailable: Bool,
    sceneAccessoryStatusLabel: String,
    externalResolutionLabel: String,
    renderTargetLabel: String,
    lastConfigurationRequestRole: String?,
    externalWindowFrameLabel: String = "—",
    isExternalWindowHidden: Bool = true,
    isVideoMountedOnExternalHost: Bool = false,
    videoViewBoundsLabel: String = "—",
    displayLayerStatusLabel: String = "—",
    displayLayerRequiresFlush: Bool = false,
    displayLayerErrorLabel: String? = nil,
    displayLayerReadyForDisplay: Bool = false,
    enqueuedFrames: Int = 0,
    externalSwapchainEnqueuedFrames: Int = 0,
    liveDecodeFPS: Double = 0,
    liveDisplayFPS: Double = 0,
    lastFrameResolutionLabel: String = "—",
    lastFrameDate: Date? = nil,
    lastFrameAgeLabel: String = "尚未收到",
    lastRequestedResizeLabel: String = "—"
  ) {
    self.screenCount = screenCount
    self.connectedSceneRoles = connectedSceneRoles
    self.isSceneDelegateAttached = isSceneDelegateAttached
    self.isExternalDisplayConnected = isExternalDisplayConnected
    self.isOutputtingToExternalDisplay = isOutputtingToExternalDisplay
    self.isSceneAccessoryRegistered = isSceneAccessoryRegistered
    self.isSceneAccessoryAvailable = isSceneAccessoryAvailable
    self.sceneAccessoryStatusLabel = sceneAccessoryStatusLabel
    self.externalResolutionLabel = externalResolutionLabel
    self.renderTargetLabel = renderTargetLabel
    self.lastConfigurationRequestRole = lastConfigurationRequestRole
    self.externalWindowFrameLabel = externalWindowFrameLabel
    self.isExternalWindowHidden = isExternalWindowHidden
    self.isVideoMountedOnExternalHost = isVideoMountedOnExternalHost
    self.videoViewBoundsLabel = videoViewBoundsLabel
    self.displayLayerStatusLabel = displayLayerStatusLabel
    self.displayLayerRequiresFlush = displayLayerRequiresFlush
    self.displayLayerErrorLabel = displayLayerErrorLabel
    self.displayLayerReadyForDisplay = displayLayerReadyForDisplay
    self.enqueuedFrames = enqueuedFrames
    self.externalSwapchainEnqueuedFrames = externalSwapchainEnqueuedFrames
    self.liveDecodeFPS = liveDecodeFPS
    self.liveDisplayFPS = liveDisplayFPS
    self.lastFrameResolutionLabel = lastFrameResolutionLabel
    self.lastFrameDate = lastFrameDate
    self.lastFrameAgeLabel = lastFrameAgeLabel
    self.lastRequestedResizeLabel = lastRequestedResizeLabel
  }
}

/// Concise, user-facing live output status surfaced on the trackpad deck.
public struct ExternalDisplayStatusSummary: Equatable, Sendable {
  public enum Severity: Equatable, Sendable {
    case healthy
    case info
    case waiting
    case error
  }

  public let severity: Severity
  public let compactBadgeText: String
  public let detailHintText: String?
  public let needsRefreshAction: Bool

  public init(
    severity: Severity,
    compactBadgeText: String,
    detailHintText: String?,
    needsRefreshAction: Bool
  ) {
    self.severity = severity
    self.compactBadgeText = compactBadgeText
    self.detailHintText = detailHintText
    self.needsRefreshAction = needsRefreshAction
  }

  public static func resolve(
    resolutionLabel: String,
    isVideoMounted: Bool,
    isWindowHidden: Bool,
    videoBounds: CGSize,
    displayLayerStatusLabel: String,
    requiresFlush: Bool,
    externalSwapchainFrames: Int,
    liveDecodeFPS: Double,
    showsWindow: Bool,
    hostName: String?,
    desktopMode: DesktopMode = .singleApp
  ) -> ExternalDisplayStatusSummary {
    let trimmedResolution = resolutionLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    let resPrefix = trimmedResolution.isEmpty ? "" : "\(trimmedResolution) · "
    let desktopPrefix = (desktopMode == .fullDesktop) ? "桌面 · " : ""

    if !isVideoMounted || isWindowHidden || videoBounds.width <= 1 || videoBounds.height <= 1 {
      return ExternalDisplayStatusSummary(
        severity: .error,
        compactBadgeText: "外接屏未就绪，点此刷新",
        detailHintText: "外接显示器画面未挂载，点击上方刷新按钮重新连接",
        needsRefreshAction: true
      )
    }

    if displayLayerStatusLabel == "failed" || requiresFlush {
      return ExternalDisplayStatusSummary(
        severity: .error,
        compactBadgeText: "视频层异常，点此刷新",
        detailHintText: "外接视频渲染层异常，点击上方刷新恢复画面",
        needsRefreshAction: true
      )
    }

    if externalSwapchainFrames == 0 {
      return ExternalDisplayStatusSummary(
        severity: .waiting,
        compactBadgeText: "\(desktopPrefix)\(resPrefix)等待画面…",
        detailHintText: "已连接外接显示器，正在等待 Mac 发送画面…（可点上方刷新）",
        needsRefreshAction: false
      )
    }

    if !showsWindow && desktopMode != .fullDesktop {
      let resolvedHost = hostName?.trimmingCharacters(in: .whitespacesAndNewlines)
      let displayHost = (resolvedHost?.isEmpty == false) ? resolvedHost! : "Mac"
      return ExternalDisplayStatusSummary(
        severity: .info,
        compactBadgeText: trimmedResolution.isEmpty ? "已连接 · 无窗口" : "\(trimmedResolution) · 无窗口",
        detailHintText: "已连接 \(displayHost)，当前未打开窗口 · 点底部 ⊞ 选择应用或按 ⌘Space",
        needsRefreshAction: false
      )
    }

    if liveDecodeFPS >= 1 {
      return ExternalDisplayStatusSummary(
        severity: .healthy,
        compactBadgeText: "\(desktopPrefix)\(resPrefix)\(Int(liveDecodeFPS.rounded())) fps",
        detailHintText: nil,
        needsRefreshAction: false
      )
    }

    return ExternalDisplayStatusSummary(
      severity: .healthy,
      compactBadgeText: "\(desktopPrefix)\(resPrefix)画面就绪",
      detailHintText: nil,
      needsRefreshAction: false
    )
  }
}

/// Computes optimal even physical-pixel `DisplaySize` for an external monitor while capping
/// extreme resolutions cleanly for real-time HEVC/H.264 streaming.
public enum ExternalDisplayResolutionPolicy {
  public static let maxLongEdgePixels: Int = 3840

  public static func targetDisplaySize(
    screenBounds: CGSize,
    screenScale: CGFloat,
    nativeBounds: CGSize,
    currentModeSize: CGSize? = nil
  ) -> DisplaySize {
    let rawWidth: CGFloat
    let rawHeight: CGFloat

    let preferredSize: CGSize? = {
      if let modeSize = currentModeSize, modeSize.width >= 100, modeSize.height >= 100 {
        return modeSize
      }
      if nativeBounds.width >= 100, nativeBounds.height >= 100 {
        return nativeBounds
      }
      return nil
    }()

    if let baseSize = preferredSize {
      let boundsLandscape = screenBounds.width >= screenBounds.height
      let baseLandscape = baseSize.width >= baseSize.height
      if boundsLandscape == baseLandscape || screenBounds.width <= 1 || screenBounds.height <= 1 {
        rawWidth = baseSize.width
        rawHeight = baseSize.height
      } else {
        rawWidth = baseSize.height
        rawHeight = baseSize.width
      }
    } else {
      let effectiveScale = max(1.0, screenScale)
      rawWidth = max(64.0, screenBounds.width * effectiveScale)
      rawHeight = max(64.0, screenBounds.height * effectiveScale)
    }

    let longEdge = max(rawWidth, rawHeight)
    let clampFactor = longEdge > CGFloat(maxLongEdgePixels)
      ? (CGFloat(maxLongEdgePixels) / longEdge)
      : 1.0

    let targetW = max(64, Int((rawWidth * clampFactor).rounded()))
    let targetH = max(64, Int((rawHeight * clampFactor).rounded()))
    return ViewportInputCoordinateMapper.evenPixelSize(DisplaySize(width: targetW, height: targetH))
  }

  /// Returns an aspect-matched virtual surface size inside `matSize` so horizontal and vertical
  /// finger motion produce identical pixel travel speed on the external monitor (1:1 isotropic).
  public static func isotropicTrackpadSurfaceSize(
    matSize: CGSize,
    externalDisplaySize: DisplaySize?
  ) -> CGSize {
    let w = max(64.0, matSize.width)
    let h = max(64.0, matSize.height)
    guard let ext = externalDisplaySize, ext.width > 0, ext.height > 0 else {
      return CGSize(width: w, height: h)
    }
    let aspect = CGFloat(ext.width) / CGFloat(ext.height)
    guard aspect.isFinite, aspect > 0.1, aspect < 10.0 else {
      return CGSize(width: w, height: h)
    }
    let refW = min(w, h * aspect)
    let refH = refW / aspect
    return CGSize(width: max(64.0, refW), height: max(64.0, refH))
  }
}

/// Thread-safe `NotificationCenter` observer token holder compatible with Swift 6 nonisolated `deinit`.
private final class DisplayObserverTokenBag: @unchecked Sendable {
  private let lock = NSLock()
  private var tokens: [NSObjectProtocol] = []

  func replace(_ newTokens: [NSObjectProtocol]) {
    let oldTokens = lock.withLock { () -> [NSObjectProtocol] in
      let old = tokens
      tokens = newTokens
      return old
    }
    for token in oldTokens {
      NotificationCenter.default.removeObserver(token)
    }
  }

  func removeAll() {
    replace([])
  }

  deinit {
    let existing = lock.withLock { () -> [NSObjectProtocol] in
      let old = tokens
      tokens = []
      return old
    }
    for token in existing {
      NotificationCenter.default.removeObserver(token)
    }
  }
}

/// Pure-black external display root controller hosting the reparented `VideoDisplayView`
/// or a minimal standby state when no active session is outputting to the monitor.
public final class ExternalDisplayRootViewController: UIViewController {
  public let videoHostView = UIView()
  public var onBoundsChanged: ((CGSize) -> Void)?

  private let standbyStack = UIStackView()
  private let standbyIcon = UIImageView()
  private let standbyLabel = UILabel()
  private let standbySubtitleLabel = UILabel()
  private let liveHintPillView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
  private let liveHintLabel = UILabel()
  private var lastReportedBoundsSize: CGSize = .zero
  private var isBoundsChangeDispatchPending = false

  public static var defaultStandbySubtitle: String {
    UIDevice.current.userInterfaceIdiom == .pad
      ? "请在 iPad 上选择要连接的 Mac"
      : "请在手机上选择要连接的 Mac"
  }

  public var standbyTitleText: String? {
    standbyLabel.text
  }

  public var standbySubtitleText: String? {
    standbySubtitleLabel.text
  }

  public var liveHintText: String? {
    liveHintPillView.isHidden ? nil : liveHintLabel.text
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    overrideUserInterfaceStyle = .dark
    view.backgroundColor = .black

    standbyIcon.image = UIImage(
      systemName: "display",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .light)
    )
    standbyIcon.tintColor = UIColor(white: 1.0, alpha: 0.36)
    standbyIcon.contentMode = .scaleAspectFit

    standbyLabel.font = .systemFont(ofSize: 24, weight: .semibold)
    standbyLabel.textColor = UIColor(white: 1.0, alpha: 0.86)
    standbyLabel.textAlignment = .center
    standbyLabel.text = "Veil"

    standbySubtitleLabel.font = .systemFont(ofSize: 15, weight: .regular)
    standbySubtitleLabel.textColor = UIColor(white: 1.0, alpha: 0.50)
    standbySubtitleLabel.textAlignment = .center
    standbySubtitleLabel.numberOfLines = 0
    standbySubtitleLabel.text = Self.defaultStandbySubtitle

    standbyStack.translatesAutoresizingMaskIntoConstraints = false
    standbyStack.axis = .vertical
    standbyStack.alignment = .center
    standbyStack.spacing = 12
    standbyStack.addArrangedSubview(standbyIcon)
    standbyStack.addArrangedSubview(standbyLabel)
    standbyStack.addArrangedSubview(standbySubtitleLabel)
    standbyStack.setCustomSpacing(16, after: standbyIcon)
    standbyStack.setCustomSpacing(6, after: standbyLabel)
    view.addSubview(standbyStack)

    videoHostView.frame = view.bounds
    videoHostView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    videoHostView.backgroundColor = .black
    videoHostView.clipsToBounds = true
    videoHostView.isUserInteractionEnabled = false
    videoHostView.isHidden = true
    view.addSubview(videoHostView)

    liveHintPillView.translatesAutoresizingMaskIntoConstraints = false
    liveHintPillView.isUserInteractionEnabled = false
    liveHintPillView.isHidden = true
    liveHintPillView.clipsToBounds = true
    liveHintPillView.layer.cornerRadius = 17
    liveHintPillView.layer.cornerCurve = .continuous
    liveHintPillView.layer.borderWidth = 0.6
    liveHintPillView.layer.borderColor = UIColor(white: 1.0, alpha: 0.16).cgColor

    liveHintLabel.translatesAutoresizingMaskIntoConstraints = false
    liveHintLabel.font = .systemFont(ofSize: 13, weight: .medium)
    liveHintLabel.textColor = UIColor(white: 1.0, alpha: 0.88)
    liveHintLabel.textAlignment = .center
    liveHintLabel.numberOfLines = 1
    liveHintPillView.contentView.addSubview(liveHintLabel)
    view.addSubview(liveHintPillView)

    NSLayoutConstraint.activate([
      standbyStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      standbyStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      standbyStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
      standbyStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),

      liveHintPillView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      liveHintPillView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -32),
      liveHintPillView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
      liveHintPillView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
      liveHintPillView.heightAnchor.constraint(equalToConstant: 34),

      liveHintLabel.leadingAnchor.constraint(equalTo: liveHintPillView.contentView.leadingAnchor, constant: 16),
      liveHintLabel.trailingAnchor.constraint(equalTo: liveHintPillView.contentView.trailingAnchor, constant: -16),
      liveHintLabel.centerYAnchor.constraint(equalTo: liveHintPillView.contentView.centerYAnchor),
    ])
  }

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let targetBounds = view.bounds
    if !videoHostView.frame.equalTo(targetBounds) {
      videoHostView.frame = targetBounds
    }
    let hostBounds = videoHostView.bounds
    for subview in videoHostView.subviews {
      let frameDiffers = abs(subview.frame.minX - hostBounds.minX) > 0.5
        || abs(subview.frame.minY - hostBounds.minY) > 0.5
        || abs(subview.frame.width - hostBounds.width) > 0.5
        || abs(subview.frame.height - hostBounds.height) > 0.5
      if frameDiffers {
        subview.frame = hostBounds
        subview.setNeedsLayout()
      }
    }
    let currentSize = targetBounds.size
    if currentSize.width > 1,
       currentSize.height > 1,
       (abs(currentSize.width - lastReportedBoundsSize.width) > 1
        || abs(currentSize.height - lastReportedBoundsSize.height) > 1)
    {
      lastReportedBoundsSize = currentSize
      externalLog.notice(
        "[external-display] RootVC viewDidLayoutSubviews bounds=\(Int(currentSize.width))x\(Int(currentSize.height)) hostSubviews=\(self.videoHostView.subviews.count) hostHidden=\(self.videoHostView.isHidden)"
      )
      if !isBoundsChangeDispatchPending {
        isBoundsChangeDispatchPending = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          self.isBoundsChangeDispatchPending = false
          let latestSize = self.lastReportedBoundsSize
          guard latestSize.width > 1, latestSize.height > 1 else { return }
          self.onBoundsChanged?(latestSize)
        }
      }
    }
  }

  public func setStandbyMessage(_ text: String?, subtitle: String? = nil, visible: Bool) {
    if let text {
      standbyLabel.text = text
    }
    if let subtitle {
      standbySubtitleLabel.text = subtitle
    } else if text == "Veil" {
      standbySubtitleLabel.text = Self.defaultStandbySubtitle
    }
    standbyStack.isHidden = !visible
    videoHostView.isHidden = visible
    if visible {
      liveHintPillView.isHidden = true
      liveHintLabel.text = nil
    }
  }

  public func setLiveHintMessage(_ text: String?) {
    let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !trimmed.isEmpty && !videoHostView.isHidden {
      if liveHintLabel.text == trimmed && !liveHintPillView.isHidden {
        return
      }
      liveHintLabel.text = trimmed
      liveHintPillView.isHidden = false
    } else {
      if liveHintPillView.isHidden && liveHintLabel.text == nil {
        return
      }
      liveHintPillView.isHidden = true
      liveHintLabel.text = nil
    }
  }
}

/// UIKit `UIWindowSceneDelegate` bound to `.windowExternalDisplayNonInteractive` scenes via `Info.plist`,
/// `AppOrientationDelegate`, and iOS 27+ `UISceneAccessory`.
@MainActor
public final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
  public var window: UIWindow?

  public func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else { return }
    externalLog.notice(
      "[external-display] ExternalDisplaySceneDelegate scene willConnectTo role=\(session.role.rawValue, privacy: .public)"
    )
    guard session.role != .windowApplication else { return }

    windowScene.screen.overscanCompensation = .none

    let rootVC = ExternalDisplayRootViewController()
    let externalWindow = UIWindow(windowScene: windowScene)
    let sceneBounds = ExternalDisplayCoordinator.resolvedSceneBounds(for: windowScene)
    if sceneBounds.width > 1, sceneBounds.height > 1 {
      externalWindow.frame = sceneBounds
    }
    externalWindow.windowLevel = .normal
    externalWindow.isOpaque = true
    externalWindow.alpha = 1.0
    externalWindow.backgroundColor = .black
    externalWindow.overrideUserInterfaceStyle = .dark
    externalWindow.rootViewController = rootVC
    // Never call makeKeyAndVisible() on the non-interactive external display window so keyboard /
    // first-responder focus always remains on the built-in device.
    externalWindow.isHidden = false
    externalWindow.setNeedsLayout()
    externalWindow.layoutIfNeeded()
    rootVC.loadViewIfNeeded()
    if externalWindow.bounds.width > 1, externalWindow.bounds.height > 1 {
      rootVC.view.frame = externalWindow.bounds
    }
    rootVC.view.setNeedsLayout()
    rootVC.view.layoutIfNeeded()
    self.window = externalWindow

    let screen = windowScene.screen
    let modeSize = screen.currentMode?.size ?? .zero
    externalLog.notice(
      "[external-display] Window created role=\(session.role.rawValue, privacy: .public) windowFrame=\(Int(externalWindow.frame.width))x\(Int(externalWindow.frame.height)) screenBounds=\(Int(screen.bounds.width))x\(Int(screen.bounds.height)) scale=\(screen.scale) mode=\(Int(modeSize.width))x\(Int(modeSize.height)) native=\(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height)) hidden=\(externalWindow.isHidden)"
    )

    ExternalDisplayCoordinator.shared.registerExternalScene(
      windowScene,
      window: externalWindow,
      rootViewController: rootVC,
      viaSceneDelegate: true
    )
  }

  public func sceneDidBecomeActive(_ scene: UIScene) {
    guard let windowScene = scene as? UIWindowScene else { return }
    ExternalDisplayCoordinator.shared.refreshExternalSceneMetrics(windowScene)
  }

  public func windowScene(
    _ windowScene: UIWindowScene,
    didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry
  ) {
    ExternalDisplayCoordinator.shared.refreshExternalSceneMetrics(windowScene)
  }

  public func sceneDidDisconnect(_ scene: UIScene) {
    guard let windowScene = scene as? UIWindowScene else { return }
    ExternalDisplayCoordinator.shared.unregisterExternalScene(windowScene)
    window?.isHidden = true
    window?.rootViewController = nil
    window = nil
  }
}

/// Coordinates external display detection, lossless `VideoDisplayView` migration,
/// host display reconfiguration, built-in trackpad surface switching, and disconnect recovery.
@MainActor
@Observable
public final class ExternalDisplayCoordinator {
  public static let shared = ExternalDisplayCoordinator()
  public static let sceneConfigurationName = "ExternalDisplay"

  public static func isExternalDisplayRole(_ role: UISceneSession.Role) -> Bool {
    if role == .windowApplication {
      return false
    }
    if role == .windowExternalDisplayNonInteractive {
      return true
    }
    // Also recognize deprecated UIWindowSceneSessionRoleExternalDisplay and any external-display role variant.
    if role.rawValue == "UIWindowSceneSessionRoleExternalDisplay" {
      return true
    }
    return role.rawValue.localizedCaseInsensitiveContains("ExternalDisplay")
      || role.rawValue.localizedCaseInsensitiveContains("ExternalNonInteractive")
  }

  @available(iOS 27.0, *)
  public static func makeExternalDisplayAccessorySceneConfiguration() -> UISceneConfiguration {
    let configuration = UISceneConfiguration()
    configuration.delegateClass = ExternalDisplaySceneDelegate.self
    return configuration
  }

  public static func resolvedSceneBounds(for windowScene: UIWindowScene) -> CGRect {
    let geometryBounds = windowScene.effectiveGeometry.coordinateSpace.bounds
    if geometryBounds.width > 1, geometryBounds.height > 1 {
      return geometryBounds
    }
    let screenBounds = windowScene.screen.bounds
    if screenBounds.width > 1, screenBounds.height > 1 {
      return screenBounds
    }
    return .zero
  }

  public private(set) var isExternalDisplayConnected: Bool = false
  public private(set) var isOutputtingToExternalDisplay: Bool = false
  public private(set) var userPrefersBuiltInDisplay: Bool = false
  public private(set) var externalDisplayPixelSize: DisplaySize?
  public private(set) var isSceneDelegateAttached: Bool = false
  public private(set) var isSceneAccessoryRegistered: Bool = false
  public private(set) var isSceneAccessoryAvailable: Bool = false
  public private(set) var lastConfigurationRequestRole: String?
  public private(set) var lastConfigurationDelegatedToExternal: Bool = false
  public private(set) var liveStatusRevision: UInt64 = 0
  public private(set) var lastRequestedResizeDisplaySize: DisplaySize?
  public private(set) var remoteShowsWindow: Bool = false
  public private(set) var remoteHostName: String?
  public private(set) var remoteDesktopMode: DesktopMode = .singleApp

  public var shouldOutputToExternalDisplayOnConnect: Bool {
    isExternalDisplayConnected && !userPrefersBuiltInDisplay
  }

  public var preferredInitialExternalDisplaySize: DisplaySize? {
    shouldOutputToExternalDisplayOnConnect ? externalDisplayPixelSize : nil
  }

  public var externalDisplayResolutionLabel: String {
    guard let size = externalDisplayPixelSize else { return "" }
    return "\(size.width) × \(size.height)"
  }

  @ObservationIgnored
  private weak var externalScene: UIWindowScene?
  @ObservationIgnored
  private var externalWindow: UIWindow?
  @ObservationIgnored
  private weak var externalRootVC: ExternalDisplayRootViewController?
  @ObservationIgnored
  private weak var attachedCanvas: SessionCanvasViewController?
  @ObservationIgnored
  private var isSessionActiveAndUnlocked: Bool = false
  @ObservationIgnored
  private var preferredBuiltInVideoScaleMode: VideoScaleMode = .aspectFit
  @ObservationIgnored
  private var currentSessionDisplaySize: DisplaySize?
  @ObservationIgnored
  private var hasLoggedFirstExternalFrame: Bool = false
  @ObservationIgnored
  private var isRefreshingExternalSceneMetrics: Bool = false
  @ObservationIgnored
  private var hasNotifiedFramesInCurrentExternalSwapchain: Bool = false
  @ObservationIgnored
  private var lastAppliedLiveHintText: String?
  private struct HealthSignature: Equatable {
    let isOutputting: Bool
    let isMounted: Bool
    let isWindowHidden: Bool
    let swapchainGeneration: Int
    let statusRawValue: Int
    let requiresFlush: Bool
    let isReadyForDisplay: Bool
    let hasFramesInSwapchain: Bool
  }
  @ObservationIgnored
  private var lastHealthSignature: HealthSignature?
  @ObservationIgnored
  private var delayedScanTask: Task<Void, Never>?
  @ObservationIgnored
  private nonisolated let observerBag = DisplayObserverTokenBag()

  @ObservationIgnored
  public var onRequestExternalDisplaySize: ((DisplaySize) -> Void)?
  @ObservationIgnored
  public var onForceRefreshExternalDisplay: ((DisplaySize) -> Void)?
  @ObservationIgnored
  public var onRestoreBuiltInDisplaySize: (() -> Void)?

  private convenience init() {
    self.init(observeSystemNotifications: true)
  }

  internal init(observeSystemNotifications: Bool) {
    if observeSystemNotifications {
      observeSceneNotifications()
      scanConnectedExternalScenes()
    }
  }

  deinit {
    observerBag.removeAll()
  }

  /// Idempotently activates external display monitoring and scans any already-connected monitor scenes.
  public func startMonitoringIfNeeded() {
    scanConnectedExternalScenes()
  }

  public func recordSceneConfigurationRequest(
    role: UISceneSession.Role,
    delegatedToExternal: Bool
  ) {
    lastConfigurationRequestRole = role.rawValue
    lastConfigurationDelegatedToExternal = delegatedToExternal
    externalLog.notice(
      "[external-display] configurationForConnecting role=\(role.rawValue, privacy: .public) external=\(delegatedToExternal, privacy: .public)"
    )
  }

  public func updateSceneAccessoryRegistrationState(isRegistered: Bool, isAvailable: Bool) {
    guard isSceneAccessoryRegistered != isRegistered || isSceneAccessoryAvailable != isAvailable else {
      return
    }
    isSceneAccessoryRegistered = isRegistered
    isSceneAccessoryAvailable = isAvailable
    liveStatusRevision &+= 1
  }

  public func recordRequestedExternalResize(_ size: DisplaySize) {
    let evenSize = ViewportInputCoordinateMapper.evenPixelSize(size)
    lastRequestedResizeDisplaySize = evenSize
    externalLog.notice(
      "[external-display] resizeDisplay requested \(evenSize.width)x\(evenSize.height)"
    )
    liveStatusRevision &+= 1
  }

  public func updateRemoteSessionContext(
    showsWindow: Bool,
    hostName: String?,
    sessionDisplaySize: DisplaySize? = nil,
    desktopMode: DesktopMode? = nil
  ) {
    var changed = false
    if remoteShowsWindow != showsWindow {
      remoteShowsWindow = showsWindow
      changed = true
    }
    if remoteHostName != hostName {
      remoteHostName = hostName
      changed = true
    }
    if let desktopMode, remoteDesktopMode != desktopMode {
      remoteDesktopMode = desktopMode
      changed = true
    }
    if let sessionDisplaySize {
      let evenSize = ViewportInputCoordinateMapper.evenPixelSize(sessionDisplaySize)
      if currentSessionDisplaySize != evenSize {
        currentSessionDisplaySize = evenSize
        changed = true
      }
    }
    if changed {
      updateExternalRootLiveHint()
      liveStatusRevision &+= 1
    }
  }

  public func liveStatusSummary(
    liveDecodeFPS: Double,
    showsWindow: Bool,
    hostName: String?,
    desktopMode: DesktopMode? = nil
  ) -> ExternalDisplayStatusSummary {
    let videoDiag = attachedCanvas?.videoView.diagnosticsSnapshot()
    let isVideoMounted: Bool = if let rootVC = externalRootVC, let canvas = attachedCanvas {
      canvas.videoView.superview === rootVC.videoHostView && !rootVC.videoHostView.isHidden
    } else {
      false
    }
    let isWindowHidden: Bool = if let externalWindow {
      externalWindow.isHidden
    } else if externalScene != nil {
      true
    } else {
      externalRootVC?.videoHostView.isHidden ?? true
    }
    return ExternalDisplayStatusSummary.resolve(
      resolutionLabel: externalDisplayResolutionLabel,
      isVideoMounted: isVideoMounted,
      isWindowHidden: isWindowHidden,
      videoBounds: videoDiag?.bounds.size ?? .zero,
      displayLayerStatusLabel: videoDiag?.displayLayerStatusLabel ?? "unknown",
      requiresFlush: videoDiag?.rendererRequiresFlush ?? false,
      externalSwapchainFrames: videoDiag?.currentSwapchainEnqueuedFrames ?? 0,
      liveDecodeFPS: liveDecodeFPS,
      showsWindow: showsWindow,
      hostName: hostName,
      desktopMode: desktopMode ?? remoteDesktopMode
    )
  }

  public func diagnosticsSnapshot(
    liveDecodeFPS: Double = 0,
    liveDisplayFPS: Double = 0,
    now: Date = .now
  ) -> ExternalDisplayDiagnosticsSnapshot {
    let screenCount = Self.activeScreenCount()
    var roles: [String] = []
    for scene in UIApplication.shared.connectedScenes {
      guard let windowScene = scene as? UIWindowScene else { continue }
      roles.append(Self.formattedSceneRole(windowScene.session.role))
    }
    roles.sort { lhs, rhs in
      if lhs == "windowApplication" && rhs != "windowApplication" { return true }
      if rhs == "windowApplication" && lhs != "windowApplication" { return false }
      return lhs < rhs
    }

    let accessoryStatus: String
    if #available(iOS 27.0, *) {
      if isSceneAccessoryRegistered {
        accessoryStatus = isSceneAccessoryAvailable ? "已注册 · 检测到外接屏" : "已注册 · 等待接入"
      } else {
        accessoryStatus = "未注册"
      }
    } else {
      accessoryStatus = "系统自动接管 (iOS 26)"
    }

    let renderTarget: String
    if isOutputtingToExternalDisplay {
      renderTarget = "外接显示器全屏"
    } else if isExternalDisplayConnected {
      renderTarget = userPrefersBuiltInDisplay ? "本机屏幕（已切回）" : "本机屏幕（外接屏待命）"
    } else {
      renderTarget = "本机屏幕"
    }

    let videoDiag = attachedCanvas?.videoView.diagnosticsSnapshot()
    let windowFrameLabel: String = if let win = externalWindow {
      "\(Int(win.frame.width.rounded())) × \(Int(win.frame.height.rounded()))"
    } else {
      "—"
    }
    let windowHidden: Bool = if let win = externalWindow {
      win.isHidden
    } else {
      externalRootVC?.videoHostView.isHidden ?? true
    }
    let isVideoMounted: Bool = if let rootVC = externalRootVC, let canvas = attachedCanvas {
      canvas.videoView.superview === rootVC.videoHostView && !rootVC.videoHostView.isHidden
    } else {
      false
    }
    let videoBoundsLabel: String = if let bounds = videoDiag?.bounds, bounds.width > 0 || bounds.height > 0 {
      "\(Int(bounds.width.rounded())) × \(Int(bounds.height.rounded()))"
    } else {
      "—"
    }
    let lastFrameResLabel: String = if let dims = videoDiag?.lastEnqueuedFrameDimensions, dims.width > 0, dims.height > 0 {
      "\(Int(dims.width.rounded())) × \(Int(dims.height.rounded()))"
    } else {
      "—"
    }
    let lastFrameAgeLabel: String = if let lastDate = videoDiag?.lastEnqueuedFrameDate {
      Self.formattedAge(from: lastDate, to: now)
    } else {
      "尚未收到"
    }
    let lastResizeLabel: String = if let req = lastRequestedResizeDisplaySize {
      "\(req.width) × \(req.height)"
    } else {
      "—"
    }

    return ExternalDisplayDiagnosticsSnapshot(
      screenCount: screenCount,
      connectedSceneRoles: roles,
      isSceneDelegateAttached: isSceneDelegateAttached,
      isExternalDisplayConnected: isExternalDisplayConnected,
      isOutputtingToExternalDisplay: isOutputtingToExternalDisplay,
      isSceneAccessoryRegistered: isSceneAccessoryRegistered,
      isSceneAccessoryAvailable: isSceneAccessoryAvailable,
      sceneAccessoryStatusLabel: accessoryStatus,
      externalResolutionLabel: externalDisplayResolutionLabel.isEmpty ? "—" : externalDisplayResolutionLabel,
      renderTargetLabel: renderTarget,
      lastConfigurationRequestRole: lastConfigurationRequestRole,
      externalWindowFrameLabel: windowFrameLabel,
      isExternalWindowHidden: windowHidden,
      isVideoMountedOnExternalHost: isVideoMounted,
      videoViewBoundsLabel: videoBoundsLabel,
      displayLayerStatusLabel: videoDiag?.displayLayerStatusLabel ?? "—",
      displayLayerRequiresFlush: videoDiag?.rendererRequiresFlush ?? false,
      displayLayerErrorLabel: videoDiag?.rendererErrorDescription,
      displayLayerReadyForDisplay: videoDiag?.displayLayerReadyForDisplay ?? false,
      enqueuedFrames: videoDiag?.totalEnqueuedFrames ?? 0,
      externalSwapchainEnqueuedFrames: isOutputtingToExternalDisplay ? (videoDiag?.currentSwapchainEnqueuedFrames ?? 0) : 0,
      liveDecodeFPS: liveDecodeFPS,
      liveDisplayFPS: liveDisplayFPS,
      lastFrameResolutionLabel: lastFrameResLabel,
      lastFrameDate: videoDiag?.lastEnqueuedFrameDate,
      lastFrameAgeLabel: lastFrameAgeLabel,
      lastRequestedResizeLabel: lastResizeLabel
    )
  }

  public func registerExternalScene(
    _ windowScene: UIWindowScene,
    window: UIWindow?,
    rootViewController: ExternalDisplayRootViewController?,
    viaSceneDelegate: Bool = false
  ) {
    guard viaSceneDelegate
      ? (windowScene.session.role != .windowApplication)
      : Self.isExternalDisplayRole(windowScene.session.role)
    else { return }

    windowScene.screen.overscanCompensation = .none

    if viaSceneDelegate {
      isSceneDelegateAttached = true
    }

    if externalScene === windowScene, externalRootVC != nil {
      if let window {
        if let oldWindow = externalWindow, oldWindow !== window {
          oldWindow.isHidden = true
          oldWindow.rootViewController = nil
        }
        externalWindow = window
      }
      if let rootViewController {
        externalRootVC = rootViewController
      }
    } else {
      externalScene = windowScene
      if let window, let rootViewController {
        if let oldWindow = externalWindow, oldWindow !== window {
          oldWindow.isHidden = true
          oldWindow.rootViewController = nil
        }
        externalWindow = window
        externalRootVC = rootViewController
      } else if let existingWindow = windowScene.windows.first,
                let existingRoot = existingWindow.rootViewController as? ExternalDisplayRootViewController
      {
        if let oldWindow = externalWindow, oldWindow !== existingWindow {
          oldWindow.isHidden = true
          oldWindow.rootViewController = nil
        }
        externalWindow = existingWindow
        externalRootVC = existingRoot
      } else {
        if let oldWindow = externalWindow {
          oldWindow.isHidden = true
          oldWindow.rootViewController = nil
        }
        let rootVC = ExternalDisplayRootViewController()
        let createdWindow = UIWindow(windowScene: windowScene)
        let sceneBounds = Self.resolvedSceneBounds(for: windowScene)
        if sceneBounds.width > 1, sceneBounds.height > 1 {
          createdWindow.frame = sceneBounds
        }
        createdWindow.windowLevel = .normal
        createdWindow.isOpaque = true
        createdWindow.alpha = 1.0
        createdWindow.backgroundColor = .black
        createdWindow.overrideUserInterfaceStyle = .dark
        createdWindow.rootViewController = rootVC
        createdWindow.isHidden = false
        createdWindow.setNeedsLayout()
        createdWindow.layoutIfNeeded()
        rootVC.loadViewIfNeeded()
        if createdWindow.bounds.width > 1, createdWindow.bounds.height > 1 {
          rootVC.view.frame = createdWindow.bounds
        }
        rootVC.view.setNeedsLayout()
        rootVC.view.layoutIfNeeded()
        externalWindow = createdWindow
        externalRootVC = rootVC
      }
    }

    externalRootVC?.onBoundsChanged = { [weak self, weak windowScene] _ in
      guard let self, let windowScene else { return }
      self.refreshExternalSceneMetrics(windowScene)
    }

    externalDisplayPixelSize = computeTargetDisplaySize(for: windowScene)
    isExternalDisplayConnected = true
    userPrefersBuiltInDisplay = false

    externalLog.notice(
      "[external-display] Connected external scene size=\(self.externalDisplayResolutionLabel, privacy: .public) windowFrame=\(Int(self.externalWindow?.frame.width ?? 0))x\(Int(self.externalWindow?.frame.height ?? 0)) delegateAttached=\(self.isSceneDelegateAttached, privacy: .public)"
    )
    evaluateRoutingIfNeeded()
    liveStatusRevision &+= 1
  }

  public func refreshExternalSceneMetrics(_ windowScene: UIWindowScene) {
    guard !isRefreshingExternalSceneMetrics else { return }
    guard externalScene === windowScene || Self.isExternalDisplayRole(windowScene.session.role) else { return }
    isRefreshingExternalSceneMetrics = true
    defer { isRefreshingExternalSceneMetrics = false }

    if externalScene !== windowScene {
      let existingWindow = windowScene.windows.first
      let existingRoot = existingWindow?.rootViewController as? ExternalDisplayRootViewController
      registerExternalScene(
        windowScene,
        window: existingWindow,
        rootViewController: existingRoot,
        viaSceneDelegate: existingWindow?.windowScene?.delegate is ExternalDisplaySceneDelegate
      )
      return
    }

    var didChange = false
    let sceneBounds = Self.resolvedSceneBounds(for: windowScene)
    if let externalWindow {
      if sceneBounds.width > 1, sceneBounds.height > 1, !Self.rectsApproximatelyEqual(externalWindow.frame, sceneBounds) {
        externalLog.notice(
          "[external-display] Updating externalWindow frame -> \(Int(sceneBounds.width))x\(Int(sceneBounds.height))"
        )
        externalWindow.frame = sceneBounds
        externalWindow.setNeedsLayout()
        externalWindow.layoutIfNeeded()
        didChange = true
      }
      if externalWindow.isHidden {
        externalWindow.isHidden = false
        didChange = true
      }
      if abs(externalWindow.alpha - 1.0) > 0.01 {
        externalWindow.alpha = 1.0
        didChange = true
      }
      if let rootView = externalWindow.rootViewController?.view,
         externalWindow.bounds.width > 1,
         externalWindow.bounds.height > 1,
         !Self.rectsApproximatelyEqual(rootView.frame, externalWindow.bounds)
      {
        rootView.frame = externalWindow.bounds
        rootView.setNeedsLayout()
        rootView.layoutIfNeeded()
        didChange = true
      }
    }
    if let rootVC = externalRootVC {
      if isOutputtingToExternalDisplay, let canvas = attachedCanvas {
        let detached = canvas.videoView.superview !== rootVC.videoHostView
        let frameMismatch = !Self.rectsApproximatelyEqual(canvas.videoView.frame, rootVC.videoHostView.bounds)
        let needsKeyframeRecovery = !canvas.videoView.hasRenderedFrameInCurrentSwapchain
        if detached {
          externalLog.error("[external-display] Detected detached videoView during metrics refresh; healing mount")
        }
        if detached || frameMismatch || needsKeyframeRecovery {
          rootVC.view.setNeedsLayout()
          rootVC.view.layoutIfNeeded()
          canvas.syncExternalVideoHostLayout(in: rootVC.videoHostView, requestKeyframeIfNoFrames: true)
          didChange = true
        }
      }
    }
    let sizeChanged = handleExternalScreenModeDidChange()
    if didChange || sizeChanged {
      liveStatusRevision &+= 1
    }
  }

  private static func rectsApproximatelyEqual(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 0.5) -> Bool {
    abs(lhs.minX - rhs.minX) <= tolerance
      && abs(lhs.minY - rhs.minY) <= tolerance
      && abs(lhs.width - rhs.width) <= tolerance
      && abs(lhs.height - rhs.height) <= tolerance
  }

  public func unregisterExternalScene(_ windowScene: UIWindowScene) {
    unregisterExternalSceneIfMatched(windowScene)
  }

  private func unregisterExternalSceneIfMatched(_ windowScene: UIWindowScene?) {
    if let windowScene, let existing = externalScene, existing !== windowScene {
      return
    }

    externalLog.notice("[external-display] Disconnecting external scene")
    reclaimVideoToBuiltInDisplay(shouldRequestBuiltInResize: true)

    externalRootVC?.onBoundsChanged = nil
    externalWindow?.isHidden = true
    externalWindow?.rootViewController = nil
    externalWindow = nil
    externalRootVC = nil
    externalScene = nil

    isExternalDisplayConnected = false
    isOutputtingToExternalDisplay = false
    userPrefersBuiltInDisplay = false
    externalDisplayPixelSize = nil
    isSceneDelegateAttached = false
    hasNotifiedFramesInCurrentExternalSwapchain = false
    lastHealthSignature = nil
    lastAppliedLiveHintText = nil
  }

  public func bindSession(
    canvas: SessionCanvasViewController,
    isStreamingAndUnlocked: Bool,
    builtInScaleMode: VideoScaleMode
  ) {
    if let previousCanvas = attachedCanvas, previousCanvas !== canvas {
      previousCanvas.videoView.onSwapchainFrameEnqueued = nil
      previousCanvas.videoView.onDisplayLayerHealthChanged = nil
      if isOutputtingToExternalDisplay || previousCanvas.isVideoRoutedToExternalDisplay {
        previousCanvas.restoreVideoViewFromExternalHost(videoScaleMode: preferredBuiltInVideoScaleMode)
        isOutputtingToExternalDisplay = false
        hasLoggedFirstExternalFrame = false
        hasNotifiedFramesInCurrentExternalSwapchain = false
        lastHealthSignature = nil
        lastAppliedLiveHintText = nil
      }
    }
    attachedCanvas = canvas
    isSessionActiveAndUnlocked = isStreamingAndUnlocked
    preferredBuiltInVideoScaleMode = builtInScaleMode
    wireCanvasDiagnosticsCallbacks(canvas)
    scanConnectedExternalScenes()
    if !isStreamingAndUnlocked && (isOutputtingToExternalDisplay || canvas.isVideoRoutedToExternalDisplay) {
      reclaimVideoToBuiltInDisplay(shouldRequestBuiltInResize: false)
      liveStatusRevision &+= 1
      return
    }
    evaluateRoutingIfNeeded()
    liveStatusRevision &+= 1
  }

  public func updateSessionState(
    isStreamingAndUnlocked: Bool,
    builtInScaleMode: VideoScaleMode
  ) {
    let changed = (isSessionActiveAndUnlocked != isStreamingAndUnlocked || preferredBuiltInVideoScaleMode != builtInScaleMode)
    isSessionActiveAndUnlocked = isStreamingAndUnlocked
    preferredBuiltInVideoScaleMode = builtInScaleMode
    if !isStreamingAndUnlocked && (isOutputtingToExternalDisplay || attachedCanvas?.isVideoRoutedToExternalDisplay == true) {
      reclaimVideoToBuiltInDisplay(shouldRequestBuiltInResize: false)
      if changed {
        liveStatusRevision &+= 1
      }
      return
    }
    evaluateRoutingIfNeeded()
    if changed {
      liveStatusRevision &+= 1
    }
  }

  public func detachSession(canvas: SessionCanvasViewController?) {
    if let canvas, let attachedCanvas, canvas !== attachedCanvas {
      if canvas.isVideoRoutedToExternalDisplay {
        canvas.restoreVideoViewFromExternalHost(videoScaleMode: preferredBuiltInVideoScaleMode)
      }
      return
    }
    attachedCanvas?.videoView.onSwapchainFrameEnqueued = nil
    attachedCanvas?.videoView.onDisplayLayerHealthChanged = nil
    reclaimVideoToBuiltInDisplay(shouldRequestBuiltInResize: false)
    attachedCanvas = nil
    isSessionActiveAndUnlocked = false
    userPrefersBuiltInDisplay = false
    hasLoggedFirstExternalFrame = false
    hasNotifiedFramesInCurrentExternalSwapchain = false
    lastHealthSignature = nil
    lastAppliedLiveHintText = nil
    lastRequestedResizeDisplaySize = nil
    currentSessionDisplaySize = nil
    remoteShowsWindow = false
    remoteHostName = nil
    remoteDesktopMode = .singleApp
    onRequestExternalDisplaySize = nil
    onForceRefreshExternalDisplay = nil
    onRestoreBuiltInDisplaySize = nil
    applyStandbyState()
    liveStatusRevision &+= 1
  }

  public func switchToBuiltInDisplay() {
    guard isExternalDisplayConnected else { return }
    userPrefersBuiltInDisplay = true
    reclaimVideoToBuiltInDisplay(shouldRequestBuiltInResize: true)
    applyStandbyState()
    liveStatusRevision &+= 1
  }

  public func resumeExternalDisplayOutput() {
    guard isExternalDisplayConnected else { return }
    userPrefersBuiltInDisplay = false
    evaluateRoutingIfNeeded()
    liveStatusRevision &+= 1
  }

  /// Re-mounts the external video view, rebuilds its `AVSampleBufferDisplayLayer` swapchain,
  /// flushes the decoder, requests a fresh keyframe, and re-sends `resizeDisplay`.
  public func refreshExternalDisplayOutput() {
    externalLog.notice("[external-display] Manual refresh requested")
    scanConnectedExternalScenes()
    if let externalScene {
      refreshExternalSceneMetrics(externalScene)
    }
    if isExternalDisplayConnected,
       isSessionActiveAndUnlocked,
       !userPrefersBuiltInDisplay,
       attachedCanvas != nil,
       externalRootVC != nil
    {
      routeVideoToExternalDisplay(forceResizeRequest: true)
    }
    liveStatusRevision &+= 1
  }

  internal func simulateExternalDisplayConnectedForTesting(
    rootVC: ExternalDisplayRootViewController,
    pixelSize: DisplaySize,
    viaSceneDelegate: Bool = true
  ) {
    externalRootVC = rootVC
    externalDisplayPixelSize = ViewportInputCoordinateMapper.evenPixelSize(pixelSize)
    isExternalDisplayConnected = true
    userPrefersBuiltInDisplay = false
    isSceneDelegateAttached = viaSceneDelegate
    evaluateRoutingIfNeeded()
    liveStatusRevision &+= 1
  }

  internal func simulateExternalDisplayDisconnectedForTesting() {
    unregisterExternalSceneIfMatched(nil)
    liveStatusRevision &+= 1
  }

  private func scanConnectedExternalScenes() {
    var candidateScenes: [UIWindowScene] = []
    for scene in UIApplication.shared.connectedScenes {
      if let windowScene = scene as? UIWindowScene {
        candidateScenes.append(windowScene)
      }
    }
    for session in UIApplication.shared.openSessions {
      if let windowScene = session.scene as? UIWindowScene,
         !candidateScenes.contains(where: { $0 === windowScene })
      {
        candidateScenes.append(windowScene)
      }
    }

    if let matchedScene = candidateScenes.first(where: {
      $0 === externalScene || Self.isExternalDisplayRole($0.session.role)
    }) {
      if externalScene !== matchedScene {
        let existingWindow = matchedScene.windows.first
        let existingRoot = existingWindow?.rootViewController as? ExternalDisplayRootViewController
        registerExternalScene(
          matchedScene,
          window: existingWindow,
          rootViewController: existingRoot,
          viaSceneDelegate: matchedScene.delegate is ExternalDisplaySceneDelegate
        )
      } else {
        refreshExternalSceneMetrics(matchedScene)
      }
      return
    }

    if let staleScene = externalScene {
      unregisterExternalScene(staleScene)
    }
  }

  private func scheduleDelayedExternalSceneScan() {
    delayedScanTask?.cancel()
    delayedScanTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, let self else { return }
      self.scanConnectedExternalScenes()
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      self.scanConnectedExternalScenes()
    }
  }

  private func observeSceneNotifications() {
    let center = NotificationCenter.default
    let willConnect = center.addObserver(
      forName: UIScene.willConnectNotification,
      object: nil,
      queue: .main
    ) { [weak self] note in
      guard let windowScene = note.object as? UIWindowScene else { return }
      MainActor.assumeIsolated {
        guard Self.isExternalDisplayRole(windowScene.session.role) else { return }
        guard let self, self.externalScene !== windowScene else { return }
        let existingWindow = windowScene.windows.first
        let existingRoot = existingWindow?.rootViewController as? ExternalDisplayRootViewController
        self.registerExternalScene(
          windowScene,
          window: existingWindow,
          rootViewController: existingRoot,
          viaSceneDelegate: windowScene.delegate is ExternalDisplaySceneDelegate
        )
      }
    }

    let didActivate = center.addObserver(
      forName: UIScene.didActivateNotification,
      object: nil,
      queue: .main
    ) { [weak self] note in
      guard let windowScene = note.object as? UIWindowScene else { return }
      MainActor.assumeIsolated {
        guard self?.externalScene === windowScene || Self.isExternalDisplayRole(windowScene.session.role) else {
          return
        }
        self?.refreshExternalSceneMetrics(windowScene)
      }
    }

    let didDisconnect = center.addObserver(
      forName: UIScene.didDisconnectNotification,
      object: nil,
      queue: .main
    ) { [weak self] note in
      guard let windowScene = note.object as? UIWindowScene else { return }
      MainActor.assumeIsolated {
        guard self?.externalScene === windowScene || Self.isExternalDisplayRole(windowScene.session.role) else {
          return
        }
        self?.unregisterExternalScene(windowScene)
      }
    }

    let willEnterForeground = center.addObserver(
      forName: UIScene.willEnterForegroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.scanConnectedExternalScenes()
      }
    }

    let appDidBecomeActive = center.addObserver(
      forName: UIApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.scanConnectedExternalScenes()
      }
    }

    let modeChanged = center.addObserver(
      forName: UIScreen.modeDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] note in
      let screen = note.object as? UIScreen
      MainActor.assumeIsolated {
        guard let self, let externalScreen = self.externalScene?.screen else { return }
        if screen == nil || screen === externalScreen {
          self.handleExternalScreenModeDidChange()
        }
      }
    }

    let screenDidConnect = center.addObserver(
      forName: Notification.Name("UIScreenDidConnectNotification"),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.scanConnectedExternalScenes()
        self?.scheduleDelayedExternalSceneScan()
      }
    }

    let screenDidDisconnect = center.addObserver(
      forName: Notification.Name("UIScreenDidDisconnectNotification"),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.scanConnectedExternalScenes()
        self?.scheduleDelayedExternalSceneScan()
      }
    }

    observerBag.replace([
      willConnect,
      didActivate,
      didDisconnect,
      willEnterForeground,
      appDidBecomeActive,
      modeChanged,
      screenDidConnect,
      screenDidDisconnect,
    ])
  }

  @discardableResult
  private func handleExternalScreenModeDidChange() -> Bool {
    guard let scene = externalScene else { return false }
    let nextSize = computeTargetDisplaySize(for: scene)
    let previousSize = externalDisplayPixelSize
    let didSizeChange = (previousSize != nextSize)
    externalDisplayPixelSize = nextSize
    attachedCanvas?.updateExternalDisplayPixelSize(nextSize)
    guard isOutputtingToExternalDisplay else { return didSizeChange }
    if let previousSize,
       !ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: previousSize, to: nextSize)
    {
      return didSizeChange
    }
    onRequestExternalDisplaySize?(nextSize)
    return true
  }

  private func evaluateRoutingIfNeeded() {
    if isExternalDisplayConnected,
       isSessionActiveAndUnlocked,
       !userPrefersBuiltInDisplay,
       let canvas = attachedCanvas,
       let rootVC = externalRootVC
    {
      let properlyMounted = (canvas.videoView.superview === rootVC.videoHostView) && !rootVC.videoHostView.isHidden
      if !isOutputtingToExternalDisplay || !properlyMounted {
        if isOutputtingToExternalDisplay && !properlyMounted {
          externalLog.error("[external-display] Detected unmounted videoView while outputting; re-routing")
        }
        routeVideoToExternalDisplay()
      }
    } else if !isOutputtingToExternalDisplay {
      applyStandbyState()
    }
  }

  private func wireCanvasDiagnosticsCallbacks(_ canvas: SessionCanvasViewController) {
    canvas.videoView.onSwapchainFrameEnqueued = { [weak self] dims, swapchainCount in
      self?.handleSwapchainFrameEnqueued(dims: dims, swapchainCount: swapchainCount)
    }
    canvas.videoView.onDisplayLayerHealthChanged = { [weak self] in
      self?.handleDisplayLayerHealthChanged()
    }
  }

  internal func handleSwapchainFrameEnqueued(dims: CGSize, swapchainCount: Int) {
    guard isOutputtingToExternalDisplay else { return }
    if !hasLoggedFirstExternalFrame {
      hasLoggedFirstExternalFrame = true
      externalLog.notice(
        "[external-display] First external frame enqueued dims=\(Int(dims.width))x\(Int(dims.height)) swapchainCount=\(swapchainCount)"
      )
    }
    guard !hasNotifiedFramesInCurrentExternalSwapchain || swapchainCount <= 1 else {
      return
    }
    hasNotifiedFramesInCurrentExternalSwapchain = true
    updateExternalRootLiveHint(knownSwapchainFrames: max(1, swapchainCount))
    liveStatusRevision &+= 1
  }

  private func handleDisplayLayerHealthChanged() {
    let diag = attachedCanvas?.videoView.diagnosticsSnapshot()
    if (diag?.currentSwapchainEnqueuedFrames ?? 0) == 0 {
      hasNotifiedFramesInCurrentExternalSwapchain = false
    }
    let isMounted: Bool = if let rootVC = externalRootVC, let canvas = attachedCanvas {
      canvas.videoView.superview === rootVC.videoHostView && !rootVC.videoHostView.isHidden
    } else {
      false
    }
    let isWindowHidden: Bool = if let externalWindow {
      externalWindow.isHidden
    } else if externalScene != nil {
      true
    } else {
      externalRootVC?.videoHostView.isHidden ?? true
    }
    let sig = HealthSignature(
      isOutputting: isOutputtingToExternalDisplay,
      isMounted: isMounted,
      isWindowHidden: isWindowHidden,
      swapchainGeneration: diag?.swapchainGeneration ?? -1,
      statusRawValue: diag?.rendererStatusRawValue ?? -1,
      requiresFlush: diag?.rendererRequiresFlush ?? false,
      isReadyForDisplay: diag?.displayLayerReadyForDisplay ?? false,
      hasFramesInSwapchain: (diag?.currentSwapchainEnqueuedFrames ?? 0) > 0
    )
    guard sig != lastHealthSignature else { return }
    lastHealthSignature = sig
    if isOutputtingToExternalDisplay, let diag {
      externalLog.notice(
        "[external-display] Layer health gen=\(diag.swapchainGeneration) status=\(diag.displayLayerStatusLabel, privacy: .public) requiresFlush=\(diag.rendererRequiresFlush) ready=\(diag.displayLayerReadyForDisplay) bounds=\(Int(diag.bounds.width))x\(Int(diag.bounds.height)) attached=\(diag.isAttachedToWindow)"
      )
    }
    liveStatusRevision &+= 1
  }

  private func updateExternalRootLiveHint(knownSwapchainFrames: Int? = nil) {
    guard isOutputtingToExternalDisplay, let rootVC = externalRootVC else {
      lastAppliedLiveHintText = nil
      externalRootVC?.setLiveHintMessage(nil)
      return
    }
    let swapchainFrames = knownSwapchainFrames
      ?? attachedCanvas?.videoView.diagnosticsSnapshot().currentSwapchainEnqueuedFrames
      ?? 0
    let targetHint: String?
    if swapchainFrames == 0 {
      let res = externalDisplayResolutionLabel.isEmpty ? "外接显示器" : externalDisplayResolutionLabel
      targetHint = "正在等待 Mac 画面 · \(res)"
    } else if !remoteShowsWindow && remoteDesktopMode != .fullDesktop {
      let resolvedHost = remoteHostName?.trimmingCharacters(in: .whitespacesAndNewlines)
      let hostLabel = (resolvedHost?.isEmpty == false) ? resolvedHost! : "Mac"
      targetHint = "已连接 \(hostLabel) · 请在设备底部选择应用或打开窗口"
    } else {
      targetHint = nil
    }
    guard targetHint != lastAppliedLiveHintText else { return }
    lastAppliedLiveHintText = targetHint
    rootVC.setLiveHintMessage(targetHint)
  }

  private func applyStandbyState() {
    let deviceLabel = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "手机"
    if userPrefersBuiltInDisplay {
      externalRootVC?.setStandbyMessage(
        "已切回本机屏幕",
        subtitle: "可在\(deviceLabel)顶部重新投屏至外接显示器",
        visible: true
      )
    } else if attachedCanvas != nil && !isSessionActiveAndUnlocked {
      externalRootVC?.setStandbyMessage(
        "Veil",
        subtitle: "正在连接 Mac，请在\(deviceLabel)上完成连接或解锁",
        visible: true
      )
    } else {
      externalRootVC?.setStandbyMessage(
        "Veil",
        subtitle: "请在\(deviceLabel)上选择要连接的 Mac",
        visible: true
      )
    }
  }

  private func routeVideoToExternalDisplay(forceResizeRequest: Bool = false) {
    guard let canvas = attachedCanvas,
          let rootVC = externalRootVC
    else { return }

    let targetSize: DisplaySize
    if let scene = externalScene {
      targetSize = computeTargetDisplaySize(for: scene)
    } else if let simulatedSize = externalDisplayPixelSize {
      targetSize = ViewportInputCoordinateMapper.evenPixelSize(simulatedSize)
    } else {
      return
    }
    externalDisplayPixelSize = targetSize

    canvas.loadViewIfNeeded()
    rootVC.loadViewIfNeeded()
    if let externalWindow {
      let sceneBounds = externalScene.map(Self.resolvedSceneBounds(for:)) ?? .zero
      if sceneBounds.width > 1, sceneBounds.height > 1, externalWindow.frame != sceneBounds {
        externalWindow.frame = sceneBounds
      }
      externalWindow.isHidden = false
      externalWindow.alpha = 1.0
      externalWindow.setNeedsLayout()
      externalWindow.layoutIfNeeded()
      if externalWindow.bounds.width > 1,
         externalWindow.bounds.height > 1,
         rootVC.view.frame != externalWindow.bounds
      {
        rootVC.view.frame = externalWindow.bounds
      }
    }
    rootVC.view.setNeedsLayout()
    rootVC.view.layoutIfNeeded()
    rootVC.setStandbyMessage(nil, subtitle: nil, visible: false)

    let alreadyMatchesTarget: Bool = {
      guard let current = currentSessionDisplaySize else { return false }
      return !ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: current, to: targetSize)
    }()

    hasLoggedFirstExternalFrame = false
    hasNotifiedFramesInCurrentExternalSwapchain = false
    lastHealthSignature = nil
    lastAppliedLiveHintText = nil
    canvas.attachVideoViewToExternalHost(
      rootVC.videoHostView,
      externalDisplayPixelSize: targetSize,
      updateActiveSwapchainSize: alreadyMatchesTarget,
      requestKeyframe: true
    )
    isOutputtingToExternalDisplay = true
    updateExternalRootLiveHint(knownSwapchainFrames: 0)

    let videoDiag = canvas.videoView.diagnosticsSnapshot()
    let winFrame = externalWindow?.frame ?? .zero
    externalLog.notice(
      "[external-display] Routed session video target=\(targetSize.width)x\(targetSize.height) winFrame=\(Int(winFrame.width))x\(Int(winFrame.height)) winHidden=\(self.externalWindow?.isHidden ?? true) hostBounds=\(Int(rootVC.videoHostView.bounds.width))x\(Int(rootVC.videoHostView.bounds.height)) videoBounds=\(Int(videoDiag.bounds.width))x\(Int(videoDiag.bounds.height)) layerStatus=\(videoDiag.displayLayerStatusLabel, privacy: .public) requiresFlush=\(videoDiag.rendererRequiresFlush) force=\(forceResizeRequest)"
    )
    liveStatusRevision &+= 1
    if forceResizeRequest {
      if let onForceRefreshExternalDisplay {
        onForceRefreshExternalDisplay(targetSize)
      } else {
        onRequestExternalDisplaySize?(targetSize)
      }
    } else {
      onRequestExternalDisplaySize?(targetSize)
    }
  }

  private static func formattedAge(from date: Date, to now: Date) -> String {
    let delta = max(0, now.timeIntervalSince(date))
    if delta < 1.5 {
      return "刚刚"
    }
    if delta < 60 {
      return "\(Int(delta.rounded())) 秒前"
    }
    let minutes = Int((delta / 60.0).rounded())
    return "\(minutes) 分钟前"
  }

  private func reclaimVideoToBuiltInDisplay(shouldRequestBuiltInResize: Bool) {
    let wasOutputting = isOutputtingToExternalDisplay
    isOutputtingToExternalDisplay = false
    hasLoggedFirstExternalFrame = false
    hasNotifiedFramesInCurrentExternalSwapchain = false
    lastHealthSignature = nil
    lastAppliedLiveHintText = nil

    if let canvas = attachedCanvas {
      canvas.restoreVideoViewFromExternalHost(videoScaleMode: preferredBuiltInVideoScaleMode)
    }
    applyStandbyState()

    if wasOutputting && shouldRequestBuiltInResize {
      externalLog.notice("[external-display] Restoring session video to built-in screen")
      onRestoreBuiltInDisplaySize?()
    }
    liveStatusRevision &+= 1
  }

  private func computeTargetDisplaySize(for windowScene: UIWindowScene) -> DisplaySize {
    let screen = windowScene.screen
    let coordinateBounds = Self.resolvedSceneBounds(for: windowScene).size
    return ExternalDisplayResolutionPolicy.targetDisplaySize(
      screenBounds: coordinateBounds,
      screenScale: screen.scale,
      nativeBounds: screen.nativeBounds.size,
      currentModeSize: screen.currentMode?.size
    )
  }

  private static func activeScreenCount() -> Int {
    let screensSelector = NSSelectorFromString("screens")
    if UIScreen.responds(to: screensSelector),
       let unmanaged = UIScreen.perform(screensSelector),
       let screens = unmanaged.takeUnretainedValue() as? [UIScreen]
    {
      return max(1, screens.count)
    }
    let sceneScreens = Set(
      UIApplication.shared.connectedScenes
        .compactMap { ($0 as? UIWindowScene)?.screen }
        .map(ObjectIdentifier.init)
    )
    return max(1, sceneScreens.count)
  }

  private static func formattedSceneRole(_ role: UISceneSession.Role) -> String {
    switch role {
    case .windowApplication:
      return "windowApplication"
    case .windowExternalDisplayNonInteractive:
      return "windowExternalDisplayNonInteractive"
    default:
      if role.rawValue == "UIWindowSceneSessionRoleExternalDisplay" {
        return "windowExternalDisplay"
      }
      return role.rawValue
    }
  }
}

/// Hosts an explicit `UISceneAccessory.externalNonInteractive` registration on iOS 27+ so the system
/// connects `ExternalDisplaySceneDelegate` instead of falling back to built-in screen mirroring.
@MainActor
public final class ExternalDisplaySceneAccessoryHostViewController: UIViewController {
  private let coordinator: ExternalDisplayCoordinator
  private var accessoryRegistrationStorage: AnyObject?

  public private(set) var isSceneAccessoryRegistered: Bool = false
  public private(set) var isSceneAccessoryAvailable: Bool = false

  public init(coordinator: ExternalDisplayCoordinator = .shared) {
    self.coordinator = coordinator
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    view.isOpaque = false
    view.isUserInteractionEnabled = false
    registerExternalDisplayAccessoryIfNeeded()
  }

  public override func didMove(toParent parent: UIViewController?) {
    super.didMove(toParent: parent)
    if parent != nil {
      registerExternalDisplayAccessoryIfNeeded()
    }
  }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    registerExternalDisplayAccessoryIfNeeded()
  }

  public override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    syncAccessoryAvailability()
  }

  public override func updateProperties() {
    super.updateProperties()
    syncAccessoryAvailability()
  }

  public func registerExternalDisplayAccessoryIfNeeded() {
    #if compiler(>=6.4)
    guard #available(iOS 27.0, *) else { return }
    if let existing = accessoryRegistrationStorage as? UISceneAccessoryRegistration {
      existing.isEnabled = true
      syncAccessoryAvailability()
      return
    }
    let configuration = ExternalDisplayCoordinator.makeExternalDisplayAccessorySceneConfiguration()
    let accessory = UISceneAccessory.externalNonInteractive(sceneConfiguration: configuration)
    let registration = registerSceneAccessory(accessory)
    registration.isEnabled = true
    accessoryRegistrationStorage = registration
    isSceneAccessoryRegistered = true
    isSceneAccessoryAvailable = registration.isAvailable
    coordinator.updateSceneAccessoryRegistrationState(
      isRegistered: true,
      isAvailable: registration.isAvailable
    )
    externalLog.notice(
      "[external-display] Registered iOS 27 UISceneAccessory externalNonInteractive available=\(registration.isAvailable, privacy: .public)"
    )
    if registration.isAvailable {
      coordinator.startMonitoringIfNeeded()
    }
    #endif
  }

  public func syncAccessoryAvailability() {
    #if compiler(>=6.4)
    guard #available(iOS 27.0, *),
          let registration = accessoryRegistrationStorage as? UISceneAccessoryRegistration
    else { return }
    let available = registration.isAvailable
    if isSceneAccessoryAvailable != available || !isSceneAccessoryRegistered {
      isSceneAccessoryRegistered = true
      isSceneAccessoryAvailable = available
      coordinator.updateSceneAccessoryRegistrationState(
        isRegistered: true,
        isAvailable: available
      )
      if available {
        coordinator.startMonitoringIfNeeded()
      }
    }
    #endif
  }

  public func unregisterExternalDisplayAccessory() {
    #if compiler(>=6.4)
    guard #available(iOS 27.0, *) else { return }
    if let registration = accessoryRegistrationStorage as? UISceneAccessoryRegistration {
      unregisterSceneAccessory(registration)
    }
    #endif
    accessoryRegistrationStorage = nil
    isSceneAccessoryRegistered = false
    isSceneAccessoryAvailable = false
    coordinator.updateSceneAccessoryRegistrationState(
      isRegistered: false,
      isAvailable: false
    )
  }
}

/// Invisible SwiftUI bridge mounted at the root `WindowGroup` so the iOS 27 `UISceneAccessory`
/// registration stays active across host browsing, connecting, sessions, and modal sheets.
public struct ExternalDisplaySceneAccessoryBridge: UIViewControllerRepresentable {
  private let coordinator: ExternalDisplayCoordinator

  public init(coordinator: ExternalDisplayCoordinator = .shared) {
    self.coordinator = coordinator
  }

  public func makeUIViewController(context: Context) -> ExternalDisplaySceneAccessoryHostViewController {
    ExternalDisplaySceneAccessoryHostViewController(coordinator: coordinator)
  }

  public func updateUIViewController(
    _ uiViewController: ExternalDisplaySceneAccessoryHostViewController,
    context: Context
  ) {
    uiViewController.registerExternalDisplayAccessoryIfNeeded()
  }

  public static func dismantleUIViewController(
    _ uiViewController: ExternalDisplaySceneAccessoryHostViewController,
    coordinator: ()
  ) {
    uiViewController.unregisterExternalDisplayAccessory()
  }
}
