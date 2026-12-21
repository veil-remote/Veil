import os
import PinnaceProtocol
import SwiftUI
import UIKit

/// Pure state machine governing automatic `.large` App Library presentation once per user connection:
/// - Triggers right when `firstSample` is rendered and any initial transition/reconfiguration mask clears.
/// - Fires **at most once** per user `connectionEpoch` (never re-fires on `sessionReady` auto-reconnects or rotation `resizeDisplay`).
/// - Resets only when the user disconnects and initiates a new `connectionEpoch`.
/// - Enforces a `3s` cooldown after any manual drawer dismissal.
public struct AutoOpenDrawerGate: Equatable, Sendable {
  public static let manualDismissCooldown: Duration = .seconds(3)

  public private(set) var trackedConnectionEpoch: UInt64 = 0
  public private(set) var hasAutoOpenedInCurrentConnection: Bool = false
  public private(set) var manualDismissCooldownUntil: ContinuousClock.Instant? = nil

  public init() {}

  public mutating func syncConnectionEpoch(_ epoch: UInt64) {
    guard epoch != trackedConnectionEpoch else { return }
    trackedConnectionEpoch = epoch
    hasAutoOpenedInCurrentConnection = false
  }

  public mutating func recordManualDismiss(now: ContinuousClock.Instant = .now) {
    manualDismissCooldownUntil = now + Self.manualDismissCooldown
  }

  public mutating func evaluateShouldAutoOpen(
    connectionEpoch: UInt64,
    isStreaming: Bool,
    hasFirstSampleRendered: Bool,
    isMaskVisible: Bool,
    isScreenLocked: Bool,
    isDrawerPresented: Bool,
    now: ContinuousClock.Instant = .now
  ) -> Bool {
    syncConnectionEpoch(connectionEpoch)
    guard connectionEpoch > 0, !hasAutoOpenedInCurrentConnection else { return false }
    guard isStreaming, hasFirstSampleRendered, !isMaskVisible, !isScreenLocked, !isDrawerPresented else {
      return false
    }
    if let cooldown = manualDismissCooldownUntil, now < cooldown {
      return false
    }
    hasAutoOpenedInCurrentConnection = true
    return true
  }
}

public enum SessionHUDFormatting {
  public static func compactHostName(_ raw: String?) -> String {
    let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "Mac" }

    let suffixReplacements: [(String, String)] = [
      ("的 MacBook Pro", "的 MBP"),
      ("的MacBook Pro", "的 MBP"),
      ("MacBook Pro", "MBP"),
      ("的 MacBook Air", "的 MBA"),
      ("的MacBook Air", "的 MBA"),
      ("MacBook Air", "MBA"),
      ("的 Mac Studio", "的 Studio"),
      ("的Mac Studio", "的 Studio"),
      ("Mac Studio", "Studio"),
      ("的 Mac mini", "的 Mini"),
      ("的Mac mini", "的 Mini"),
      ("Mac mini", "Mini"),
    ]
    var result = trimmed
    for (pattern, replacement) in suffixReplacements {
      if result.localizedCaseInsensitiveContains(pattern) {
        result = result.replacingOccurrences(of: pattern, with: replacement, options: .caseInsensitive)
        break
      }
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// Transparent top-most passthrough `UIWindow` (`windowLevel = .normal + 1`) hosting the session bottom dock / landscape rails
/// and floating popovers (`^` Menu Bar, `操作` Touch Bar, `•••` Control Center) strictly above `.sheet` detents (`0.45` and `.large`).
/// Passes 100% of non-HUD touches through to the underlying sheet, sheet-dismiss backdrop, or remote video canvas.
public final class PassthroughHUDWindow: UIWindow {
  public var isHUDInteractive: Bool = false
  public var hasActivePopover: Bool = false
  public var interactiveRectsInWindow: [CGRect] = []
  public var trailingEdgeTriggerRectInWindow: CGRect = .zero

  public override var canBecomeKey: Bool { false }

  public override init(windowScene: UIWindowScene) {
    super.init(windowScene: windowScene)
    windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
    backgroundColor = .clear
    isOpaque = false
    overrideUserInterfaceStyle = .dark
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isHUDInteractive, !isHidden, alpha > 0.01 else { return nil }
    // When a custom popover is active, let the backdrop & popover views handle full-window hit-testing.
    if hasActivePopover {
      return super.hitTest(point, with: event)
    }
    // Check any auxiliary UIKit subviews (e.g., native UIContextMenuInteraction container) mounted outside
    // rootViewController.view without allowing an idle full-screen hosting view to swallow canvas touches.
    let rootHostingView = rootViewController?.view
    if subviews.count > 1 {
      for subview in subviews.reversed() {
        if let rootHostingView,
           subview === rootHostingView || rootHostingView.isDescendant(of: subview)
        {
          continue
        }
        guard !subview.isHidden, subview.alpha > 0.01, subview.isUserInteractionEnabled else { continue }
        let localPoint = subview.convert(point, from: self)
        if let hit = subview.hitTest(localPoint, with: event) {
          return hit
        }
      }
    }
    let hitsInteractiveDock = interactiveRectsInWindow.contains { rect in
      !rect.isEmpty && rect.insetBy(dx: -2, dy: -2).contains(point)
    }
    let hitsTrailingTrigger = !trailingEdgeTriggerRectInWindow.isEmpty && trailingEdgeTriggerRectInWindow.contains(point)
    guard hitsInteractiveDock || hitsTrailingTrigger else { return nil }
    return super.hitTest(point, with: event)
  }
}

/// Pure visibility policy for system status bar & Home indicator during remote sessions.
/// Hides both strictly during active **landscape** remote sessions so iOS collapses ambient Live Activity icons
/// beside the Dynamic Island without affecting portrait sessions or the home screen.
public struct SessionSystemChromePolicy: Equatable, Sendable {
  public let hidesStatusBar: Bool
  public let autoHidesHomeIndicator: Bool

  public static let systemDefault = SessionSystemChromePolicy(
    hidesStatusBar: false,
    autoHidesHomeIndicator: false
  )

  public static func resolve(
    isSessionPresented: Bool,
    isInteractivePairing: Bool,
    screenSize: CGSize
  ) -> SessionSystemChromePolicy {
    guard isSessionPresented,
          !isInteractivePairing,
          screenSize.width > screenSize.height,
          screenSize.height > 0
    else {
      return .systemDefault
    }
    return SessionSystemChromePolicy(
      hidesStatusBar: true,
      autoHidesHomeIndicator: true
    )
  }
}

private final class PassthroughHUDHostingController: UIHostingController<AnyView> {
  var targetDockFadeAlphaProvider: (() -> CGFloat)?
  private var rotationAlphaAnimator: UIViewPropertyAnimator?
  private var rotationTransitionToken: UInt64 = 0
  private var rotationSafetyTask: Task<Void, Never>?
  private(set) var isAspectRotationFadingOut = false

  deinit {
    rotationSafetyTask?.cancel()
  }

  var isRotationAlphaTransitionActive: Bool {
    isAspectRotationFadingOut || rotationAlphaAnimator != nil
  }

  var hidesLandscapeSystemChrome: Bool = false {
    didSet {
      guard hidesLandscapeSystemChrome != oldValue else { return }
      setNeedsStatusBarAppearanceUpdate()
      setNeedsUpdateOfHomeIndicatorAutoHidden()
    }
  }

  override var prefersStatusBarHidden: Bool {
    hidesLandscapeSystemChrome
  }

  override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
    .fade
  }

  override var prefersHomeIndicatorAutoHidden: Bool {
    hidesLandscapeSystemChrome
  }

  override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
    .all
  }

  override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
    UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    overrideUserInterfaceStyle = .dark
    view.overrideUserInterfaceStyle = .dark
    view.backgroundColor = .clear
    view.isOpaque = false
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    setNeedsStatusBarAppearanceUpdate()
    setNeedsUpdateOfHomeIndicatorAutoHidden()
    reconcileAlphaIfIdle()
  }

  func cancelRotationAlphaAnimationIfNeeded() {
    rotationTransitionToken &+= 1
    rotationSafetyTask?.cancel()
    rotationSafetyTask = nil
    isAspectRotationFadingOut = false
    rotationAlphaAnimator?.stopAnimation(true)
    rotationAlphaAnimator = nil
  }

  func reconcileAlphaIfIdle() {
    guard !isRotationAlphaTransitionActive else { return }
    if view.isHidden {
      view.isHidden = false
    }
    let targetAlpha = targetDockFadeAlphaProvider?() ?? 1.0
    if abs(view.alpha - targetAlpha) > 0.01 {
      view.alpha = targetAlpha
    }
  }

  override func viewWillTransition(
    to size: CGSize,
    with coordinator: any UIViewControllerTransitionCoordinator
  ) {
    super.viewWillTransition(to: size, with: coordinator)
    hidesLandscapeSystemChrome = (size.width > size.height && size.height > 0)
    let currentSize = view.bounds.size
    let aspectFlipped = currentSize.width > 10
      && currentSize.height > 10
      && ((size.width > size.height) != (currentSize.width > currentSize.height))

    rotationTransitionToken &+= 1
    let token = rotationTransitionToken
    rotationSafetyTask?.cancel()
    rotationSafetyTask = nil
    rotationAlphaAnimator?.stopAnimation(true)
    rotationAlphaAnimator = nil
    isAspectRotationFadingOut = aspectFlipped
    if view.isHidden {
      view.isHidden = false
    }
    if aspectFlipped {
      view.alpha = 0
      rotationSafetyTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, let self, self.rotationTransitionToken == token else { return }
        self.cancelRotationAlphaAnimationIfNeeded()
        self.reconcileAlphaIfIdle()
      }
    } else {
      view.alpha = targetDockFadeAlphaProvider?() ?? 1.0
    }

    coordinator.animate(alongsideTransition: { [weak self] _ in
      guard let self else { return }
      self.view.setNeedsLayout()
      self.view.layoutIfNeeded()
    }, completion: { [weak self] _ in
      guard let self, self.rotationTransitionToken == token else { return }
      self.isAspectRotationFadingOut = false
      let targetAlpha = self.targetDockFadeAlphaProvider?() ?? 1.0
      if aspectFlipped {
        let animator = UIViewPropertyAnimator(duration: 0.16, curve: .easeOut) { [weak self] in
          self?.view.alpha = self?.targetDockFadeAlphaProvider?() ?? targetAlpha
        }
        animator.addCompletion { [weak self] position in
          guard let self else { return }
          if self.rotationAlphaAnimator === animator {
            self.rotationAlphaAnimator = nil
          }
          if self.rotationTransitionToken == token {
            self.rotationSafetyTask?.cancel()
            self.rotationSafetyTask = nil
          }
          if position != .end || self.view.alpha < targetAlpha - 0.01 {
            self.view.alpha = self.targetDockFadeAlphaProvider?() ?? targetAlpha
          }
        }
        self.rotationAlphaAnimator = animator
        animator.startAnimation()
      } else {
        self.rotationSafetyTask?.cancel()
        self.rotationSafetyTask = nil
        self.view.alpha = targetAlpha
      }
    })
  }
}

@MainActor
public final class SessionHUDOverlayWindowController: NSObject, UIGestureRecognizerDelegate {
  public private(set) var window: PassthroughHUDWindow?
  private var hostingController: PassthroughHUDHostingController?
  private var dockPanRecognizer: UIPanGestureRecognizer?
  private var trailingEdgePanRecognizer: UIPanGestureRecognizer?
  private var padWindowTrailingEdgePanRecognizer: UIPanGestureRecognizer?
  private weak var padHostWindow: UIWindow?
  private var dockFadeAlpha: CGFloat = 1.0
  private var dockFadeAnimator: UIViewPropertyAnimator?

  public var debugDockFadeAlpha: CGFloat { dockFadeAlpha }
  public var debugPrefersStatusBarHidden: Bool { hostingController?.prefersStatusBarHidden ?? false }
  public var debugPrefersHomeIndicatorAutoHidden: Bool { hostingController?.prefersHomeIndicatorAutoHidden ?? false }

  public var isPortraitDockPanEnabled: Bool = false
  public var portraitDockPanHitRects: [CGRect] = []
  public var onDockPanBegan: (() -> Void)?
  public var onDockPanChanged: ((CGFloat) -> Void)?
  public var onDockPanEnded: ((CGFloat, CGFloat) -> Void)?

  public var isLandscapeTrailingEdgePanEnabled: Bool = false
  public var isPadWindowEdgeTrailingPanEnabled: Bool = false
  public var trailingEdgeTriggerRect: CGRect = .zero
  public var trailingRailPanHitRects: [CGRect] = []
  public var onTrailingEdgePanBegan: (() -> Void)?
  public var onTrailingEdgePanChanged: ((CGFloat) -> Void)?
  public var onTrailingEdgePanEnded: ((CGFloat, CGFloat) -> Void)?

  public override init() {
    super.init()
  }

  /// Directly modulates the HUD hosting view's alpha at 60/120fps without triggering SwiftUI body rebuilds.
  public func setDockFadeAlpha(_ alpha: CGFloat, animated: Bool = false) {
    let clamped = min(max(alpha, 0), 1)
    dockFadeAlpha = clamped
    dockFadeAnimator?.stopAnimation(true)
    dockFadeAnimator = nil
    guard let hosting = hostingController, let hostView = hostingController?.view else { return }
    if hosting.isAspectRotationFadingOut {
      return
    }
    hosting.cancelRotationAlphaAnimationIfNeeded()
    if animated {
      let timing = DrawerAxis.makeSpringTimingParameters(initialVelocity: .zero)
      let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
      animator.addAnimations { [weak hostView] in
        hostView?.alpha = clamped
      }
      animator.addCompletion { [weak self] _ in
        if self?.dockFadeAnimator === animator {
          self?.dockFadeAnimator = nil
        }
      }
      dockFadeAnimator = animator
      animator.startAnimation()
    } else {
      hostView.alpha = clamped
    }
  }

  public func update<Content: View>(
    in scene: UIWindowScene?,
    hostWindow: UIWindow? = nil,
    isVisible: Bool,
    hasActivePopover: Bool,
    interactiveRects: [CGRect],
    portraitDockPanHitRects: [CGRect]? = nil,
    hidesLandscapeSystemChrome: Bool = false,
    isDrawerDragging: Bool = false,
    isPortraitDockPanEnabled: Bool = false,
    onDockPanBegan: (() -> Void)? = nil,
    onDockPanChanged: ((CGFloat) -> Void)? = nil,
    onDockPanEnded: ((CGFloat, CGFloat) -> Void)? = nil,
    isLandscapeTrailingEdgePanEnabled: Bool = false,
    isPadWindowEdgeTrailingPanEnabled: Bool = false,
    trailingEdgeTriggerRect: CGRect = .zero,
    trailingRailPanHitRects: [CGRect] = [],
    onTrailingEdgePanBegan: (() -> Void)? = nil,
    onTrailingEdgePanChanged: ((CGFloat) -> Void)? = nil,
    onTrailingEdgePanEnded: ((CGFloat, CGFloat) -> Void)? = nil,
    @ViewBuilder content: () -> Content
  ) {
    let resolvedDockPanRects = portraitDockPanHitRects ?? interactiveRects
    self.isPortraitDockPanEnabled = isPortraitDockPanEnabled
    self.portraitDockPanHitRects = isPortraitDockPanEnabled ? resolvedDockPanRects : []
    self.onDockPanBegan = onDockPanBegan
    self.onDockPanChanged = onDockPanChanged
    self.onDockPanEnded = onDockPanEnded

    self.isLandscapeTrailingEdgePanEnabled = isLandscapeTrailingEdgePanEnabled
    self.isPadWindowEdgeTrailingPanEnabled = isPadWindowEdgeTrailingPanEnabled
    self.trailingEdgeTriggerRect = isLandscapeTrailingEdgePanEnabled ? trailingEdgeTriggerRect : .zero
    self.trailingRailPanHitRects = isLandscapeTrailingEdgePanEnabled ? trailingRailPanHitRects : []
    self.onTrailingEdgePanBegan = onTrailingEdgePanBegan
    self.onTrailingEdgePanChanged = onTrailingEdgePanChanged
    self.onTrailingEdgePanEnded = onTrailingEdgePanEnded

    guard isVisible, let scene else {
      teardown()
      return
    }

    if !isDrawerDragging && dockFadeAnimator == nil && abs(dockFadeAlpha - 1.0) > 0.01 {
      setDockFadeAlpha(1.0, animated: false)
    }

    let wrapped = AnyView(content().environment(\.colorScheme, .dark))
    if let existingWindow = window, existingWindow.windowScene === scene, let hosting = hostingController {
      hosting.rootView = wrapped
      hosting.hidesLandscapeSystemChrome = hidesLandscapeSystemChrome
      existingWindow.isHUDInteractive = true
      existingWindow.hasActivePopover = hasActivePopover
      existingWindow.interactiveRectsInWindow = interactiveRects
      existingWindow.trailingEdgeTriggerRectInWindow = isLandscapeTrailingEdgePanEnabled ? trailingEdgeTriggerRect : .zero
      let expectedWindowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
      if existingWindow.windowLevel != expectedWindowLevel {
        existingWindow.windowLevel = expectedWindowLevel
      }
      if abs(existingWindow.alpha - 1.0) > 0.01 {
        existingWindow.alpha = 1.0
      }
      if existingWindow.isHidden {
        existingWindow.isHidden = false
      }
      if hosting.view.isHidden {
        hosting.view.isHidden = false
      }
      if dockFadeAnimator == nil {
        hosting.reconcileAlphaIfIdle()
      }
      syncPadWindowEdgePanRecognizer(hostWindow: hostWindow)
    } else {
      teardown()
      self.isPortraitDockPanEnabled = isPortraitDockPanEnabled
      self.portraitDockPanHitRects = isPortraitDockPanEnabled ? resolvedDockPanRects : []
      self.onDockPanBegan = onDockPanBegan
      self.onDockPanChanged = onDockPanChanged
      self.onDockPanEnded = onDockPanEnded
      self.isLandscapeTrailingEdgePanEnabled = isLandscapeTrailingEdgePanEnabled
      self.isPadWindowEdgeTrailingPanEnabled = isPadWindowEdgeTrailingPanEnabled
      self.trailingEdgeTriggerRect = isLandscapeTrailingEdgePanEnabled ? trailingEdgeTriggerRect : .zero
      self.trailingRailPanHitRects = isLandscapeTrailingEdgePanEnabled ? trailingRailPanHitRects : []
      self.onTrailingEdgePanBegan = onTrailingEdgePanBegan
      self.onTrailingEdgePanChanged = onTrailingEdgePanChanged
      self.onTrailingEdgePanEnded = onTrailingEdgePanEnded

      let hudWindow = PassthroughHUDWindow(windowScene: scene)
      let hosting = PassthroughHUDHostingController(rootView: wrapped)
      hosting.hidesLandscapeSystemChrome = hidesLandscapeSystemChrome
      hosting.targetDockFadeAlphaProvider = { [weak self] in
        self?.dockFadeAlpha ?? 1.0
      }
      hosting.view.backgroundColor = .clear
      hosting.view.alpha = dockFadeAlpha

      let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDockPan(_:)))
      pan.delegate = self
      pan.cancelsTouchesInView = true
      pan.delaysTouchesBegan = false
      pan.delaysTouchesEnded = false
      pan.maximumNumberOfTouches = 1
      hosting.view.addGestureRecognizer(pan)

      let trailingPan = UIPanGestureRecognizer(target: self, action: #selector(handleTrailingEdgePan(_:)))
      trailingPan.delegate = self
      trailingPan.cancelsTouchesInView = true
      trailingPan.delaysTouchesBegan = false
      trailingPan.delaysTouchesEnded = false
      trailingPan.maximumNumberOfTouches = 1
      hosting.view.addGestureRecognizer(trailingPan)

      hudWindow.rootViewController = hosting
      hudWindow.isHUDInteractive = true
      hudWindow.hasActivePopover = hasActivePopover
      hudWindow.interactiveRectsInWindow = interactiveRects
      hudWindow.trailingEdgeTriggerRectInWindow = isLandscapeTrailingEdgePanEnabled ? trailingEdgeTriggerRect : .zero
      hudWindow.isHidden = false
      self.window = hudWindow
      self.hostingController = hosting
      self.dockPanRecognizer = pan
      self.trailingEdgePanRecognizer = trailingPan
      syncPadWindowEdgePanRecognizer(hostWindow: hostWindow)
    }
  }

  private func syncPadWindowEdgePanRecognizer(hostWindow: UIWindow?) {
    guard isPadWindowEdgeTrailingPanEnabled, let hostWindow else {
      if let recognizer = padWindowTrailingEdgePanRecognizer, let view = recognizer.view {
        view.removeGestureRecognizer(recognizer)
      }
      padWindowTrailingEdgePanRecognizer = nil
      padHostWindow = nil
      return
    }
    if padHostWindow !== hostWindow {
      if let recognizer = padWindowTrailingEdgePanRecognizer, let view = recognizer.view {
        view.removeGestureRecognizer(recognizer)
      }
      let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTrailingEdgePan(_:)))
      pan.delegate = self
      pan.cancelsTouchesInView = true
      pan.delaysTouchesBegan = false
      pan.delaysTouchesEnded = false
      pan.maximumNumberOfTouches = 1
      pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
      hostWindow.addGestureRecognizer(pan)
      padWindowTrailingEdgePanRecognizer = pan
      padHostWindow = hostWindow
    }
  }

  public func teardown() {
    dockFadeAnimator?.stopAnimation(true)
    dockFadeAnimator = nil
    dockFadeAlpha = 1.0
    if let pan = dockPanRecognizer, let view = pan.view {
      view.removeGestureRecognizer(pan)
    }
    dockPanRecognizer = nil
    if let trailingPan = trailingEdgePanRecognizer, let view = trailingPan.view {
      view.removeGestureRecognizer(trailingPan)
    }
    trailingEdgePanRecognizer = nil
    if let padPan = padWindowTrailingEdgePanRecognizer, let view = padPan.view {
      view.removeGestureRecognizer(padPan)
    }
    padWindowTrailingEdgePanRecognizer = nil
    padHostWindow = nil
    isPadWindowEdgeTrailingPanEnabled = false
    window?.isHUDInteractive = false
    window?.trailingEdgeTriggerRectInWindow = .zero
    window?.isHidden = true
    window?.rootViewController = nil
    window = nil
    hostingController = nil
  }

  /// Dismisses any native `UIContextMenuInteraction` presented from the HUD window (e.g. App Menu or Dock menu).
  public func dismissPresentedContextMenus() {
    guard let rootView = hostingController?.view else { return }
    Self.dismissContextMenusRecursively(in: rootView)
  }

  private static func dismissContextMenusRecursively(in view: UIView) {
    for interaction in view.interactions {
      if let cmi = interaction as? UIContextMenuInteraction {
        cmi.dismissMenu()
      }
    }
    for subview in view.subviews {
      dismissContextMenusRecursively(in: subview)
    }
  }

  public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    if gestureRecognizer === dockPanRecognizer {
      guard isPortraitDockPanEnabled, let win = window else { return false }
      let pt = touch.location(in: win)
      return portraitDockPanHitRects.contains { rect in
        !rect.isEmpty && rect.insetBy(dx: -4, dy: -4).contains(pt)
      }
    }
    if gestureRecognizer === trailingEdgePanRecognizer {
      guard isLandscapeTrailingEdgePanEnabled, let win = window else { return false }
      let pt = touch.location(in: win)
      if !trailingEdgeTriggerRect.isEmpty, trailingEdgeTriggerRect.contains(pt) {
        return true
      }
      return trailingRailPanHitRects.contains { rect in
        !rect.isEmpty && rect.insetBy(dx: -4, dy: -4).contains(pt)
      }
    }
    if gestureRecognizer === padWindowTrailingEdgePanRecognizer {
      guard isPadWindowEdgeTrailingPanEnabled,
            touch.type == .direct,
            let hostWin = padHostWindow
      else { return false }
      let pt = touch.location(in: hostWin)
      guard pt.x >= hostWin.bounds.width - 20 else { return false }
      let hudPt = window.map { touch.location(in: $0) } ?? pt
      let hitsHUD = (window?.interactiveRectsInWindow ?? []).contains { rect in
        !rect.isEmpty && rect.insetBy(dx: -4, dy: -4).contains(hudPt)
      }
      return !hitsHUD
    }
    return true
  }

  public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    if gestureRecognizer === dockPanRecognizer {
      guard isPortraitDockPanEnabled, let pan = dockPanRecognizer, let panView = pan.view else { return false }
      let v = pan.velocity(in: panView)
      let t = pan.translation(in: panView)
      let isVertical = abs(v.y) > abs(v.x) * 1.15 || abs(t.y) > abs(t.x) * 1.15
      let isUpward = (v.y < -8) || (v.y <= 0 && t.y < -4)
      return isVertical && isUpward
    }
    if gestureRecognizer === trailingEdgePanRecognizer {
      guard isLandscapeTrailingEdgePanEnabled, let pan = trailingEdgePanRecognizer, let panView = pan.view else { return false }
      let v = pan.velocity(in: panView)
      let t = pan.translation(in: panView)
      let isHorizontal = abs(v.x) > abs(v.y) * 1.15 || abs(t.x) > abs(t.y) * 1.15
      let isLeftward = (v.x < -8) || (v.x <= 0 && t.x < -4)
      return isHorizontal && isLeftward
    }
    if gestureRecognizer === padWindowTrailingEdgePanRecognizer {
      guard isPadWindowEdgeTrailingPanEnabled,
            let pan = padWindowTrailingEdgePanRecognizer,
            let panView = pan.view
      else { return false }
      let v = pan.velocity(in: panView)
      let t = pan.translation(in: panView)
      let isHorizontal = abs(v.x) > abs(v.y) * 1.15 || abs(t.x) > abs(t.y) * 1.15
      let isLeftward = (v.x < -8) || (v.x <= 0 && t.x < -4)
      return isHorizontal && isLeftward
    }
    return true
  }

  public func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    if gestureRecognizer === padWindowTrailingEdgePanRecognizer {
      return otherGestureRecognizer is UIPanGestureRecognizer
    }
    return false
  }

  @objc private func handleDockPan(_ pan: UIPanGestureRecognizer) {
    guard let panView = pan.view else { return }
    let t = pan.translation(in: panView)
    let v = pan.velocity(in: panView)
    switch pan.state {
    case .began:
      onDockPanBegan?()
      onDockPanChanged?(t.y)
    case .changed:
      onDockPanChanged?(t.y)
    case .ended, .cancelled, .failed:
      onDockPanEnded?(t.y, v.y)
    default:
      break
    }
  }

  @objc private func handleTrailingEdgePan(_ pan: UIPanGestureRecognizer) {
    guard let panView = pan.view else { return }
    let t = pan.translation(in: panView)
    let v = pan.velocity(in: panView)
    switch pan.state {
    case .began:
      onTrailingEdgePanBegan?()
      onTrailingEdgePanChanged?(t.x)
    case .changed:
      onTrailingEdgePanChanged?(t.x)
    case .ended, .cancelled, .failed:
      onTrailingEdgePanEnded?(t.x, v.x)
    default:
      break
    }
  }
}

private final class HUDSceneAnchorUIView: UIView {
  var onWindowChanged: ((UIWindow?) -> Void)?

  override func didMoveToWindow() {
    super.didMoveToWindow()
    onWindowChanged?(window)
  }
}

private struct SessionHUDOverlayWindowBridge<HUDContent: View>: UIViewRepresentable {
  let controller: SessionHUDOverlayWindowController
  let isVisible: Bool
  let hasActivePopover: Bool
  let interactiveRects: [CGRect]
  let portraitDockPanHitRects: [CGRect]?
  let hidesLandscapeSystemChrome: Bool
  let isDrawerDragging: Bool
  let isPortraitDockPanEnabled: Bool
  let onDockPanBegan: () -> Void
  let onDockPanChanged: (CGFloat) -> Void
  let onDockPanEnded: (CGFloat, CGFloat) -> Void
  let isLandscapeTrailingEdgePanEnabled: Bool
  let isPadWindowEdgeTrailingPanEnabled: Bool
  let trailingEdgeTriggerRect: CGRect
  let trailingRailPanHitRects: [CGRect]
  let onTrailingEdgePanBegan: () -> Void
  let onTrailingEdgePanChanged: (CGFloat) -> Void
  let onTrailingEdgePanEnded: (CGFloat, CGFloat) -> Void
  let content: HUDContent

  func makeUIView(context: Context) -> HUDSceneAnchorUIView {
    let view = HUDSceneAnchorUIView(frame: .zero)
    view.backgroundColor = .clear
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ uiView: HUDSceneAnchorUIView, context: Context) {
    let apply: (UIWindow?) -> Void = { hostWindow in
      let resolvedScene = hostWindow?.windowScene
        ?? UIApplication.shared.connectedScenes
          .compactMap { $0 as? UIWindowScene }
          .first { $0.session.role == .windowApplication }
      controller.update(
        in: resolvedScene,
        hostWindow: hostWindow,
        isVisible: isVisible,
        hasActivePopover: hasActivePopover,
        interactiveRects: interactiveRects,
        portraitDockPanHitRects: portraitDockPanHitRects,
        hidesLandscapeSystemChrome: hidesLandscapeSystemChrome,
        isDrawerDragging: isDrawerDragging,
        isPortraitDockPanEnabled: isPortraitDockPanEnabled,
        onDockPanBegan: onDockPanBegan,
        onDockPanChanged: onDockPanChanged,
        onDockPanEnded: onDockPanEnded,
        isLandscapeTrailingEdgePanEnabled: isLandscapeTrailingEdgePanEnabled,
        isPadWindowEdgeTrailingPanEnabled: isPadWindowEdgeTrailingPanEnabled,
        trailingEdgeTriggerRect: trailingEdgeTriggerRect,
        trailingRailPanHitRects: trailingRailPanHitRects,
        onTrailingEdgePanBegan: onTrailingEdgePanBegan,
        onTrailingEdgePanChanged: onTrailingEdgePanChanged,
        onTrailingEdgePanEnded: onTrailingEdgePanEnded
      ) {
        content
      }
    }
    uiView.onWindowChanged = apply
    apply(uiView.window)
  }

  static func dismantleUIView(_ uiView: HUDSceneAnchorUIView, coordinator: ()) {
    uiView.onWindowChanged = nil
  }
}

private final class HostWindowMetricsObserverView: UIView {
  var onMetricsChanged: ((CGSize, SessionSafeAreaMetrics) -> Void)?
  private var settleTask: Task<Void, Never>?
  private var lastEmittedSize: CGSize = .zero
  private var lastEmittedMetrics: SessionSafeAreaMetrics?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    isUserInteractionEnabled = false
    registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: Self, _) in
      self.emitMetricsIfChanged(scheduleSettle: true)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    settleTask?.cancel()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    emitMetricsIfChanged(scheduleSettle: window != nil)
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    emitMetricsIfChanged(scheduleSettle: true)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    emitMetricsIfChanged(scheduleSettle: false)
  }

  func scheduleSettleSync() {
    settleTask?.cancel()
    settleTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(60))
      guard !Task.isCancelled, let self else { return }
      self.emitMetricsIfChanged(scheduleSettle: false)
      try? await Task.sleep(for: .milliseconds(160))
      guard !Task.isCancelled else { return }
      self.emitMetricsIfChanged(scheduleSettle: false)
    }
  }

  func emitMetricsIfChanged(scheduleSettle: Bool) {
    guard let window else {
      if scheduleSettle {
        scheduleSettleSync()
      }
      return
    }
    let size = window.bounds.size.width > 10 && window.bounds.size.height > 10
      ? window.bounds.size
      : bounds.size
    let metrics = SessionSafeAreaMetrics.fromWindow(window, fallbackScene: window.windowScene)
    let sizeChanged = abs(size.width - lastEmittedSize.width) > 0.5 || abs(size.height - lastEmittedSize.height) > 0.5
    let metricsChanged = (lastEmittedMetrics != metrics)
    if sizeChanged || metricsChanged {
      lastEmittedSize = size
      lastEmittedMetrics = metrics
      onMetricsChanged?(size, metrics)
    }
    if scheduleSettle {
      scheduleSettleSync()
    }
  }
}

private struct HostWindowMetricsObserverRepresentable: UIViewRepresentable {
  let onMetricsChanged: (CGSize, SessionSafeAreaMetrics) -> Void

  func makeUIView(context: Context) -> HostWindowMetricsObserverView {
    let view = HostWindowMetricsObserverView(frame: .zero)
    view.onMetricsChanged = onMetricsChanged
    return view
  }

  func updateUIView(_ uiView: HostWindowMetricsObserverView, context: Context) {
    uiView.onMetricsChanged = onMetricsChanged
    uiView.emitMetricsIfChanged(scheduleSettle: false)
  }

  static func dismantleUIView(_ uiView: HostWindowMetricsObserverView, coordinator: ()) {
    uiView.onMetricsChanged = nil
  }
}

private final class CanvasControllerBox {
  weak var controller: SessionCanvasViewController?
  var lastBackdropFraction: CGFloat = 0
}

@MainActor
private final class DrawerControllerBox {
  weak var controller: DrawerPresentationController?
  var isDockInteractiveDragActive: Bool = false
  var isTrailingEdgeDragActive: Bool = false
}

#if DEBUG
@MainActor
private final class DockPanDebugSimBox: NSObject {
  private var link: CADisplayLink?
  private var startTime: CFTimeInterval = 0
  private var mode: String = ""
  private var onUpdate: ((CGFloat) -> Void)?
  private var onFinish: ((CGFloat, CGFloat) -> Void)?

  func start(
    mode: String,
    onUpdate: @escaping (CGFloat) -> Void,
    onFinish: @escaping (CGFloat, CGFloat) -> Void
  ) {
    stop()
    self.mode = mode
    self.startTime = CACurrentMediaTime()
    self.onUpdate = onUpdate
    self.onFinish = onFinish
    let displayLink = CADisplayLink(target: self, selector: #selector(handleTick(_:)))
    displayLink.add(to: .main, forMode: .common)
    self.link = displayLink
  }

  func stop() {
    link?.invalidate()
    link = nil
    onUpdate = nil
    onFinish = nil
  }

  @objc private func handleTick(_ sender: CADisplayLink) {
    let elapsed = sender.timestamp - startTime
    if mode.hasPrefix("mid:") {
      let targetH = CGFloat(Double(mode.dropFirst("mid:".count)) ?? 240)
      let duration: Double = 0.24
      if elapsed < duration {
        let t = CGFloat(elapsed / duration)
        let eased = 1.0 - pow(1.0 - t, 2.2)
        onUpdate?(-(targetH * eased))
      } else {
        onUpdate?(-targetH)
        link?.invalidate()
        link = nil
      }
      return
    }
    if mode == "toLarge" {
      let targetH: CGFloat = 690
      let duration: Double = 0.42
      if elapsed < duration {
        let t = CGFloat(elapsed / duration)
        let eased = 1.0 - pow(1.0 - t, 2.0)
        onUpdate?(-(targetH * eased))
      } else {
        let finish = onFinish
        stop()
        finish?(-targetH, -650)
      }
      return
    }
    if mode == "toPeek" {
      let targetH: CGFloat = 340
      let duration: Double = 0.34
      if elapsed < duration {
        let t = CGFloat(elapsed / duration)
        let eased = 1.0 - pow(1.0 - t, 2.0)
        onUpdate?(-(targetH * eased))
      } else {
        let finish = onFinish
        stop()
        finish?(-targetH, -120)
      }
      return
    }
    if mode == "cancel" {
      let duration: Double = 0.44
      if elapsed < duration {
        let t = CGFloat(elapsed / duration)
        let currentH: CGFloat = t < 0.5
          ? 96.0 * (t / 0.5)
          : 96.0 - 82.0 * ((t - 0.5) / 0.5)
        onUpdate?(-currentH)
      } else {
        let finish = onFinish
        stop()
        finish?(-14, 80)
      }
    }
  }
}
#endif

private let sessionLifecycleLog = Logger(subsystem: "com.veil.client", category: "Lifecycle")

/// Owns the session's audio stack and foreground/background state machine for the lifetime of the canvas.
@MainActor
private final class SessionLifecycleBox {
  private var coordinator: SessionLifecycleCoordinator?
  private var player: SessionAudioPlayer?
  private weak var attachedSession: PinnaceSessionClient?
  private weak var attachedCanvas: SessionCanvasViewController?
  private var pendingAllowMixWithOthers: Bool = false

  var audioPlayer: SessionAudioPlayer? { player }

  func invalidatePictureInPicturePlaybackState() {
    coordinator?.invalidatePictureInPicturePlaybackState()
  }

  func setAllowAudioMixWithOthers(_ allow: Bool) {
    pendingAllowMixWithOthers = allow
    coordinator?.setAllowAudioMixWithOthers(allow)
  }

  func attach(session: PinnaceSessionClient, canvas: SessionCanvasViewController) {
    if coordinator != nil, attachedSession === session, attachedCanvas === canvas { return }
    detach()
    let player = SessionAudioPlayer()
    let audioSession = AudioSessionController(
      session: SystemAudioSession(allowMixWithOthers: pendingAllowMixWithOthers)
    )
    let coordinator = SessionLifecycleCoordinator(
      session: session,
      videoView: canvas.videoView,
      audioSession: audioSession,
      player: player,
      pictureInPicture: canvas.pictureInPictureController
    )
    coordinator.onSuppressViewportReconfigurationMask = { [weak canvas] in
      canvas?.discardStaleReconfigurationAfterForeground()
    }
    coordinator.onRefreshLauncher = { [weak session] in
      session?.refreshLauncherIfNeeded(maxAge: 1)
    }
    coordinator.onRequestReconnect = { [weak session] reason in
      guard let session else { return }
      sessionLifecycleLog.debug("Foreground reconnect requested: \(reason, privacy: .public)")
      session.resumeAfterBackground(forceReconnect: true)
    }
    let presenter = PictureInPicturePresenter.shared
    canvas.videoView.qualityCollector = session.streamQualityMonitor.collector
    let applyPiPPowerSave: @MainActor (Bool) -> Void = { [weak session, weak canvas] enabled in
      let hostControlled = enabled && (session?.supportsDynamicStreamControl ?? false)
      canvas?.videoView.setPictureInPicturePowerSave(enabled, hostControlledFPS: hostControlled)
      session?.setPictureInPicturePowerSave(enabled)
      presenter.apply(powerSaving: enabled)
    }
    canvas.pictureInPictureController?.onPowerSaveTransition = applyPiPPowerSave
    presenter.apply(supported: coordinator.isPictureInPictureSupported)
    presenter.apply(possible: coordinator.isPictureInPicturePossible)
    presenter.apply(active: coordinator.isPictureInPictureActive)
    presenter.apply(powerSaving: coordinator.isPictureInPictureActive)
    presenter.onAutoStartPreferenceChanged = { [weak coordinator] enabled in
      coordinator?.setPictureInPictureAutoStart(enabled)
    }
    presenter.onStartRequested = { [weak coordinator] in
      coordinator?.startPictureInPictureNow() ?? false
    }
    presenter.onStopRequested = { [weak coordinator] in
      coordinator?.stopPictureInPicture()
    }
    coordinator.onPictureInPictureStateChanged = { active in
      MainActor.assumeIsolated { presenter.apply(active: active) }
    }
    coordinator.onPictureInPicturePossibilityChanged = { possible in
      MainActor.assumeIsolated { presenter.apply(possible: possible) }
    }
    coordinator.onPictureInPictureFailure = { message in
      MainActor.assumeIsolated { presenter.apply(failure: message) }
    }
    // The canvas rebuilds its PiP controller whenever the presentation layer is swapped.
    canvas.onPictureInPictureControllerChanged = { [weak coordinator] controller in
      guard let coordinator else { return }
      controller?.onPowerSaveTransition = applyPiPPowerSave
      if controller == nil {
        applyPiPPowerSave(false)
      }
      coordinator.replacePictureInPictureController(controller)
      presenter.apply(supported: controller?.isSupported ?? false)
    }
    coordinator.start()
    coordinator.setPictureInPictureAutoStart(presenter.isAutoStartEnabled)
    self.coordinator = coordinator
    self.player = player
    attachedSession = session
    attachedCanvas = canvas
  }

  func detach() {
    let presenter = PictureInPicturePresenter.shared
    presenter.onAutoStartPreferenceChanged = nil
    presenter.onStartRequested = nil
    presenter.onStopRequested = nil
    attachedCanvas?.pictureInPictureController?.onPowerSaveTransition = nil
    attachedCanvas?.videoView.qualityCollector = nil
    attachedCanvas?.videoView.setPictureInPicturePowerSave(false, hostControlledFPS: false)
    attachedSession?.setPictureInPicturePowerSave(false)
    coordinator?.onPictureInPictureStateChanged = nil
    coordinator?.onPictureInPicturePossibilityChanged = nil
    coordinator?.onPictureInPictureFailure = nil
    presenter.apply(active: false)
    presenter.apply(possible: false)
    presenter.apply(powerSaving: false)
    coordinator?.teardown()
    coordinator = nil
    player = nil
    attachedSession = nil
    attachedCanvas = nil
  }
}

private struct SessionLayoutMetricsSnapshot: Codable {
  let screenWidth: CGFloat
  let screenHeight: CGFloat
  let safeAreaTop: CGFloat
  let safeAreaBottom: CGFloat
  let safeAreaLeading: CGFloat
  let safeAreaTrailing: CGFloat
  let interfaceOrientation: String
  let leadingCutoutInset: CGFloat
  let trailingCutoutInset: CGFloat
  let videoContainerFrameInWindow: [CGFloat]
  let safeAreaLayoutFrameInWindow: [CGFloat]
  let videoContainerMatchesSafeAreaLayoutFrame: Bool
  let bottomBarRect: [CGFloat]
  let leadingRailRect: [CGFloat]
  let hudInteractiveRects: [[CGFloat]]
  let popoverRect: [CGFloat]
  let popoverAnchorDirection: String
  let hudWindowLevel: CGFloat
  let mainWindowLevel: CGFloat
  let hudHitTestsMoreButton: Bool
  let hudHitTestsLeadingShortcuts: Bool
  let isReconfiguring: Bool
  let committedDisplayWidth: Int
  let committedDisplayHeight: Int
  let isKeyboardVisible: Bool
  let isSoftKeyboardState: Bool
  let isSystemKeyboardState: Bool
  let isInputFirstResponder: Bool
  let isHUDOverlayVisible: Bool
  let keyboardAvoidanceOffsetY: CGFloat
  let keyboardTopY: CGFloat
  let keyboardEvents: [String]
  let hasTextInputState: Bool
  let textInputFrame: [CGFloat]?
  let textInputEventSequence: UInt64
  let textInputEventKind: String
  let isAutoShowKeyboardEnabled: Bool
  let keyboardAutoShowLastHandledSequence: UInt64?
  let keyboardAutoShowLastDecision: String?
  let activeDesktopMode: String
  let preferredBuiltInDesktopMode: String
  let effectiveVideoScaleMode: String
  let isReconnectBannerVisible: Bool
  let isLaunchErrorCardVisible: Bool
  let showIslandDisconnectConfirm: Bool
  let viewportZoomScale: CGFloat
  let viewportZoomTranslation: [CGFloat]
  let isViewportZoomed: Bool
  let zoomResetPillRect: [CGFloat]
  let hudHitTestsZoomResetPill: Bool
  let lastMappedTapNormalized: [CGFloat]?
  let magnifyEventCount: Int

  static func name(for kind: TextInputEventKind) -> String {
    switch kind {
    case .none: "none"
    case .focus: "focus"
    case .moved: "moved"
    }
  }
}

public struct SessionContainerView: View {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(\.scenePhase) private var scenePhase
  public let session: PinnaceSessionClient
  @Bindable public var settings: AppSettings
  public let trustedStore: TrustedHostStore?
  public let identity: LoadedIdentity?
  public let initialPreviewImage: UIImage?
  public let isSessionPresented: Bool
  public var onPrepareDisconnectCollapse: ((UIImage?, CGRect?) -> Void)? = nil

  @State private var systemColorScheme: ColorScheme = SystemColorSchemeObserverView.currentSystemColorScheme()
  @State private var isKeyboardVisible = false
  @State private var isSystemKeyboardVisible = false
  @State private var keyboardOverlapHeight: CGFloat = 0
  @State private var isLiveVideoLayerRevealed = false
  @State private var isContainerPresentationSettled = false
  @State private var videoDimensions: CGSize = .zero
  @State private var activePopover: SessionBottomPopover = .none
  @State private var isNativeMenuPresented = false
  @State private var controlCenterSubpage: ControlCenterSubpage = .root
  @State private var menuNavState = MenuBarNavigationState()
  @State private var containerScreenSize: CGSize = CGSize(width: 402, height: 874)
  @State private var containerSafeAreaMetrics = SessionSafeAreaMetrics(
    topInset: 62,
    bottomInset: 34,
    leadingInset: 0,
    trailingInset: 0
  )
  @State private var modeToastText: String?
  @State private var modeToastSymbol: String?
  @State private var modeToastTask: Task<Void, Never>?
  @State private var isPointerOverHUD = false
  @State private var bottomBarRect: CGRect = .zero
  @State private var leadingRailRect: CGRect = .zero
  @State private var railInteractiveRects: [CGRect] = []
  @State private var popoverRect: CGRect = .zero
  @State private var viewportZoomScale: CGFloat = 1.0
  @State private var isViewportZoomed = false
  @State private var zoomResetPillRect: CGRect = .zero
  @State private var canvasControllerBox = CanvasControllerBox()
  @State private var drawerControllerBox = DrawerControllerBox()
  @State private var lifecycleBox = SessionLifecycleBox()
  @State private var hudWindowController = SessionHUDOverlayWindowController()
  @State private var showLibrarySheet: Bool
  @State private var librarySheetDetent: PresentationDetent
  @State private var currentDetentStage: DockSheetDetentStage
  @State private var launcherPresentationMode: LauncherPresentationMode
  @State private var hasMountedInitialLauncherForEpoch: UInt64
  @State private var drawerSearchText = ""
  @State private var isLandscapeSearchActive = false
  @State private var suppressDockTap = false
  #if DEBUG
  @State private var dockPanDebugSimBox = DockPanDebugSimBox()
  #endif
  @State private var autoOpenDrawerGate = AutoOpenDrawerGate()
  @State private var keyboardAutoShow = SessionKeyboardAutoShowTrigger()
  @State private var autoKeyboardController = AutoKeyboardFocusController()
  @State private var externalDisplayCoordinator = ExternalDisplayCoordinator.shared
  @State private var isAutoOpenDrawerEnabled = true
  @AppStorage(AppSettings.clipboardSyncEnabledDefaultsKey) private var clipboardSyncEnabled: Bool = true
  @AppStorage(AudioJitterStats.liveOverlayDefaultsKey) private var showAudioDiagnosticsStrip = false
  @AppStorage(StreamQualityPreferences.hudEnabledKey) private var streamQualityHUDEnabled: Bool = false
  @AppStorage(StreamQualityPreferences.remoteCameraEnabledKey) private var remoteCameraEnabled: Bool = false
  @AppStorage(StreamQualityPreferences.remoteCameraPositionKey) private var remoteCameraPositionRaw: String = RemoteCameraPosition.front.rawValue
  @AppStorage("veil.ipad.floatingRailCollapsed") private var isPadFloatingRailCollapsed: Bool = false
  @AppStorage(ExternalDisplayTrackpadHintPolicy.completedOperationsDefaultsKey)
  private var trackpadCompletedOperations: Int = 0
  @State private var trackpadTouchFeedbackController = TrackpadTouchFeedbackController()
  @State private var showClipboardSheet = false
  @State private var showSettingsSheet = false
  @State private var showDiagnosticsSheet = false
  @State private var showMacAuthApprovalSheet = false
  @State private var lastAutoPresentedAuthPromptID: String? = nil
  @State private var isAuthSheetAutoPresented = false
  @State private var showFileTransferSheet = false
  @State private var isSendingReconnectWake = false
  @State private var reconnectWakeFeedback: String? = nil
  @State private var screenshotShareSession: ScreenshotAnnotateSession? = nil
  @State private var showIslandDisconnectConfirm: Bool = false
  @State private var editingIslandShortcutSlot: IslandShortcutSlot? = nil
  @State private var lockKeyboardObserver = KeyboardHeightObserver()
  @State private var dismissLockKeyboardTrigger: Int = 0
  @Namespace private var sessionSheetTransitionNamespace
  private let sessionMoreButtonSourceID = "sessionMoreButtonSource"
  @State private var moreButtonAnchorRect: CGRect = .zero
  @State private var activeLaunchTransition: ActiveLaunchTransitionState? = nil
  @State private var launchTransitionCleanupTask: Task<Void, Never>? = nil
  @State private var launchTransitionSafetyTask: Task<Void, Never>? = nil
  @State private var sessionAppearSettleTask: Task<Void, Never>? = nil
  @State private var isReconnectBannerVisible = false
  @State private var reconnectBannerShownAt: ContinuousClock.Instant? = nil
  @State private var reconnectBannerHideTask: Task<Void, Never>? = nil
  @State private var lastReconnectAttempt: Int = 1
  @State private var lastReconnectReason: String = ""
  @State private var lastReconnectRouteText: String? = nil
  #if DEBUG
  @State private var debugForceReconnectBannerVisible = false
  @State private var debugForceReconnectFailedMessage: String? = nil
  #endif

  public init(
    session: PinnaceSessionClient,
    settings: AppSettings,
    trustedStore: TrustedHostStore? = nil,
    identity: LoadedIdentity? = nil,
    initialPreviewImage: UIImage? = nil,
    isSessionPresented: Bool = true,
    onPrepareDisconnectCollapse: ((UIImage?, CGRect?) -> Void)? = nil
  ) {
    self.session = session
    self.settings = settings
    self.trustedStore = trustedStore
    self.identity = identity
    self.initialPreviewImage = initialPreviewImage
    self.isSessionPresented = isSessionPresented
    self.onPrepareDisconnectCollapse = onPrepareDisconnectCollapse

    let shouldEnterFullScreenLauncher = !session.isInteractivePairingState
      && session.lockedUser == nil
      && !ExternalDisplayCoordinator.shared.shouldOutputToExternalDisplayOnConnect
    self._launcherPresentationMode = State(initialValue: shouldEnterFullScreenLauncher ? .fullScreenEntry : .sessionDrawer)
    self._showLibrarySheet = State(initialValue: shouldEnterFullScreenLauncher)
    self._librarySheetDetent = State(
      initialValue: shouldEnterFullScreenLauncher ? DockSheetDetentStage.largeDetent : DockSheetDetentStage.peekDetent
    )
    self._currentDetentStage = State(initialValue: shouldEnterFullScreenLauncher ? .large : .collapsed)
    self._hasMountedInitialLauncherForEpoch = State(
      initialValue: shouldEnterFullScreenLauncher ? session.currentUserConnectionEpoch : 0
    )
  }

  private var isPad: Bool {
    UIDevice.current.userInterfaceIdiom == .pad
  }

  private var isTrailingDrawerAxis: Bool {
    guard containerScreenSize.width > containerScreenSize.height else { return false }
    if isPad {
      return horizontalSizeClass == .regular || verticalSizeClass == .compact
    }
    return true
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var useRegularSheetLayout: Bool {
    isPad || (horizontalSizeClass == .regular && verticalSizeClass != .compact)
  }

  private var currentInteractionMode: InteractionMode {
    settings.interactionMode(for: session.activeHostKey)
  }

  private var effectiveInteractionMode: InteractionMode {
    externalDisplayCoordinator.isOutputtingToExternalDisplay ? .trackpad : currentInteractionMode
  }

  private var launchErrorInfo: (appName: String, message: String)? {
    if case .failed(_, let displayName, let message) = session.launchState {
      return (displayName, message)
    }
    return nil
  }

  private var isLaunchErrorCardVisible: Bool {
    !showLibrarySheet && launchErrorInfo != nil
  }

  private var isBuiltInFullDesktopActive: Bool {
    !externalDisplayCoordinator.isOutputtingToExternalDisplay
      && (session.activeDesktopMode == .fullDesktop || session.preferredBuiltInDesktopMode == .fullDesktop)
  }

  private var effectiveBuiltInVideoScaleMode: VideoScaleMode {
    BuiltInFullDesktopDisplayPolicy.effectiveVideoScaleMode(
      userScaleMode: settings.videoScaleMode,
      isExternalDisplayOutputting: externalDisplayCoordinator.isOutputtingToExternalDisplay,
      activeDesktopMode: session.activeDesktopMode,
      containerSize: containerScreenSize
    )
  }

  private var builtInSingleAppTargetDisplaySize: DisplaySize {
    let geometry = currentSafeAreaViewportGeometry()
    return settings.defaultDisplayPreset.displaySize(
      screenBounds: geometry.size,
      scale: geometry.scale
    )
  }

  private var builtInFullDesktopTargetDisplaySize: DisplaySize {
    let geometry = currentSafeAreaViewportGeometry()
    return BuiltInFullDesktopDisplayPolicy.targetDisplaySize(
      containerSize: geometry.size,
      scale: geometry.scale,
      isPad: isPad
    )
  }

  private var resolvedBuiltInTargetDisplaySize: DisplaySize {
    session.preferredBuiltInDesktopMode == .fullDesktop
      ? builtInFullDesktopTargetDisplaySize
      : builtInSingleAppTargetDisplaySize
  }

  private var hudInteractiveWindowRects: [CGRect] {
    if !railInteractiveRects.isEmpty {
      return railInteractiveRects
    }
    var rects: [CGRect] = []
    if !bottomBarRect.isEmpty {
      rects.append(bottomBarRect)
    }
    if !leadingRailRect.isEmpty {
      rects.append(leadingRailRect)
    }
    if rects.isEmpty {
      if isPad {
        rects = PadFloatingRailLayout.fallbackInteractiveRects(
          screenSize: containerScreenSize,
          safeAreaTrailing: containerSafeAreaMetrics.trailingInset,
          showsTouchBar: session.hasActiveTouchBar,
          isCollapsed: isPadFloatingRailCollapsed,
          isDrawerPresented: showLibrarySheet,
          isTrailingDrawerAxis: isTrailingDrawerAxis
        )
      } else {
        let cutout = containerSafeAreaMetrics.effectiveLandscapeCutoutInsets
        rects = SessionBottomBarLayout.fallbackInteractiveRects(
          screenSize: containerScreenSize,
          safeAreaBottom: containerSafeAreaMetrics.bottomInset,
          showsTouchBar: session.hasActiveTouchBar,
          leadingCutoutInset: cutout.leading,
          trailingCutoutInset: cutout.trailing,
          isDrawerPresented: showLibrarySheet,
          islandShortcuts: settings.islandShortcuts(for: session.activeHostKey),
          isExternalDisplayTrackpadMode: externalDisplayCoordinator.isOutputtingToExternalDisplay
        )
      }
    }
    return rects
  }

  private var hasAnyModalSheet: Bool {
    showClipboardSheet
      || showSettingsSheet
      || showDiagnosticsSheet
      || showMacAuthApprovalSheet
      || showFileTransferSheet
      || screenshotShareSession != nil
      || showIslandDisconnectConfirm
      || isReconnectBannerVisible
      || isLaunchErrorCardVisible
      || editingIslandShortcutSlot != nil
  }

  private var effectiveKeyboardVisible: Bool {
    isKeyboardVisible || isSystemKeyboardVisible
  }

  private var systemChromePolicy: SessionSystemChromePolicy {
    SessionSystemChromePolicy.resolve(
      isSessionPresented: isSessionPresented,
      isInteractivePairing: session.isInteractivePairingState,
      screenSize: containerScreenSize
    )
  }

  /// Raises the soft keyboard for the host's text-input events.
  ///
  /// The judgement lives in `SessionKeyboardAutoShowPolicy` instead of here, so every new `textInputFocus` raises the
  /// keyboard — the first one, one after a manual dismissal, one for another Mac field, and one for the same field
  /// tapped again once `leaveTextInput` handed focus back.  Gating on `oldState == nil` (the previous behaviour) let
  /// the keyboard open exactly once per screen and never again.
  private func handleTextInputEventForAutoShow() {
    let isOverlayPresented = activePopover != .none
      || showLibrarySheet
      || hasAnyModalSheet
      || isNativeMenuPresented
    let request = SessionKeyboardAutoShowRequest(
      isEnabled: settings.autoShowKeyboardOnTextInput,
      eventKind: session.lastTextInputEventKind,
      hasTextInput: session.textInputState != nil,
      sequence: session.textInputEventSequence,
      lastHandledSequence: keyboardAutoShow.lastHandledSequence,
      isKeyboardVisible: isKeyboardVisible,
      isOverlayPresented: isOverlayPresented
    )
    _ = keyboardAutoShow.handle(request)

    autoKeyboardController.handleTextInputEvent(
      isEnabled: settings.autoShowKeyboardOnTextInput,
      isAppForegroundActive: scenePhase == .active,
      isSessionStreaming: session.isActiveStreamingSession,
      isScreenLocked: session.lockedUser != nil,
      isOverlayPresented: isOverlayPresented,
      isKeyboardVisible: effectiveKeyboardVisible,
      textInputState: session.textInputState,
      eventKind: session.lastTextInputEventKind,
      sequence: session.textInputEventSequence
    )
  }

  private func configureAutoKeyboardCallbacks() {
    autoKeyboardController.onRequestSetKeyboardVisible = { visible in
      if visible, activePopover != .none {
        withAnimation(VeilMotion.control) {
          activePopover = .none
        }
      }
      if isKeyboardVisible != visible {
        isKeyboardVisible = visible
      }
    }
    autoKeyboardController.onRequestHardwareFocusResponder = {
      canvasControllerBox.controller?.ensureHardwareKeyboardFocusIfPossible()
    }
  }

  private func handlePencilBarrelDoubleTap() {
    if externalDisplayCoordinator.isOutputtingToExternalDisplay {
      showModeToast("外接显示器输出期间保持触控板模式", symbol: "display")
      return
    }
    let nextMode = currentInteractionMode.toggled
    settings.setInteractionMode(nextMode, for: session.activeHostKey)
    if let hostKey = session.activeHostKey, !hostKey.isEmpty {
      try? trustedStore?.updateInteractionMode(hostKey: hostKey, mode: nextMode)
    }
    showModeToast("Apple Pencil 双击 · \(nextMode.toastMessage)", symbol: nextMode.symbolName)
  }

  private func syncExternalDisplayDesktopModeIfNeeded() {
    guard session.isActiveStreamingSession, session.supportsFullDesktop else { return }
    if externalDisplayCoordinator.isOutputtingToExternalDisplay {
      let targetSize = externalDisplayCoordinator.externalDisplayPixelSize
      if session.syncDesktopModeForExternalDisplay(
        isOutputtingToExternalDisplay: true,
        targetDisplaySize: targetSize
      ), let targetSize {
        externalDisplayCoordinator.recordRequestedExternalResize(targetSize)
      }
    } else {
      let builtInSize = resolvedBuiltInTargetDisplaySize
      _ = session.syncDesktopModeForExternalDisplay(
        isOutputtingToExternalDisplay: false,
        targetDisplaySize: builtInSize,
        builtInPreferredMode: session.preferredBuiltInDesktopMode
      )
    }
  }

  private func switchBuiltInDesktopMode(to mode: DesktopMode) {
    guard session.isActiveStreamingSession,
          session.supportsFullDesktop,
          !externalDisplayCoordinator.isOutputtingToExternalDisplay
    else { return }
    if session.controller != .you {
      session.takeControl()
    }
    if mode == .fullDesktop {
      if showLibrarySheet {
        closeLibrarySheet()
      }
      let targetSize = builtInFullDesktopTargetDisplaySize
      _ = session.setBuiltInDesktopMode(
        .fullDesktop,
        targetDisplaySize: targetSize,
        isOutputtingToExternalDisplay: false
      )
      showModeToast("已切换为完整桌面", symbol: "desktopcomputer")
    } else {
      let singleSize = builtInSingleAppTargetDisplaySize
      canvasControllerBox.controller?.syncBuiltInViewportBaseline(singleSize)
      _ = session.setBuiltInDesktopMode(
        .singleApp,
        targetDisplaySize: singleSize,
        isOutputtingToExternalDisplay: false
      )
      showModeToast("已切回单窗口", symbol: "macwindow")
    }
  }

  private func handleManualScreenSizeRequest(_ preset: DisplayPreset) {
    let geometry = currentSafeAreaViewportGeometry()
    if isBuiltInFullDesktopActive {
      let targetSize: DisplaySize
      if preset == .matchScreen {
        targetSize = builtInFullDesktopTargetDisplaySize
      } else {
        let raw = preset.displaySize(screenBounds: geometry.size, scale: geometry.scale)
        let longEdge = max(raw.width, raw.height)
        let shortEdge = min(raw.width, raw.height)
        targetSize = ViewportInputCoordinateMapper.evenPixelSize(
          DisplaySize(width: longEdge, height: shortEdge)
        )
      }
      _ = session.setDesktopMode(.fullDesktop, display: targetSize)
      return
    }
    let targetSize = preset.displaySize(screenBounds: geometry.size, scale: geometry.scale)
    if preset == .matchScreen {
      session.requestDisplayModeReconfiguration(to: targetSize, reason: "manualPreset")
    } else {
      session.resizeDisplay(to: targetSize)
    }
  }

  private func configureExternalDisplayRouting(canvas: SessionCanvasViewController?) {
    externalDisplayCoordinator.onRequestExternalDisplaySize = { targetSize in
      guard session.isActiveStreamingSession else { return }
      if session.syncDesktopModeForExternalDisplay(
        isOutputtingToExternalDisplay: true,
        targetDisplaySize: targetSize
      ) {
        externalDisplayCoordinator.recordRequestedExternalResize(targetSize)
        return
      }
      let currentApplied = (session.committedDisplaySize ?? session.displaySize)
        .map(ViewportInputCoordinateMapper.evenPixelSize)
      if let currentApplied,
         !ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: currentApplied, to: targetSize)
      {
        canvasControllerBox.controller?.videoView.resumeAfterBackground(forceKeyframe: true)
      } else {
        externalDisplayCoordinator.recordRequestedExternalResize(targetSize)
        session.requestDisplayModeReconfiguration(
          to: targetSize,
          reason: "sceneDidActivate",
          coalesceWindow: .milliseconds(120)
        )
      }
    }
    externalDisplayCoordinator.onForceRefreshExternalDisplay = { targetSize in
      guard session.isActiveStreamingSession else { return }
      externalDisplayCoordinator.recordRequestedExternalResize(targetSize)
      if session.supportsFullDesktop {
        _ = session.setDesktopMode(.fullDesktop, display: targetSize)
      } else {
        session.resizeDisplay(to: targetSize)
      }
      session.requestKeyframe()
    }
    externalDisplayCoordinator.onRestoreBuiltInDisplaySize = {
      guard session.isActiveStreamingSession else { return }
      let targetSize = resolvedBuiltInTargetDisplaySize
      if session.syncDesktopModeForExternalDisplay(
        isOutputtingToExternalDisplay: false,
        targetDisplaySize: targetSize,
        builtInPreferredMode: session.preferredBuiltInDesktopMode
      ) {
        let currentApplied = (session.committedDisplaySize ?? session.displaySize)
          .map(ViewportInputCoordinateMapper.evenPixelSize)
        if let currentApplied,
           !ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: currentApplied, to: targetSize)
        {
          canvasControllerBox.controller?.videoView.resumeAfterBackground(forceKeyframe: true)
        }
        return
      }
      let currentApplied = (session.committedDisplaySize ?? session.displaySize)
        .map(ViewportInputCoordinateMapper.evenPixelSize)
      if let currentApplied,
         !ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: currentApplied, to: targetSize)
      {
        canvasControllerBox.controller?.videoView.resumeAfterBackground(forceKeyframe: true)
      } else {
        session.requestDisplayModeReconfiguration(
          to: targetSize,
          reason: "sceneDidActivate",
          coalesceWindow: .milliseconds(120)
        )
      }
    }
    externalDisplayCoordinator.updateRemoteSessionContext(
      showsWindow: session.showsWindow,
      hostName: session.hostInfo?.computerName,
      sessionDisplaySize: session.committedDisplaySize ?? session.displaySize,
      desktopMode: session.activeDesktopMode
    )
    let isActiveUnlocked = session.isActiveStreamingSession && session.lockedUser == nil
    if let canvas {
      externalDisplayCoordinator.bindSession(
        canvas: canvas,
        isStreamingAndUnlocked: isActiveUnlocked,
        builtInScaleMode: effectiveBuiltInVideoScaleMode
      )
    } else {
      externalDisplayCoordinator.updateSessionState(
        isStreamingAndUnlocked: isActiveUnlocked,
        builtInScaleMode: effectiveBuiltInVideoScaleMode
      )
    }
    syncExternalDisplayDesktopModeIfNeeded()
  }

  private var activeExcludedHUDRects: [CGRect] {
    guard !effectiveKeyboardVisible else { return [] }
    var rects = hudInteractiveWindowRects
    if activePopover != .none, !popoverRect.isEmpty {
      rects.append(popoverRect)
    }
    return rects
  }

  private var resolvedMoreButtonAnchorRect: CGRect {
    if moreButtonAnchorRect.width > 1, moreButtonAnchorRect.height > 1 {
      return moreButtonAnchorRect
    }
    let width = containerScreenSize.width > 0 ? containerScreenSize.width : 402
    let height = containerScreenSize.height > 0 ? containerScreenSize.height : 874
    if isPad {
      return PadFloatingRailLayout.moreButtonFrame(
        in: CGSize(width: width, height: height),
        safeAreaTrailing: containerSafeAreaMetrics.trailingInset,
        showsTouchBar: session.hasActiveTouchBar,
        isDrawerPresented: showLibrarySheet,
        isTrailingDrawerAxis: isTrailingDrawerAxis
      )
    }
    if width > height {
      let cutout = containerSafeAreaMetrics.effectiveLandscapeCutoutInsets
      let rail = SessionBottomBarLayout.rightRailGeometry(
        screenHeight: height,
        showsTouchBar: session.hasActiveTouchBar,
        trailingCutoutInset: cutout.trailing,
        isDrawerPresented: showLibrarySheet
      )
      return rail.buttonFrame(
        at: max(0, rail.buttonCount - 1),
        inScreenWidth: width,
        isLeading: false
      )
    } else {
      let dockContainerWidth = SessionBottomBarLayout.effectiveDockContainerWidth(
        screenWidth: width,
        screenHeight: height,
        safeAreaLeading: containerSafeAreaMetrics.leadingInset,
        safeAreaTrailing: containerSafeAreaMetrics.trailingInset
      )
      let innerWidth = max(180, dockContainerWidth - SessionBottomBarLayout.horizontalMargin * 2)
      let bottomPad = SessionBottomBarLayout.bottomPaddingFromScreenEdge(
        safeAreaBottom: containerSafeAreaMetrics.bottomInset,
        isLandscape: false
      )
      let diameter = SessionBottomBarLayout.moreButtonDiameter
      let containerLeadingX = (width - innerWidth) * 0.5
      return CGRect(
        x: containerLeadingX + innerWidth - diameter,
        y: height - bottomPad - diameter,
        width: diameter,
        height: diameter
      )
    }
  }

  public var body: some View {
    attachSheetAndAlertModifiers(
      to: attachDesktopAndAudioObservers(
        to: attachInputAndDisplayObservers(
          to: attachCoreSessionLifecycleObservers(
            to: sessionRootZStack
          )
        )
      )
    )
  }

  private var sessionRootZStack: some View {
    let isStreaming = session.isActiveStreamingSession || session.receivedVideoFrames > 0
    let isInteractivePairing = session.isInteractivePairingState
    let reservedBottomHeight = SessionBottomBarLayout.reservedBottomViewportHeight(
      screenSize: containerScreenSize,
      safeAreaBottom: containerSafeAreaMetrics.bottomInset
    )
    let shouldPreMountCanvas: Bool = {
      if isStreaming { return true }
      if externalDisplayCoordinator.isOutputtingToExternalDisplay { return true }
      if isReconnectBannerVisible || session.isAutoReconnecting { return true }
      switch session.state {
      case .startingSession, .reconnecting: return true
      default: return false
      }
    }()

    return ZStack {
      // Session background outside safe-area video container is strictly solid black.
      GeometryReader { fullProxy in
        ZStack {
          Color.black
            .onAppear {
              if fullProxy.size.width > 0, fullProxy.size.height > 0 {
                containerScreenSize = fullProxy.size
              }
              let fallback = SessionSafeAreaMetrics.currentWindowFallback()
              if fallback != containerSafeAreaMetrics {
                containerSafeAreaMetrics = fallback
              }
            }
            .onChange(of: fullProxy.size) { oldSize, fullSize in
              if fullSize.width > 0, fullSize.height > 0 {
                containerScreenSize = fullSize
                if abs(oldSize.width - fullSize.width) > 1 || abs(oldSize.height - fullSize.height) > 1 {
                  moreButtonAnchorRect = .zero
                }
              }
              let fallback = SessionSafeAreaMetrics.currentWindowFallback()
              if fallback.topInset > 0 || fallback.bottomInset > 0 || fallback.leadingInset > 0 || fallback.trailingInset > 0 || fallback.interfaceOrientation != containerSafeAreaMetrics.interfaceOrientation {
                containerSafeAreaMetrics = fallback
              }
            }

          HostWindowMetricsObserverRepresentable { windowSize, metrics in
            if windowSize.width > 10, windowSize.height > 10 {
              if abs(containerScreenSize.width - windowSize.width) > 0.5 || abs(containerScreenSize.height - windowSize.height) > 0.5 {
                containerScreenSize = windowSize
                moreButtonAnchorRect = .zero
              }
            }
            if containerSafeAreaMetrics != metrics {
              containerSafeAreaMetrics = metrics
            }
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
      }
      .ignoresSafeArea()

      ZStack {
        if shouldPreMountCanvas {
          SessionCanvasRepresentable(
            session: session,
            isKeyboardVisible: $isKeyboardVisible,
            videoDimensions: $videoDimensions,
            interactionMode: effectiveInteractionMode,
            activeDesktopMode: session.activeDesktopMode,
            videoScaleMode: effectiveBuiltInVideoScaleMode,
            isTrackpadPointerHidden: settings.isTrackpadPointerHidden,
            reservedBottomViewportHeight: 0,
            enforceLandscapeSideSafeArea: !isPad,
            autoReserveBottomDockHeight: true,
            shouldAutoMatchViewportSize: !externalDisplayCoordinator.isOutputtingToExternalDisplay
              && !isBuiltInFullDesktopActive
              && settings.defaultDisplayPreset == .matchScreen,
            hidesLandscapeSystemChrome: systemChromePolicy.hidesStatusBar,
            isDrawerPresented: showLibrarySheet,
            isOverlayPresented: activePopover != .none || hasAnyModalSheet || isNativeMenuPresented,
            isScreenLocked: session.lockedUser != nil,
            isReconfiguring: session.isTransitionMaskVisible || session.isReconfiguring,
            isLaunchTransitionMask: session.isLaunchTransitionMaskActive,
            suppressLaunchVisualMask: activeLaunchTransition != nil,
            isAutoShowKeyboardEnabled: settings.autoShowKeyboardOnTextInput,
            isHardwareKeyboardConnected: autoKeyboardController.isHardwareKeyboardConnected,
            isStylusPressureEnabled: session.supportsStylusPressure,
            isNaturalScrollingEnabled: settings.isNaturalScrollingEnabled,
            trackpadSensitivity: settings.trackpadSensitivity,
            touchFeedbackController: trackpadTouchFeedbackController,
            remoteCursorShape: session.remoteCursorShape.map(MacCursorShape.init(protocolShape:)),
            resizeMaskContent: session.resizeMaskPresentationContent,
            excludedHUDRects: activeExcludedHUDRects,
            isPointerOverHUD: isPointerOverHUD,
            textInputState: session.textInputState,
            textInputEventSequence: session.textInputEventSequence,
            textInputEventKind: session.lastTextInputEventKind,
            onToggleHUD: {
              withAnimation(VeilMotion.dismiss) {
                activePopover = .none
              }
            },
            onCanvasTap: {
              if activePopover != .none {
                withAnimation(VeilMotion.dismiss) {
                  activePopover = .none
                }
              }
            },
            onManualKeyboardDismissed: {
              autoKeyboardController.noteManualKeyboardDismiss(currentFocusState: session.textInputState)
            },
            onUserCanvasTap: { _ in
              autoKeyboardController.noteUserCanvasTap()
            },
            onPencilBarrelDoubleTap: { _ in
              handlePencilBarrelDoubleTap()
            },
            onSystemKeyboardVisibilityChanged: { visible in
              if isSystemKeyboardVisible != visible {
                isSystemKeyboardVisible = visible
              }
            },
            onKeyboardOverlapHeightChanged: { overlapHeight in
              if abs(keyboardOverlapHeight - overlapHeight) > 0.5 {
                keyboardOverlapHeight = overlapHeight
              }
            },
            onViewportPixelSizeChangedWithReason: { pixelSize, reason in
              handleViewportPixelSizeChanged(pixelSize, reason: reason)
            },
            onLayoutEnvironmentChanged: { metrics in
              if containerSafeAreaMetrics != metrics {
                containerSafeAreaMetrics = metrics
              }
            },
            onWillTransitionSize: { targetSize in
              handleSessionWillTransition(to: targetSize)
            },
            onExternalTrackpadOperationCompleted: {
              if trackpadCompletedOperations < ExternalDisplayTrackpadHintPolicy.autoHideThreshold {
                trackpadCompletedOperations += 1
              }
            },
            onUnsupportedSystemGestureHint: { message in
              showModeToast(message, symbol: "bell.slash")
            },
            onViewportZoomChanged: { scale, zoomed in
              if abs(viewportZoomScale - scale) > 0.01 {
                viewportZoomScale = scale
              }
              if isViewportZoomed != zoomed {
                isViewportZoomed = zoomed
                if !zoomed {
                  zoomResetPillRect = .zero
                }
              }
            },
            onControllerReady: { vc in
              canvasControllerBox.controller = vc
              lifecycleBox.attach(session: session, canvas: vc)
              configureAutoKeyboardCallbacks()
              configureExternalDisplayRouting(canvas: vc)
              let axis: DrawerAxis = isTrailingDrawerAxis ? .trailing : .bottom
              let initialProgress: CGFloat = if !showLibrarySheet {
                0
              } else if axis == .trailing {
                1
              } else {
                currentDetentStage.nominalSheetFraction
              }
              applyLiveDrawerBackdrop(axis: axis, progress: initialProgress)
            }
          )
          .ignoresSafeArea()
          .opacity((isStreaming || externalDisplayCoordinator.isOutputtingToExternalDisplay || isReconnectBannerVisible) && !(launcherPresentationMode == .fullScreenEntry && showLibrarySheet) ? 1 : 0)
          .allowsHitTesting((isStreaming || externalDisplayCoordinator.isOutputtingToExternalDisplay) && session.lockedUser == nil && activePopover == .none && !showLibrarySheet && !hasAnyModalSheet)
          .zIndex(0)
        }

        if !isInteractivePairing,
           !isLiveVideoLayerRevealed,
           !(launcherPresentationMode == .fullScreenEntry && showLibrarySheet),
           !externalDisplayCoordinator.isOutputtingToExternalDisplay,
           let bridgeImage = session.initialVideoFrameImage
        {
          let isLandscapeNow = containerScreenSize.width > containerScreenSize.height
          let cutout = containerSafeAreaMetrics.effectiveLandscapeCutoutInsets
          let leadingPad = (!isPad && isLandscapeNow) ? SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutout.leading) : 0
          let trailingPad = (!isPad && isLandscapeNow)
            ? SessionBottomBarLayout.landscapeTrailingReservedWidth(
              forTrailingCutoutInset: cutout.trailing,
              screenHeight: containerScreenSize.height
            )
            : 0
          GeometryReader { proxy in
            Group {
              switch effectiveBuiltInVideoScaleMode {
              case .aspectFill:
                Image(uiImage: bridgeImage)
                  .resizable()
                  .scaledToFill()
                  .frame(width: proxy.size.width, height: proxy.size.height)
                  .clipped()
              case .aspectFit:
                Image(uiImage: bridgeImage)
                  .resizable()
                  .scaledToFit()
                  .frame(width: proxy.size.width, height: proxy.size.height)
              }
            }
          }
          .padding(.leading, leadingPad)
          .padding(.trailing, trailingPad)
          .padding(.bottom, reservedBottomHeight)
          .allowsHitTesting(false)
          .transition(.opacity)
        }

        if isStreaming,
           !session.showsWindow,
           session.activeDesktopMode != .fullDesktop,
           session.hasNoDisplayableWindowAfterClose,
           !session.isTransitionMaskVisible,
           !session.isReconfiguring,
           session.lockedUser == nil,
           !(launcherPresentationMode == .fullScreenEntry && showLibrarySheet),
           !externalDisplayCoordinator.isOutputtingToExternalDisplay
        {
          let isLandscapeNow = containerScreenSize.width > containerScreenSize.height
          let cutout = containerSafeAreaMetrics.effectiveLandscapeCutoutInsets
          let leadingPad = (!isPad && isLandscapeNow) ? SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutout.leading) : 0
          let trailingPad = (!isPad && isLandscapeNow)
            ? SessionBottomBarLayout.landscapeTrailingReservedWidth(
              forTrailingCutoutInset: cutout.trailing,
              screenHeight: containerScreenSize.height
            )
            : 0
          noDisplayableWindowMaskOverlay
            .padding(.leading, leadingPad)
            .padding(.trailing, trailingPad)
            .padding(.bottom, reservedBottomHeight)
            .allowsHitTesting(false)
            .transition(.opacity)
        }

        if (isStreaming || externalDisplayCoordinator.isOutputtingToExternalDisplay),
           session.lockedUser == nil,
           !(launcherPresentationMode == .fullScreenEntry && showLibrarySheet),
           externalDisplayCoordinator.isExternalDisplayConnected
        {
          ExternalDisplayTrackpadDeckHostView(
            session: session,
            coordinator: externalDisplayCoordinator,
            containerSize: containerScreenSize,
            safeAreaMetrics: containerSafeAreaMetrics,
            reservedBottomHeight: reservedBottomHeight,
            isKeyboardVisible: effectiveKeyboardVisible,
            keyboardOverlapHeight: keyboardOverlapHeight,
            isDrawerPresented: showLibrarySheet,
            hasActivePopover: activePopover != .none || hasAnyModalSheet,
            touchFeedbackController: trackpadTouchFeedbackController,
            onOpenDiagnostics: {
              if activePopover != .none {
                activePopover = .none
              }
              if showLibrarySheet {
                showLibrarySheet = false
              }
              showDiagnosticsSheet = true
            },
            onToggleKeyboard: {
              if activePopover != .none {
                activePopover = .none
              }
              if effectiveKeyboardVisible {
                isKeyboardVisible = false
                canvasControllerBox.controller?.setSoftKeyboardVisible(false)
              } else {
                isKeyboardVisible = true
              }
            },
            onOpenAppLibrary: {
              if activePopover != .none {
                activePopover = .none
              }
              if showLibrarySheet {
                closeLibrarySheet()
              } else {
                openLibrarySheet(detent: DockSheetDetentStage.peekDetent)
              }
            }
          )
          .ignoresSafeArea()
          .allowsHitTesting(activePopover == .none && !showLibrarySheet && !hasAnyModalSheet)
          .zIndex(2)
        }

        let isHUDOverlayVisible = SessionBottomBarLayout.isSessionBottomBarVisible(
          isStreaming: isStreaming,
          isPresentationSettled: isContainerPresentationSettled,
          isScreenLocked: session.lockedUser != nil,
          hasModalSheet: hasAnyModalSheet,
          isLibraryDrawerPresented: showLibrarySheet,
          isKeyboardVisible: effectiveKeyboardVisible,
          isLandscape: isTrailingDrawerAxis
        )

        let isLandscapeContainer = containerScreenSize.width > containerScreenSize.height
        let isLandscapeTrailingEdgePanEnabled = !isPad
          && isLandscapeContainer
          && activePopover == .none
          && !isNativeMenuPresented
          && !hasAnyModalSheet
          && launcherPresentationMode != .fullScreenEntry
          && !showLibrarySheet
        let isPadWindowEdgeTrailingPanEnabled = isPad
          && isTrailingDrawerAxis
          && activePopover == .none
          && !isNativeMenuPresented
          && !hasAnyModalSheet
          && launcherPresentationMode != .fullScreenEntry
          && !showLibrarySheet
        let landscapeTrailingTriggerWidth: CGFloat = min(56, max(44, containerScreenSize.width * 0.08))
        let landscapeTrailingEdgeTriggerRect: CGRect = isLandscapeTrailingEdgePanEnabled
          ? CGRect(
              x: max(0, containerScreenSize.width - landscapeTrailingTriggerWidth),
              y: 0,
              width: min(landscapeTrailingTriggerWidth, containerScreenSize.width),
              height: containerScreenSize.height
            )
          : .zero
        let landscapeTrailingRailHitRects: [CGRect] = isLandscapeTrailingEdgePanEnabled
          ? hudInteractiveWindowRects.filter {
            $0.midX > containerScreenSize.width * 0.5
              && (zoomResetPillRect.isEmpty || !Self.rectsApproximatelyEqual($0, zoomResetPillRect))
          }
          : []
        let portraitDockPanHitRects: [CGRect] = hudInteractiveWindowRects.filter {
          zoomResetPillRect.isEmpty || !Self.rectsApproximatelyEqual($0, zoomResetPillRect)
        }

        let isAnyDrawerDragActive = drawerControllerBox.isDockInteractiveDragActive
          || drawerControllerBox.isTrailingEdgeDragActive
          || (drawerControllerBox.controller?.isAnyInteractiveDragActiveForHUD ?? false)

        SessionHUDOverlayWindowBridge(
          controller: hudWindowController,
          isVisible: isHUDOverlayVisible,
          hasActivePopover: activePopover != .none || isNativeMenuPresented || hasAnyModalSheet,
          interactiveRects: hudInteractiveWindowRects,
          portraitDockPanHitRects: portraitDockPanHitRects,
          hidesLandscapeSystemChrome: systemChromePolicy.hidesStatusBar,
          isDrawerDragging: isAnyDrawerDragActive,
          isPortraitDockPanEnabled: !isPad
            && containerScreenSize.width < containerScreenSize.height
            && activePopover == .none
            && !isNativeMenuPresented
            && !hasAnyModalSheet
            && launcherPresentationMode != .fullScreenEntry
            && !showLibrarySheet,
          onDockPanBegan: { handleDockPanBegan() },
          onDockPanChanged: { handleDockPanChanged($0) },
          onDockPanEnded: { tY, vY in handleDockPanEnded(translationY: tY, velocityY: vY) },
          isLandscapeTrailingEdgePanEnabled: isLandscapeTrailingEdgePanEnabled,
          isPadWindowEdgeTrailingPanEnabled: isPadWindowEdgeTrailingPanEnabled,
          trailingEdgeTriggerRect: landscapeTrailingEdgeTriggerRect,
          trailingRailPanHitRects: landscapeTrailingRailHitRects,
          onTrailingEdgePanBegan: { handleTrailingEdgePanBegan() },
          onTrailingEdgePanChanged: { handleTrailingEdgePanChanged($0) },
          onTrailingEdgePanEnded: { tX, vX in handleTrailingEdgePanEnded(translationX: tX, velocityX: vX) },
          content: topMostSessionHUDOverlayContent
        )
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .onChange(of: isHUDOverlayVisible) { _, visible in
          if !visible {
            railInteractiveRects = []
            bottomBarRect = .zero
            leadingRailRect = .zero
            popoverRect = .zero
            moreButtonAnchorRect = .zero
            if isNativeMenuPresented {
              isNativeMenuPresented = false
            }
          }
        }

        // M5-12 Item 3: Center-lower system UIVisualEffectView + UIActivityIndicatorView post-menu-action loading HUD
        VStack {
          Spacer(minLength: 0)
          SystemMenuActionLoadingHUDRepresentable(phase: session.menuActionLoadingPhase)
            .frame(width: 180, height: 76)
            .padding(.bottom, max(96, reservedBottomHeight + 48))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)

        let shouldShowQualityHUD = streamQualityHUDEnabled
          && isStreaming
          && session.lockedUser == nil
          && !showLibrarySheet
          && activePopover == .none
          && !hasAnyModalSheet
          && !effectiveKeyboardVisible
          && !session.isTransitionMaskVisible
          && !session.isReconfiguring
          && activeLaunchTransition == nil

        if shouldShowQualityHUD {
          let isLandscapeNow = containerScreenSize.width > containerScreenSize.height
          let cutout = containerSafeAreaMetrics.effectiveLandscapeCutoutInsets
          let trailingPad: CGFloat = if isPad {
            isPadFloatingRailCollapsed
              ? max(16, containerSafeAreaMetrics.trailingInset + 16)
              : PadFloatingRailLayout.popoverTrailingInset(safeAreaTrailing: containerSafeAreaMetrics.trailingInset)
          } else {
            isLandscapeNow
              ? SessionBottomBarLayout.landscapeTrailingReservedWidth(
                forTrailingCutoutInset: cutout.trailing,
                screenHeight: containerScreenSize.height
              ) + 10
              : max(12, containerSafeAreaMetrics.trailingInset + 12)
          }
          let isExternalTopBarVisible = externalDisplayCoordinator.isExternalDisplayConnected
            && isStreaming
            && session.lockedUser == nil
            && !showLibrarySheet
            && activePopover == .none
            && !hasAnyModalSheet
          let extraTopOffset: CGFloat = isExternalTopBarVisible ? 42 : 0
          let topPad: CGFloat = (isLandscapeNow
            ? max(10, containerSafeAreaMetrics.topInset + 6)
            : max(8, containerSafeAreaMetrics.topInset + 4)) + extraTopOffset

          VStack {
            HStack {
              Spacer(minLength: 0)
              StreamQualityHUDView(monitor: session.streamQualityMonitor)
            }
            .padding(.top, topPad)
            .padding(.trailing, trailingPad)
            Spacer(minLength: 0)
          }
          .animation(isPadFloatingRailCollapsed ? VeilMotion.dismiss : VeilMotion.control, value: isPadFloatingRailCollapsed)
          .allowsHitTesting(false)
          .transition(.opacity)
        }

        #if DEBUG
        if (session.isMaskDebugBadgeVisible || session.debugPinMaskBadge),
           let record = session.lastMaskHideRecord
        {
          VStack {
            HStack {
              Text(record.maskLogLine)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(red: 0.56, green: 0.96, blue: 0.68))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.76), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.20), lineWidth: 0.75))
                .accessibilityIdentifier("debugMaskHideBadge")
              Spacer(minLength: 0)
            }
            .padding(.top, max(12, containerSafeAreaMetrics.topInset + 4))
            .padding(.leading, max(14, containerSafeAreaMetrics.leadingInset + 12))
            Spacer(minLength: 0)
          }
          .allowsHitTesting(false)
          .transition(.opacity)
        }
        #endif

        if let launchTransition = activeLaunchTransition {
          WindowLaunchTransitionOverlay(
            transition: launchTransition,
            stageSize: containerScreenSize,
            safeAreaMetrics: containerSafeAreaMetrics
          )
          .ignoresSafeArea()
          .allowsHitTesting(launchTransition.opacity > 0.5)
          .zIndex(3)
        }

        if !isStreaming, isInteractivePairing {
          PairingSheetView(session: session)
            .transition(.opacity.combined(with: .scale(0.96)))
        }
      }
      .coordinateSpace(name: "sessionCanvas")
      .ignoresSafeArea(.keyboard, edges: .bottom)
      .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets in
        let orientation = SessionSafeAreaMetrics.currentInterfaceOrientation()
        if insets.top > 0 || insets.bottom > 0 || insets.leading > 0 || insets.trailing > 0 {
          let nextMetrics = SessionSafeAreaMetrics(edgeInsets: insets, interfaceOrientation: orientation)
          if containerSafeAreaMetrics != nextMetrics {
            containerSafeAreaMetrics = nextMetrics
          }
        } else {
          let fallback = SessionSafeAreaMetrics.currentWindowFallback()
          if fallback.topInset > 0 || fallback.bottomInset > 0 || fallback.leadingInset > 0 || fallback.trailingInset > 0 {
            if containerSafeAreaMetrics != fallback {
              containerSafeAreaMetrics = fallback
            }
          } else if fallback.interfaceOrientation != containerSafeAreaMetrics.interfaceOrientation {
            containerSafeAreaMetrics = fallback
          }
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
        let fallback = SessionSafeAreaMetrics.currentWindowFallback()
        if fallback != containerSafeAreaMetrics {
          containerSafeAreaMetrics = fallback
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
        let fallback = SessionSafeAreaMetrics.currentWindowFallback()
        if fallback != containerSafeAreaMetrics {
          containerSafeAreaMetrics = fallback
        }
        reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: true)
      }

      if let lockedUser = session.lockedUser,
         session.isActiveStreamingSession,
         activePopover == .none,
         !isInteractivePairing
      {
        let isDark = systemColorScheme == .dark
        let safeAreaBottom = max(containerSafeAreaMetrics.bottomInset, SessionSafeAreaMetrics.currentWindowFallback().bottomInset)
        let isCompactLandscapeCard = VeilBottomCardLayout.isCompactLandscape(
          containerSize: containerScreenSize,
          verticalSizeClass: verticalSizeClass
        )
        let cornerRadius = VeilBottomCardLayout.cornerRadius(
          containerSize: containerScreenSize,
          safeAreaBottom: safeAreaBottom,
          isRegularWidth: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscapeCard
        )
        let horizontalOuterPad = VeilBottomCardLayout.horizontalOuterPadding(
          containerSize: containerScreenSize,
          isRegularWidth: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscapeCard
        )
        let cardMaxWidth = VeilBottomCardLayout.cardMaxWidth(
          containerSize: containerScreenSize,
          isRegularWidth: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscapeCard
        )
        let keyboardHeight = lockKeyboardObserver.keyboardHeight
        let restingBottomOuterPad = VeilBottomCardLayout.bottomOuterPadding(
          keyboardHeight: 0,
          safeAreaBottom: safeAreaBottom
        )
        let activeBottomOuterPad = VeilBottomCardLayout.bottomOuterPadding(
          keyboardHeight: keyboardHeight,
          safeAreaBottom: safeAreaBottom
        )
        let keyboardLiftOffset = max(0, activeBottomOuterPad - restingBottomOuterPad)
        let topInnerPad = VeilBottomCardLayout.topInnerPadding(
          isCompactLandscape: isCompactLandscapeCard,
          keyboardHeight: keyboardHeight
        )
        let bottomInnerPad = VeilBottomCardLayout.bottomInnerPadding(
          keyboardHeight: keyboardHeight,
          safeAreaBottom: safeAreaBottom,
          isCompactLandscape: isCompactLandscapeCard
        )

        ZStack(alignment: .bottom) {
          Color.black.opacity(0.28)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
              dismissLockKeyboardTrigger &+= 1
              UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }

          VeilBottomCardShell(
            isDark: isDark,
            cornerRadius: cornerRadius,
            maxWidth: cardMaxWidth,
            horizontalOuterPadding: horizontalOuterPad,
            bottomOuterPadding: restingBottomOuterPad,
            keyboardLiftOffset: keyboardLiftOffset,
            topInnerPadding: topInnerPad,
            horizontalInnerPadding: isCompactLandscapeCard ? 18 : 20,
            bottomInnerPadding: bottomInnerPad
          ) {
            LockScreenUnlockCardContent(
              session: session,
              user: lockedUser,
              fallbackHostName: session.hostInfo?.computerName ?? "Mac",
              hostKey: session.activeHostKey ?? "",
              isDark: isDark,
              isCompactLandscape: isCompactLandscapeCard,
              isKeyboardVisible: keyboardHeight > 0,
              isActiveContext: isSessionPresented && session.isActiveStreamingSession && session.lockedUser != nil,
              dismissKeyboardTrigger: dismissLockKeyboardTrigger,
              cancelTitle: "断开",
              cancelAccessibilityIdentifier: "lockScreenDisconnectButton"
            ) {
              lockKeyboardObserver.reset()
              triggerDisconnectCollapseIfNeeded()
              session.disconnect()
            }
          }
        }
        .ignoresSafeArea()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .zIndex(5)
      }

      if isReconnectBannerVisible && session.lockedUser == nil {
        let isDark = systemColorScheme == .dark
        let canWakeHost = session.activeTrustedHost?.hasValidMACAddress == true
        let hostDisplayName = session.activeTrustedHost?.displayName ?? session.hostInfo?.computerName ?? "Mac"
        let cardPreviewImage: UIImage? = session.initialVideoFrameImage
          ?? initialPreviewImage
          ?? session.activeHostKey.flatMap { key in
            trustedStore?.loadPreview(for: key).flatMap(UIImage.init(data:))
          }
        let resolvedRouteText = ConnectionRouteDescriptor.resolve(
          routeSource: session.routeSource,
          pathKind: session.pathKind,
          peerIP: session.activePeerIP,
          endpointHost: session.activeEndpoint?.host ?? session.currentDialingEndpoint?.host,
          fallbackHost: session.activeTrustedHost?.addresses.first?.host
        )?.displayText ?? lastReconnectRouteText
        let failedMessage: String? = {
          #if DEBUG
          if let forced = debugForceReconnectFailedMessage {
            return forced
          }
          #endif
          if case .failed(let message) = session.state {
            return message
          }
          return nil
        }()
        let statusText: String = switch session.dialPhase {
        case .racingDirect:
          "正在第 \(lastReconnectAttempt) 次并行重连…"
        case .dialingCloudflare:
          "正在第 \(lastReconnectAttempt) 次经 Cloudflare 重连…"
        case .dialingTailnetRelay:
          "正在第 \(lastReconnectAttempt) 次经 Tailscale 中继重连…"
        default:
          "正在第 \(lastReconnectAttempt) 次重连…"
        }
        let onDisconnectAction: () -> Void = {
          #if DEBUG
          debugForceReconnectBannerVisible = false
          debugForceReconnectFailedMessage = nil
          #endif
          isReconnectBannerVisible = false
          reconnectWakeFeedback = nil
          triggerDisconnectCollapseIfNeeded()
          session.disconnect()
        }
        let onWakeAction: () -> Void = {
          Task { await sendWakeFromReconnectBanner() }
        }
        let cardMode: ConnectionBottomCardContent.Mode = if let failedMessage {
          .sessionFailed(
            message: failedMessage,
            canWakeHost: canWakeHost,
            isSendingWake: isSendingReconnectWake,
            wakeFeedback: reconnectWakeFeedback,
            onRetryNow: {
              HapticFeedback.shared.impact(.light)
              #if DEBUG
              debugForceReconnectFailedMessage = nil
              #endif
              session.retryFromMidSessionFailure()
            },
            onWake: onWakeAction,
            onDisconnect: onDisconnectAction
          )
        } else {
          .sessionReconnecting(
            statusText: statusText,
            reasonDetail: lastReconnectReason,
            recovery: session.recoveryState,
            canWakeHost: canWakeHost,
            isSendingWake: isSendingReconnectWake,
            wakeFeedback: reconnectWakeFeedback,
            onRetryNow: {
              HapticFeedback.shared.impact(.light)
              session.triggerImmediateRecoveryProbe()
            },
            onWake: onWakeAction,
            onDisconnect: onDisconnectAction
          )
        }

        VeilBottomCardModalOverlay(
          isDark: isDark,
          accessibilityIdentifier: "reconnectingBottomCard"
        ) { isCompactLandscapeCard in
          ConnectionBottomCardContent(
            hostName: hostDisplayName,
            previewImage: cardPreviewImage,
            fallbackBadge: failedMessage == nil ? .reconnecting : .failed,
            routeText: resolvedRouteText,
            mode: cardMode,
            isDark: isDark,
            isCompactLandscape: isCompactLandscapeCard
          )
        }
        .zIndex(6)
      } else if showIslandDisconnectConfirm {
        VeilBottomCardModalOverlay(
          isDark: true,
          accessibilityIdentifier: "disconnectConfirmBottomCard",
          onDismissBackdrop: {
            withAnimation(VeilMotion.emphasis) {
              showIslandDisconnectConfirm = false
            }
          }
        ) { isCompactLandscapeCard in
          VeilActionBottomCardContent(
            symbolName: "power",
            symbolTint: VeilSurface.errorRed,
            title: "断开与「\(session.hostInfo?.computerName ?? "Mac")」的连接？",
            message: "断开后将返回设备列表，随时可重新连接。",
            actions: [
              VeilBottomCardAction(
                title: "断开连接",
                role: .destructive,
                accessibilityIdentifier: "confirmDisconnectButton"
              ) {
                showIslandDisconnectConfirm = false
                triggerDisconnectCollapseIfNeeded()
                session.disconnect()
              },
              VeilBottomCardAction(
                title: "取消",
                role: .cancel,
                accessibilityIdentifier: "cancelDisconnectButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  showIslandDisconnectConfirm = false
                }
              },
            ],
            isDark: true,
            isCompactLandscape: isCompactLandscapeCard
          )
        }
        .zIndex(6)
      } else if isLaunchErrorCardVisible, let info = launchErrorInfo {
        let launchActions: [VeilBottomCardAction] = {
          var list: [VeilBottomCardAction] = []
          if session.controller != .you {
            list.append(
              VeilBottomCardAction(
                title: "接管控制权",
                role: .primary,
                accessibilityIdentifier: "launchErrorTakeControlButton"
              ) {
                session.takeControl()
                session.clearLaunchError()
              }
            )
          }
          list.append(
            VeilBottomCardAction(
              title: "打开资源库",
              role: session.controller == .you ? .primary : .secondary,
              accessibilityIdentifier: "launchErrorOpenLibraryButton"
            ) {
              session.clearLaunchError()
              openLibrarySheet(detent: .fraction(0.45))
            }
          )
          list.append(
            VeilBottomCardAction(
              title: "关闭",
              role: .cancel,
              accessibilityIdentifier: "launchErrorDismissButton"
            ) {
              session.clearLaunchError()
            }
          )
          return list
        }()

        VeilBottomCardModalOverlay(
          isDark: true,
          accessibilityIdentifier: "launchErrorBottomCard",
          onDismissBackdrop: {
            session.clearLaunchError()
          }
        ) { isCompactLandscapeCard in
          VeilActionBottomCardContent(
            symbolName: "exclamationmark.triangle",
            symbolTint: Color.orange,
            title: "无法打开 \(info.appName)",
            message: info.message,
            actions: launchActions,
            isDark: true,
            isCompactLandscape: isCompactLandscapeCard
          )
        }
        .zIndex(6)
      }

      if !isInteractivePairing {
        UnifiedDrawerPresentationHost(
          session: session,
          isPresented: $showLibrarySheet,
          selectedDetent: $librarySheetDetent,
          containerSize: containerScreenSize,
          safeAreaMetrics: containerSafeAreaMetrics,
          settings: settings,
          isKeyboardVisible: $isKeyboardVisible,
          videoDimensions: videoDimensions,
          toastMessage: modeToastText,
          toastSymbol: modeToastSymbol ?? currentInteractionMode.symbolName,
          presentationMode: launcherPresentationMode,
          onSwitchInteractionMode: { switchInteractionMode(to: $0) },
          onOpenClipboard: {
            showLibrarySheet = false
            showClipboardSheet = true
          },
          onOpenSettings: {
            showLibrarySheet = false
            showSettingsSheet = true
          },
          onRequestScreenSize: { preset in
            handleManualScreenSizeRequest(preset)
          },
          isExternalDisplayOutputting: externalDisplayCoordinator.isOutputtingToExternalDisplay,
          onSwitchBuiltInDesktopMode: { mode in
            switchBuiltInDesktopMode(to: mode)
          },
          onWillDisconnect: {
            triggerDisconnectCollapseIfNeeded()
          },
          onLaunchTransitionIntent: { intent in
            startWindowLaunchTransition(intent)
          },
          onMoreButtonRectChanged: { rect in
            if !Self.rectsApproximatelyEqual(moreButtonAnchorRect, rect) {
              moreButtonAnchorRect = rect
            }
          },
          onBackdropChanged: { axis, progress, animated in
            applyLiveDrawerBackdrop(axis: axis, progress: progress, animated: animated)
          },
          onExternalDockDragSettled: { targetStage in
            handleExternalDockDragSettled(targetStage)
          },
          onExternalTrailingDragSettled: { isOpen in
            handleExternalTrailingDragSettled(isOpen: isOpen)
          },
          onTrailingInteractiveHUDAlphaChanged: { alpha, animated in
            hudWindowController.setDockFadeAlpha(alpha, animated: animated)
          },
          onControllerReady: { controller in
            drawerControllerBox.controller = controller
          },
          externalSearchText: $drawerSearchText,
          externalIsLandscapeSearchActive: $isLandscapeSearchActive
        )
        .ignoresSafeArea()
      }

      GeometryReader { _ in
        let moreAnchor = resolvedMoreButtonAnchorRect
        Color.clear
          .frame(width: moreAnchor.width, height: moreAnchor.height)
          .matchedTransitionSource(id: sessionMoreButtonSourceID, in: sessionSheetTransitionNamespace) { source in
            source
              .background(.clear)
              .clipShape(RoundedRectangle(cornerRadius: moreAnchor.height * 0.5, style: .continuous))
          }
          .position(x: moreAnchor.midX, y: moreAnchor.midY)
      }
      .ignoresSafeArea()
      .allowsHitTesting(false)
      .accessibilityHidden(true)

      SystemColorSchemeObserverView(colorScheme: $systemColorScheme)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  private func attachCoreSessionLifecycleObservers<Content: View>(to content: Content) -> some View {
    let isStreaming = session.isActiveStreamingSession || session.receivedVideoFrames > 0
    let isInteractivePairing = session.isInteractivePairingState
    attachSessionChromeAndAuthObservers(
      to: attachSessionTasksAndLockObservers(
        to: attachPrimarySessionStateObservers(to: content),
        isStreaming: isStreaming
      ),
      isStreaming: isStreaming,
      isInteractivePairing: isInteractivePairing
    )
  }

  private func handleSessionAppear() {
    HapticFeedback.shared.prepare()
    session.setAppForegroundActive(scenePhase == .active)
    configureAutoKeyboardCallbacks()
    configureExternalDisplayRouting(canvas: canvasControllerBox.controller)
    ensureFrontLoadedLauncherIfNeeded()
    if clipboardSyncEnabled != settings.clipboardSyncEnabled {
      clipboardSyncEnabled = settings.clipboardSyncEnabled
    }
    session.setClipboardSyncEnabled(settings.clipboardSyncEnabled)
    session.applyHostQualitySettings(settings.qualitySettings(for: session.activeHostKey))
    session.setRemoteCameraEnabled(remoteCameraEnabled)
    session.setRemoteCameraPosition(RemoteCameraPosition(rawValue: remoteCameraPositionRaw) ?? .front)
    let targetProfile = settings.preferredAudioProfile.protocolProfile
    let targetDeliveryMode = settings.audioDeliveryMode
    let targetMuteHostAudio = settings.muteHostAudio
    let needsAudioSync = session.preferredAudioProfile != targetProfile
      || session.preferredAudioDeliveryMode != targetDeliveryMode
      || session.preferredMuteHostAudio != targetMuteHostAudio
    if needsAudioSync && session.isActiveStreamingSession && session.supportsHighFidelityAudio {
      _ = session.setAudioConfig(
        profile: targetProfile,
        bitrate: nil,
        deliveryMode: targetDeliveryMode,
        muteHostAudio: targetMuteHostAudio
      )
    } else {
      session.setPreferredAudioProfile(targetProfile)
      session.setPreferredAudioDeliveryMode(targetDeliveryMode)
      session.setPreferredMuteHostAudio(targetMuteHostAudio)
    }
    lifecycleBox.setAllowAudioMixWithOthers(settings.allowAudioMixWithOthers)
    syncReconnectBannerState()
    registerScreenshotShareHandler()
    sessionAppearSettleTask?.cancel()
    sessionAppearSettleTask = nil
    if (session.isActiveStreamingSession || session.receivedVideoFrames > 0) && !isContainerPresentationSettled {
      sessionAppearSettleTask = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(210))
        guard !Task.isCancelled else { return }
        if session.isActiveStreamingSession || session.receivedVideoFrames > 0 {
          isContainerPresentationSettled = true
        }
      }
    }
    reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: true)
  }

  private func reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: Bool) {
    let vc = canvasControllerBox.controller
    if forceCanvasReconcile, let vc, !vc.isInputFirstResponder {
      _ = vc.reconcileKeyboardStateIfNeeded(force: true)
    }
    let hasResponder = vc?.isInputFirstResponder ?? false
    let isAwaiting = vc?.isAwaitingSoftKeyboard ?? false
    let hasSystemKeyboard = vc?.isSystemKeyboardVisible ?? false

    if isKeyboardVisible && !hasResponder && !isAwaiting {
      isKeyboardVisible = false
    }
    if isSystemKeyboardVisible && !hasSystemKeyboard {
      isSystemKeyboardVisible = false
    }
    if !isKeyboardVisible && !isSystemKeyboardVisible && keyboardOverlapHeight != 0 {
      keyboardOverlapHeight = 0
    }
    let isDraggingDrawer = drawerControllerBox.isDockInteractiveDragActive
      || drawerControllerBox.isTrailingEdgeDragActive
      || (drawerControllerBox.controller?.isAnyInteractiveDragActiveForHUD ?? false)
    if !showLibrarySheet && !isDraggingDrawer {
      hudWindowController.setDockFadeAlpha(1.0, animated: false)
    }
  }

  private func handleSessionDisappear() {
    session.setAppLibraryVisible(false)
    modeToastTask?.cancel()
    modeToastTask = nil
    launchTransitionCleanupTask?.cancel()
    launchTransitionCleanupTask = nil
    launchTransitionSafetyTask?.cancel()
    launchTransitionSafetyTask = nil
    sessionAppearSettleTask?.cancel()
    sessionAppearSettleTask = nil
    reconnectBannerHideTask?.cancel()
    reconnectBannerHideTask = nil
    isReconnectBannerVisible = false
    activeLaunchTransition = nil
    autoKeyboardController.reset()
    externalDisplayCoordinator.detachSession(canvas: canvasControllerBox.controller)
    lockKeyboardObserver.reset()
    keyboardOverlapHeight = 0
    isContainerPresentationSettled = false
    if isNativeMenuPresented {
      isNativeMenuPresented = false
    }
    hudWindowController.dismissPresentedContextMenus()
    hudWindowController.teardown()
    lifecycleBox.detach()
    showIslandDisconnectConfirm = false
    editingIslandShortcutSlot = nil
    ScreenshotShareCoordinator.shared.clearHandler()
  }

  @ViewBuilder
  private func attachPrimarySessionStateObservers<Content: View>(to content: Content) -> some View {
    content
      .onAppear {
        handleSessionAppear()
      }
      .onChange(of: session.state) { oldState, newState in
        syncReconnectBannerState()
        configureExternalDisplayRouting(canvas: canvasControllerBox.controller)
        if case .startingSession = oldState, newState == .streaming,
           session.lockedUser == nil,
           !externalDisplayCoordinator.isOutputtingToExternalDisplay,
           !isBuiltInFullDesktopActive,
           settings.defaultDisplayPreset == .matchScreen
        {
          if isPad {
            reconcilePadFullViewportDisplaySizeIfNeeded(reason: "sessionReadyCatchUp")
          } else if let latestPixelSize = canvasControllerBox.controller?.lastAppliedViewportPixelSize,
                    let currentSize = session.displaySize,
                    ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: currentSize, to: latestPixelSize)
          {
            session.requestDisplayModeReconfiguration(to: latestPixelSize, reason: "sessionReadyCatchUp")
          }
        }
        let isFailedState: Bool = if case .failed = newState { true } else { false }
        if newState == .idle || isFailedState {
          activePopover = .none
          showIslandDisconnectConfirm = false
          editingIslandShortcutSlot = nil
          if showLibrarySheet {
            showLibrarySheet = false
          }
          autoKeyboardController.reset()
          resetLocalViewportZoomState(animated: false)
          lockKeyboardObserver.reset()
          keyboardOverlapHeight = 0
          dismissWindowLaunchTransition(animated: false)
          if newState == .idle {
            externalDisplayCoordinator.detachSession(canvas: canvasControllerBox.controller)
            hudWindowController.teardown()
          }
        } else {
          if case .reconnecting = newState {
            resetLocalViewportZoomState(animated: false)
          } else if case .startingSession = newState {
            resetLocalViewportZoomState(animated: false)
          }
          ensureFrontLoadedLauncherIfNeeded()
        }
      }
      .onChange(of: session.isAutoReconnecting) { _, isReconnecting in
        if isReconnecting {
          resetLocalViewportZoomState(animated: false)
        }
        syncReconnectBannerState()
      }
      .onChange(of: session.reconnectDialTarget) { _, _ in
        syncReconnectBannerState()
      }
      .onChange(of: session.hostFeatures) { _, _ in
        configureExternalDisplayRouting(canvas: canvasControllerBox.controller)
      }
      .onChange(of: session.isLaunchTransitionMaskActive) { wasActive, isNowActive in
        if wasActive && !isNowActive && activeLaunchTransition != nil {
          dismissWindowLaunchTransition(animated: true)
        }
      }
      .onChange(of: session.launchState) { _, nextLaunchState in
        if case .failed = nextLaunchState, activeLaunchTransition != nil {
          dismissWindowLaunchTransition(animated: true)
        }
      }
      .onDisappear {
        handleSessionDisappear()
      }
  }

  @ViewBuilder
  private func attachSessionTasksAndLockObservers<Content: View>(
    to content: Content,
    isStreaming: Bool
  ) -> some View {
    content
      .task(id: session.isActiveStreamingSession) {
        guard isPad, session.isActiveStreamingSession else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        reconcilePadFullViewportDisplaySizeIfNeeded(reason: "sessionReadyCatchUp")
      }
      .task(id: isStreaming) {
        guard isStreaming else {
          sessionAppearSettleTask?.cancel()
          sessionAppearSettleTask = nil
          isContainerPresentationSettled = false
          return
        }
        try? await Task.sleep(for: .milliseconds(210))
        guard !Task.isCancelled else { return }
        sessionAppearSettleTask?.cancel()
        sessionAppearSettleTask = nil
        isContainerPresentationSettled = true
      }
      .task(id: effectiveKeyboardVisible) {
        guard effectiveKeyboardVisible else { return }
        try? await Task.sleep(for: .milliseconds(850))
        guard !Task.isCancelled else { return }
        reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: true)
      }
      .task(id: session.receivedVideoFrames > 0 && session.hasRenderedFirstSampleInCurrentConnection) {
        guard session.receivedVideoFrames > 0, session.hasRenderedFirstSampleInCurrentConnection else {
          isLiveVideoLayerRevealed = false
          return
        }
        // Allow AVSampleBufferDisplayLayer's async decodeQueue + FigVideoQueue to present its first IOSurface
        // before fading out the identical decoded keyframe bridge image.
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.16)) {
          isLiveVideoLayerRevealed = true
        }
        lifecycleBox.invalidatePictureInPicturePlaybackState()
        tryAutoOpenInitialDrawerIfReady()
      }
      .onChange(of: session.currentUserConnectionEpoch) { _, newEpoch in
        autoOpenDrawerGate.syncConnectionEpoch(newEpoch)
        keyboardAutoShow.reset()
        autoKeyboardController.reset()
        lockKeyboardObserver.reset()
        resetLocalViewportZoomState(animated: false)
        ensureFrontLoadedLauncherIfNeeded()
        tryAutoOpenInitialDrawerIfReady()
      }
      .onChange(of: session.isInteractivePairingState) { _, _ in
        ensureFrontLoadedLauncherIfNeeded()
      }
      .onChange(of: session.lockedUser == nil) { _, isUnlocked in
        configureExternalDisplayRouting(canvas: canvasControllerBox.controller)
        autoKeyboardController.noteOverlayOrLockChanged(
          isBlocked: !isUnlocked || showLibrarySheet || activePopover != .none || hasAnyModalSheet,
          isKeyboardVisible: effectiveKeyboardVisible
        )
        if isUnlocked {
          lockKeyboardObserver.reset()
          reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: true)
          if session.isActiveStreamingSession,
             !externalDisplayCoordinator.isOutputtingToExternalDisplay,
             !isBuiltInFullDesktopActive,
             settings.defaultDisplayPreset == .matchScreen
          {
            if isPad {
              reconcilePadFullViewportDisplaySizeIfNeeded(reason: "sessionReadyCatchUp")
            } else if let latestPixelSize = canvasControllerBox.controller?.lastAppliedViewportPixelSize,
                      let currentSize = session.displaySize,
                      ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: currentSize, to: latestPixelSize)
            {
              session.requestDisplayModeReconfiguration(to: latestPixelSize, reason: "sessionReadyCatchUp")
            }
          }
          ensureFrontLoadedLauncherIfNeeded()
          tryAutoOpenInitialDrawerIfReady()
        } else {
          activePopover = .none
          showIslandDisconnectConfirm = false
          editingIslandShortcutSlot = nil
          resetLocalViewportZoomState(animated: false)
          if showLibrarySheet {
            showLibrarySheet = false
          }
        }
      }
      .onChange(of: session.hasRenderedFirstSampleInCurrentConnection) { _, _ in
        tryAutoOpenInitialDrawerIfReady()
      }
      .onChange(of: session.isTransitionMaskVisible) { _, _ in
        tryAutoOpenInitialDrawerIfReady()
      }
      .onChange(of: session.isReconfiguring) { _, _ in
        tryAutoOpenInitialDrawerIfReady()
      }
      .onChange(of: isContainerPresentationSettled) { _, _ in
        tryAutoOpenInitialDrawerIfReady()
      }
  }

  @ViewBuilder
  private func attachSessionChromeAndAuthObservers<Content: View>(
    to content: Content,
    isStreaming: Bool,
    isInteractivePairing: Bool
  ) -> some View {
    content
      .preferredColorScheme(isInteractivePairing ? .light : .dark)
      .presentationBackground(isInteractivePairing ? Color(uiColor: .systemGroupedBackground) : Color.black)
      .animation(VeilMotion.emphasis, value: isStreaming)
      .animation(VeilMotion.panel, value: activePopover)
      .animation(VeilMotion.emphasis, value: session.lockedUser != nil)
      .animation(VeilMotion.emphasis, value: isReconnectBannerVisible)
      .animation(VeilMotion.emphasis, value: showIslandDisconnectConfirm)
      .animation(VeilMotion.emphasis, value: isLaunchErrorCardVisible)
      .onChange(of: remoteCameraEnabled) { _, enabled in
        session.setRemoteCameraEnabled(enabled)
      }
      .onChange(of: remoteCameraPositionRaw) { _, raw in
        session.setRemoteCameraPosition(RemoteCameraPosition(rawValue: raw) ?? .front)
      }
      .onChange(of: settings.clipboardSyncEnabled) { _, enabled in
        if clipboardSyncEnabled != enabled {
          clipboardSyncEnabled = enabled
        }
        session.setClipboardSyncEnabled(enabled)
      }
      .onChange(of: clipboardSyncEnabled) { _, enabled in
        if settings.clipboardSyncEnabled != enabled {
          settings.clipboardSyncEnabled = enabled
        }
        session.setClipboardSyncEnabled(enabled)
      }
      .onChange(of: session.latestToastEvent) { _, event in
        if let event {
          showModeToast(event.message, symbol: event.systemImage)
        }
      }
      .onChange(of: session.remoteCursorShape) { _, newShape in
        canvasControllerBox.controller?.updateRemoteCursorShape(newShape.map(MacCursorShape.init(protocolShape:)))
      }
      .onChange(of: session.activeAuthPrompt?.id) { _, _ in
        syncAutoAuthPromptPresentation()
      }
      .onChange(of: session.isActiveStreamingSession) { _, _ in
        syncAutoAuthPromptPresentation()
      }
      .onChange(of: session.lockedUser == nil) { _, _ in
        syncAutoAuthPromptPresentation()
      }
      .onChange(of: session.latestAuthPromptOutcome) { _, outcome in
        guard let outcome, !outcome.ok, !showMacAuthApprovalSheet else { return }
        showModeToast(outcome.localizedReason ?? "Mac 认证代批失败", symbol: "exclamationmark.triangle")
      }
      .onChange(of: session.textInputEventSequence) { _, _ in
        handleTextInputEventForAutoShow()
      }
      // Also driven by `.task(id:)`, which runs when this view appears as well as when the sequence changes: the host can
      // report focus while the session view is being rebuilt (connection, drawer, rotation), and a rebuild takes the new
      // sequence as its baseline, so an `.onChange` alone would silently drop that first focus and leave the keyboard
      // down for the rest of the session. Both paths go through the same one-shot trigger.
      .task(id: session.textInputEventSequence) {
        handleTextInputEventForAutoShow()
      }
  }

  @ViewBuilder
  private func attachDesktopAndAudioObservers<Content: View>(to content: Content) -> some View {
    content
      .onChange(of: settings.adaptiveDataSaver) { _, enabled in
        session.setAdaptiveDataSaver(enabled)
      }
      .onChange(of: session.activeHostKey) { _, newHostKey in
        session.applyHostQualitySettings(settings.qualitySettings(for: newHostKey))
      }
      .onChange(of: settings.qualitySettings(for: session.activeHostKey)) { _, newQuality in
        session.applyHostQualitySettings(newQuality)
      }
      .onChange(of: settings.preferredAudioProfile) { _, newProfile in
        if session.preferredAudioProfile != newProfile.protocolProfile {
          _ = session.setAudioConfig(profile: newProfile.protocolProfile, bitrate: nil)
        }
      }
      .onChange(of: settings.audioDeliveryMode) { _, newMode in
        if session.preferredAudioDeliveryMode != newMode {
          _ = session.setAudioConfig(deliveryMode: newMode)
        }
      }
      .onChange(of: settings.muteHostAudio) { _, newMuted in
        if session.preferredMuteHostAudio != newMuted {
          _ = session.setAudioConfig(muteHostAudio: newMuted)
        }
      }
      .onChange(of: settings.allowAudioMixWithOthers) { _, enabled in
        lifecycleBox.setAllowAudioMixWithOthers(enabled)
      }
      .onChange(of: session.isActiveStreamingSession) { _, _ in
        syncExternalDisplayDesktopModeIfNeeded()
      }
      .onChange(of: session.supportsFullDesktop) { _, _ in
        syncExternalDisplayDesktopModeIfNeeded()
      }
      .onChange(of: session.activeDesktopMode) { _, desktopMode in
        if desktopMode != .fullDesktop {
          resetLocalViewportZoomState(animated: false)
        }
        externalDisplayCoordinator.updateRemoteSessionContext(
          showsWindow: session.showsWindow,
          hostName: session.hostInfo?.computerName,
          sessionDisplaySize: session.committedDisplaySize ?? session.displaySize,
          desktopMode: desktopMode
        )
        syncExternalDisplayDesktopModeIfNeeded()
      }
      .statusBarHidden(systemChromePolicy.hidesStatusBar)
      .persistentSystemOverlays(systemChromePolicy.autoHidesHomeIndicator ? .hidden : .automatic)
  }

  @ViewBuilder
  private func attachInputAndDisplayObservers<Content: View>(to content: Content) -> some View {
    content
    .onChange(of: settings.videoScaleMode) { _, _ in
      externalDisplayCoordinator.updateSessionState(
        isStreamingAndUnlocked: session.isActiveStreamingSession && session.lockedUser == nil,
        builtInScaleMode: effectiveBuiltInVideoScaleMode
      )
    }
    .onChange(of: effectiveBuiltInVideoScaleMode) { _, newEffectiveMode in
      externalDisplayCoordinator.updateSessionState(
        isStreamingAndUnlocked: session.isActiveStreamingSession && session.lockedUser == nil,
        builtInScaleMode: newEffectiveMode
      )
    }
    .onChange(of: externalDisplayCoordinator.isOutputtingToExternalDisplay) { _, isOutputting in
      if isOutputting && launcherPresentationMode == .fullScreenEntry && showLibrarySheet {
        canvasControllerBox.controller?.isDrawerPresented = false
        withAnimation(VeilMotion.dismiss) {
          showLibrarySheet = false
          currentDetentStage = .collapsed
        }
        launcherPresentationMode = .sessionDrawer
      }
      syncExternalDisplayDesktopModeIfNeeded()
    }
    .onChange(of: session.showsWindow) { _, showsWindow in
      externalDisplayCoordinator.updateRemoteSessionContext(
        showsWindow: showsWindow,
        hostName: session.hostInfo?.computerName,
        sessionDisplaySize: session.committedDisplaySize ?? session.displaySize,
        desktopMode: session.activeDesktopMode
      )
    }
    .onChange(of: session.hostInfo?.computerName) { _, computerName in
      externalDisplayCoordinator.updateRemoteSessionContext(
        showsWindow: session.showsWindow,
        hostName: computerName,
        sessionDisplaySize: session.committedDisplaySize ?? session.displaySize,
        desktopMode: session.activeDesktopMode
      )
    }
    .onChange(of: session.displaySize) { _, displaySize in
      externalDisplayCoordinator.updateRemoteSessionContext(
        showsWindow: session.showsWindow,
        hostName: session.hostInfo?.computerName,
        sessionDisplaySize: session.committedDisplaySize ?? displaySize,
        desktopMode: session.activeDesktopMode
      )
    }
    .onChange(of: scenePhase) { _, newPhase in
      session.setAppForegroundActive(newPhase == .active)
      if newPhase == .background {
        editingIslandShortcutSlot = nil
        if isNativeMenuPresented {
          isNativeMenuPresented = false
        }
        hudWindowController.dismissPresentedContextMenus()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        isKeyboardVisible = false
        canvasControllerBox.controller?.setSoftKeyboardVisible(false)
        reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: true)
      } else if newPhase == .active {
        reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: false)
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(250))
          reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: true)
        }
      }
      autoKeyboardController.noteOverlayOrLockChanged(
        isBlocked: newPhase != .active || session.lockedUser != nil || showLibrarySheet || activePopover != .none || hasAnyModalSheet,
        isKeyboardVisible: effectiveKeyboardVisible
      )
    }
    .onChange(of: hasAnyModalSheet) { _, isModalPresented in
      autoKeyboardController.noteOverlayOrLockChanged(
        isBlocked: isModalPresented || activePopover != .none || showLibrarySheet || session.lockedUser != nil || scenePhase != .active,
        isKeyboardVisible: effectiveKeyboardVisible
      )
      if isModalPresented {
        if activePopover != .none {
          activePopover = .none
        }
        if isKeyboardVisible {
          isKeyboardVisible = false
        }
        canvasControllerBox.controller?.setSoftKeyboardVisible(false)
        if isNativeMenuPresented {
          isNativeMenuPresented = false
        }
        hudWindowController.dismissPresentedContextMenus()
      } else {
        reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: true)
      }
    }
    .onChange(of: activePopover) { _, newPopover in
      autoKeyboardController.noteOverlayOrLockChanged(
        isBlocked: newPopover != .none || showLibrarySheet || session.lockedUser != nil || hasAnyModalSheet,
        isKeyboardVisible: effectiveKeyboardVisible
      )
    }
    .onChange(of: isKeyboardVisible) { _, newValue in
      if !autoKeyboardController.consumeExpectedProgrammaticVisibility(newValue) {
        if newValue {
          autoKeyboardController.noteManualKeyboardShow(hasFocusedTextInput: session.textInputState != nil)
        } else {
          autoKeyboardController.noteManualKeyboardDismiss(currentFocusState: session.textInputState)
        }
      }
    }
    .onChange(of: effectiveKeyboardVisible) { wasVisible, visible in
      if visible {
        if activePopover != .none {
          activePopover = .none
        }
        if isNativeMenuPresented {
          isNativeMenuPresented = false
        }
        hudWindowController.dismissPresentedContextMenus()
      }
      if !visible, keyboardOverlapHeight != 0 {
        keyboardOverlapHeight = 0
      }
      if wasVisible, !visible {
        let wasAutoDismiss = autoKeyboardController.consumeProgrammaticAutoDismissFlag()
        if !wasAutoDismiss {
          if !showLibrarySheet && session.lockedUser == nil {
            autoKeyboardController.noteManualKeyboardDismiss(currentFocusState: session.textInputState)
          }
          // Our keyboard went away (dismiss key, drag-down, or the system taking it): hand keyboard focus back on the
          // host, so the Mac field's next tap is a fresh focus event and raises the keyboard again.
          session.leaveTextInput()
        }
      }
    }
    .onChange(of: showLibrarySheet) { wasPresented, isPresented in
      autoKeyboardController.noteOverlayOrLockChanged(
        isBlocked: isPresented || activePopover != .none || session.lockedUser != nil || hasAnyModalSheet || isNativeMenuPresented,
        isKeyboardVisible: effectiveKeyboardVisible
      )
      if !isPresented {
        if wasPresented {
          autoOpenDrawerGate.recordManualDismiss()
        }
        hudWindowController.setDockFadeAlpha(1.0, animated: true)
        if isLandscapeSearchActive {
          isLandscapeSearchActive = false
        }
        if !drawerSearchText.isEmpty {
          drawerSearchText = ""
        }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        reconcileStaleKeyboardAndHUDState(forceCanvasReconcile: true)
        currentDetentStage = .collapsed
        lifecycleBox.invalidatePictureInPicturePlaybackState()
        if launcherPresentationMode == .fullScreenEntry {
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(280))
            guard !showLibrarySheet, launcherPresentationMode == .fullScreenEntry else { return }
            launcherPresentationMode = .sessionDrawer
            lifecycleBox.invalidatePictureInPicturePlaybackState()
          }
        }
      } else {
        activePopover = .none
        if isNativeMenuPresented {
          isNativeMenuPresented = false
        }
        if isKeyboardVisible {
          isKeyboardVisible = false
        }
        canvasControllerBox.controller?.setSoftKeyboardVisible(false)
        hudWindowController.dismissPresentedContextMenus()
        let stage = DockSheetDetentStage.from(detent: librarySheetDetent, isPresented: true)
        currentDetentStage = stage
      }
    }
    .onChange(of: librarySheetDetent) { _, newDetent in
      guard showLibrarySheet else { return }
      currentDetentStage = DockSheetDetentStage.from(detent: newDetent, isPresented: true)
    }
  }

  @ViewBuilder
  private func attachSheetAndAlertModifiers<Content: View>(to content: Content) -> some View {
    content
    .sheet(isPresented: $showClipboardSheet) {
      ClipboardSheetView(
        session: session,
        captureScreenPixelBuffer: { [canvasControllerBox] in
          canvasControllerBox.controller?.copyCurrentDisplayedPixelBuffer()
        },
        fileTransferService: session.fileTransferService,
        onOpenFileTransfer: {
          showClipboardSheet = false
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            showFileTransferSheet = true
          }
        },
        onOpenMacAuthApproval: {
          showClipboardSheet = false
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            showMacAuthApprovalSheet = true
          }
        }
      )
      .veilLiquidGlassSheetDetents([.medium, .large], enabled: !useRegularSheetLayout && !isCompactLandscape)
      .modifier(
        AdaptiveSheetPresentationSizing(
          useRegularFitted: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscape
        )
      )
      .navigationTransition(.zoom(sourceID: sessionMoreButtonSourceID, in: sessionSheetTransitionNamespace))
    }
    .sheet(isPresented: $showFileTransferSheet) {
      FileTransferSheetView(session: session, service: session.fileTransferService)
        .veilLiquidGlassSheetDetents([.medium, .large], enabled: !useRegularSheetLayout && !isCompactLandscape)
        .modifier(
          AdaptiveSheetPresentationSizing(
            useRegularFitted: useRegularSheetLayout,
            isCompactLandscape: isCompactLandscape
          )
        )
        .navigationTransition(.zoom(sourceID: sessionMoreButtonSourceID, in: sessionSheetTransitionNamespace))
    }
    .sheet(
      isPresented: $showMacAuthApprovalSheet,
      onDismiss: {
        isAuthSheetAutoPresented = false
      }
    ) {
      MacAuthApprovalSheetView(
        session: session,
        isAutoPresentedForPrompt: isAuthSheetAutoPresented
      )
      .veilLiquidGlassSheetDetents([.medium, .large], enabled: !useRegularSheetLayout && !isCompactLandscape)
      .modifier(
        AdaptiveSheetPresentationSizing(
          useRegularFitted: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscape
        )
      )
      .navigationTransition(.zoom(sourceID: sessionMoreButtonSourceID, in: sessionSheetTransitionNamespace))
    }
    .sheet(isPresented: $showDiagnosticsSheet) {
      SessionDiagnosticsSheet(session: session, videoDimensions: videoDimensions, settings: settings)
        .veilLiquidGlassSheetDetents([.medium, .large], enabled: !useRegularSheetLayout && !isCompactLandscape)
        .modifier(
          AdaptiveSheetPresentationSizing(
            useRegularFitted: useRegularSheetLayout,
            isCompactLandscape: isCompactLandscape
          )
        )
        .navigationTransition(.zoom(sourceID: sessionMoreButtonSourceID, in: sessionSheetTransitionNamespace))
    }
    .sheet(isPresented: $showSettingsSheet) {
      SettingsSheetView(
        settings: settings,
        identity: resolvedIdentityForSettings,
        trustedCount: trustedStore?.all().count ?? 0,
        trustedHosts: trustedStore?.all() ?? []
      ) { hostKey, mode in
        try? trustedStore?.updateInteractionMode(hostKey: hostKey, mode: mode)
      }
      .veilLiquidGlassSheetDetents([.large], enabled: !useRegularSheetLayout && !isCompactLandscape)
      .modifier(
        AdaptiveSheetPresentationSizing(
          useRegularFitted: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscape
        )
      )
      .navigationTransition(.zoom(sourceID: sessionMoreButtonSourceID, in: sessionSheetTransitionNamespace))
    }
    .sheet(item: $screenshotShareSession) { shareSession in
      ScreenshotAnnotateShareView(image: shareSession.image)
        .veilLiquidGlassSheetDetents([.large], enabled: !useRegularSheetLayout && !isCompactLandscape)
        .modifier(
          AdaptiveSheetPresentationSizing(
            useRegularFitted: useRegularSheetLayout,
            isCompactLandscape: isCompactLandscape
          )
        )
        .navigationTransition(.zoom(sourceID: sessionMoreButtonSourceID, in: sessionSheetTransitionNamespace))
    }
    .sheet(
      item: $editingIslandShortcutSlot,
      onDismiss: {
        isNativeMenuPresented = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
      }
    ) { slot in
      let hostKey = session.activeHostKey ?? ""
      let shortcuts = settings.islandShortcuts(for: hostKey)
      IslandShortcutSlotEditorSheet(
        slot: slot,
        slotCount: shortcuts.slotCount,
        currentAction: shortcuts.action(for: slot),
        muteHostAudio: settings.muteHostAudio
      ) { newAction in
        guard !hostKey.isEmpty else { return }
        if let updated = settings.updateIslandShortcut(slot: slot, to: newAction, for: hostKey) {
          try? trustedStore?.updateIslandShortcuts(hostKey: hostKey, shortcuts: updated)
        }
      }
      .veilLiquidGlassSheetDetents([.large], enabled: !useRegularSheetLayout && !isCompactLandscape)
      .modifier(
        AdaptiveSheetPresentationSizing(
          useRegularFitted: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscape
        )
      )
    }
    .onReceive(NotificationCenter.default.publisher(for: .veilOpenMacAuthApproval)) { _ in
      if showLibrarySheet { showLibrarySheet = false }
      activePopover = .none
      isAuthSheetAutoPresented = false
      showMacAuthApprovalSheet = true
    }
    .onReceive(NotificationCenter.default.publisher(for: .veilOpenFileTransfer)) { _ in
      if showLibrarySheet { showLibrarySheet = false }
      activePopover = .none
      showFileTransferSheet = true
    }
    #if DEBUG
    .onReceive(NotificationCenter.default.publisher(for: .veilDebugCommand)) { note in
      guard ProcessInfo.processInfo.arguments.contains("-ui-test-hooks"),
            let cmd = note.object as? String
      else { return }
      handleDebugCommand(cmd)
    }
    #endif
  }

  private var resolvedIdentityForSettings: LoadedIdentity {
    if let identity { return identity }
    if let loaded = try? IdentityStore().loadOrCreate() {
      return loaded
    }
    let generated = try! TransportIdentity.generate()
    return LoadedIdentity(identity: generated, key: generated.key, backend: .simulatorFallback)
  }

  private static func rectsApproximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 0.5) -> Bool {
    abs(a.origin.x - b.origin.x) <= tolerance
      && abs(a.origin.y - b.origin.y) <= tolerance
      && abs(a.size.width - b.size.width) <= tolerance
      && abs(a.size.height - b.size.height) <= tolerance
  }

  private static func rectArraysApproximatelyEqual(_ a: [CGRect], _ b: [CGRect], tolerance: CGFloat = 0.5) -> Bool {
    guard a.count == b.count else { return false }
    return zip(a, b).allSatisfy { rectsApproximatelyEqual($0, $1, tolerance: tolerance) }
  }

  private func handleSessionWillTransition(to targetSize: CGSize) {
    if activePopover != .none {
      activePopover = .none
    }
    popoverRect = .zero
    if isNativeMenuPresented {
      isNativeMenuPresented = false
    }
    hudWindowController.dismissPresentedContextMenus()
    moreButtonAnchorRect = .zero
    railInteractiveRects = []
    bottomBarRect = .zero
    leadingRailRect = .zero
    if targetSize.width > 10, targetSize.height > 10 {
      containerScreenSize = targetSize
    }
  }

  private func handleViewportPixelSizeChanged(_ pixelSize: DisplaySize, reason: String) {
    guard !externalDisplayCoordinator.isOutputtingToExternalDisplay else { return }
    guard !isBuiltInFullDesktopActive else { return }
    guard settings.defaultDisplayPreset == .matchScreen else { return }
    guard session.isActiveStreamingSession else { return }
    guard !showLibrarySheet || ViewportInputCoordinateMapper.isAuthoritativeTransitionReason(reason) else { return }
    guard !effectiveKeyboardVisible || ViewportInputCoordinateMapper.isAuthoritativeTransitionReason(reason) else { return }
    let isRotationReason = (reason == "viewWillTransition" || reason == "viewWillTransitionCompleted")
    let coalesceWindow: Duration = isRotationReason ? .milliseconds(120) : .milliseconds(250)
    session.requestDisplayModeReconfiguration(to: pixelSize, reason: reason, coalesceWindow: coalesceWindow)
  }

  @ViewBuilder
  private var topMostSessionHUDOverlayContent: some View {
    let isLandscapeContainer = containerScreenSize.width > containerScreenSize.height
    let portraitToastBottomPad = SessionBottomBarLayout.bottomPaddingFromScreenEdge(
      safeAreaBottom: containerSafeAreaMetrics.bottomInset,
      isLandscape: false
    ) + SessionBottomBarLayout.barHeight + 12

    ZStack {
      Color.clear
        .contentShape(Rectangle())
        .ignoresSafeArea()
        .allowsHitTesting(activePopover != .none)
        .onTapGesture {
          withAnimation(VeilMotion.dismiss) {
            activePopover = .none
          }
        }

      if let toast = modeToastText {
        let zoomToastExtraTop: CGFloat = (isViewportZoomed && !showLibrarySheet) ? 40 : 0
        VStack {
          if isPad || isLandscapeContainer || showLibrarySheet {
            modeToastBanner(message: toast)
              .padding(.top, (isPad ? max(16, containerSafeAreaMetrics.topInset + 8) : (isLandscapeContainer ? 16 : 64)) + zoomToastExtraTop)
            Spacer(minLength: 0)
          } else {
            Spacer(minLength: 0)
            modeToastBanner(message: toast)
              .padding(.bottom, portraitToastBottomPad)
          }
        }
        .allowsHitTesting(false)
        .transition(.opacity.combined(with: .scale(0.98)))
      }

      SessionBottomBarView(
        session: session,
        settings: settings,
        activePopover: $activePopover,
        controlCenterSubpage: $controlCenterSubpage,
        menuNavState: $menuNavState,
        isKeyboardVisible: $isKeyboardVisible,
        isNativeMenuPresented: $isNativeMenuPresented,
        isPadFloatingRailCollapsed: $isPadFloatingRailCollapsed,
        videoDimensions: videoDimensions,
        screenSize: containerScreenSize,
        safeAreaTop: containerSafeAreaMetrics.topInset,
        safeAreaBottom: containerSafeAreaMetrics.bottomInset,
        safeAreaLeading: containerSafeAreaMetrics.leadingInset,
        safeAreaTrailing: containerSafeAreaMetrics.trailingInset,
        interfaceOrientation: containerSafeAreaMetrics.interfaceOrientation,
        suppressDockTap: suppressDockTap,
        isDrawerPresented: showLibrarySheet,
        isTrailingDrawerAxis: isTrailingDrawerAxis,
        isLandscapeSearchActive: isLandscapeSearchActive,
        hasDrawerSearchText: !drawerSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        isExternalDisplayTrackpadMode: externalDisplayCoordinator.isOutputtingToExternalDisplay,
        viewportZoomScale: viewportZoomScale,
        isViewportZoomed: isViewportZoomed,
        onResetViewportZoom: {
          canvasControllerBox.controller?.resetLocalViewportZoom(animated: true)
        },
        onZoomResetPillRectChanged: { rect in
          if !Self.rectsApproximatelyEqual(zoomResetPillRect, rect) {
            zoomResetPillRect = rect
          }
        },
        onSwitchInteractionMode: { switchInteractionMode(to: $0) },
        onOpenLibrary: {
          if showLibrarySheet {
            closeLibrarySheet()
          } else {
            openLibrarySheet(detent: DockSheetDetentStage.peekDetent)
          }
        },
        onToggleLandscapeSearch: {
          let willOpen = !isLandscapeSearchActive
          withAnimation(DrawerAxis.swiftUISpring) {
            isLandscapeSearchActive = willOpen
          }
          if !willOpen {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
          }
        },
        onDismissDrawerSearchKeyboard: {
          UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        },
        onOpenClipboard: {
          if showLibrarySheet { showLibrarySheet = false }
          showClipboardSheet = true
        },
        onOpenSettings: {
          if showLibrarySheet { showLibrarySheet = false }
          showSettingsSheet = true
        },
        onOpenDiagnostics: {
          if showLibrarySheet { showLibrarySheet = false }
          showDiagnosticsSheet = true
        },
        onRequestScreenSize: { preset in
          handleManualScreenSizeRequest(preset)
        },
        onSwitchBuiltInDesktopMode: { mode in
          switchBuiltInDesktopMode(to: mode)
        },
        onWillDisconnect: {
          triggerDisconnectCollapseIfNeeded()
        },
        onRequestScreenshotShare: {
          captureAndPresentScreenshotShare()
        },
        onRequestDisconnectConfirm: {
          showIslandDisconnectConfirm = true
        },
        onIslandShortcutsChanged: { hostKey, shortcuts in
          try? trustedStore?.updateIslandShortcuts(hostKey: hostKey, shortcuts: shortcuts)
        },
        onRequestCustomIslandShortcut: { slot in
          if activePopover != .none {
            activePopover = .none
          }
          if isKeyboardVisible {
            isKeyboardVisible = false
            canvasControllerBox.controller?.setSoftKeyboardVisible(false)
          }
          isNativeMenuPresented = false
          hudWindowController.dismissPresentedContextMenus()
          Task { @MainActor in
            editingIslandShortcutSlot = slot
          }
        },
        onPopoverRectChanged: { rect in
          if !Self.rectsApproximatelyEqual(popoverRect, rect) {
            popoverRect = rect
          }
        },
        onBarRectChanged: { rect in
          if !Self.rectsApproximatelyEqual(bottomBarRect, rect) {
            bottomBarRect = rect
          }
        },
        onLeadingRailRectChanged: { rect in
          if !Self.rectsApproximatelyEqual(leadingRailRect, rect) {
            leadingRailRect = rect
          }
        },
        onInteractiveRectsChanged: { rects in
          if !Self.rectArraysApproximatelyEqual(railInteractiveRects, rects) {
            railInteractiveRects = rects
          }
        },
        onMoreButtonRectChanged: { rect in
          if !Self.rectsApproximatelyEqual(moreButtonAnchorRect, rect) {
            moreButtonAnchorRect = rect
          }
        }
      )
      .onHover { hovering in
        isPointerOverHUD = hovering
      }
    }
    .ignoresSafeArea(.container, edges: .all)
  }

  private func currentSafeAreaViewportGeometry() -> (size: CGSize, scale: CGFloat) {
    let appScenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.session.role == .windowApplication }
    let scene = appScenes.first(where: { $0.activationState == .foregroundActive }) ?? appScenes.first
    let mainWindows = scene?.windows.filter { !($0 is PassthroughHUDWindow) } ?? []
    let keyWindow = mainWindows.first(where: \.isKeyWindow) ?? mainWindows.first
    if isPad {
      let targetWindow = canvasControllerBox.controller?.view.window ?? keyWindow
      let viewBounds = targetWindow?.bounds ?? scene?.screen.bounds ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
      let safeFrame = targetWindow?.safeAreaLayoutGuide.layoutFrame ?? viewBounds
      let videoFrame = ViewportInputCoordinateMapper.videoContainerFrame(
        in: viewBounds,
        safeAreaLayoutFrame: safeFrame,
        reservedBottomHeight: 0,
        enforceLandscapeSideMargin: false,
        leadingReservedSideWidth: 0,
        trailingReservedSideWidth: 0
      )
      let resolvedSize: CGSize = if videoFrame.width > 0, videoFrame.height > 0 {
        videoFrame.size
      } else {
        viewBounds.size
      }
      let scale = targetWindow?.windowScene?.screen.scale ?? scene?.screen.scale ?? 2.0
      return (resolvedSize, scale)
    }
    let viewBounds = keyWindow?.bounds ?? scene?.screen.bounds ?? CGRect(x: 0, y: 0, width: 402, height: 874)
    let safeFrame = keyWindow?.safeAreaLayoutGuide.layoutFrame ?? CGRect(x: 0, y: 62, width: 402, height: 778)
    let safeBottom = keyWindow?.safeAreaInsets.bottom ?? 34
    let safeInsets = keyWindow?.safeAreaInsets ?? .zero
    let orientation = scene?.effectiveGeometry.interfaceOrientation ?? .unknown
    let cutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: orientation,
      safeAreaLeading: safeInsets.left,
      safeAreaTrailing: safeInsets.right
    )
    let reservedBottom = SessionBottomBarLayout.reservedBottomViewportHeight(
      screenSize: viewBounds.size,
      safeAreaBottom: safeBottom
    )
    let videoFrame = ViewportInputCoordinateMapper.videoContainerFrame(
      in: viewBounds,
      safeAreaLayoutFrame: safeFrame,
      reservedBottomHeight: reservedBottom,
      enforceLandscapeSideMargin: true,
      leadingReservedSideWidth: SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutout.leading),
      trailingReservedSideWidth: SessionBottomBarLayout.landscapeTrailingReservedWidth(
        forTrailingCutoutInset: cutout.trailing,
        screenHeight: viewBounds.height
      )
    )
    let resolvedSize: CGSize = if videoFrame.width > 0, videoFrame.height > 0 {
      videoFrame.size
    } else {
      CGSize(width: 402, height: 723)
    }
    let scale = scene?.screen.scale ?? 3.0
    return (resolvedSize, scale)
  }

  private func reconcilePadFullViewportDisplaySizeIfNeeded(reason: String) {
    guard isPad else { return }
    guard session.isActiveStreamingSession,
          session.lockedUser == nil,
          !externalDisplayCoordinator.isOutputtingToExternalDisplay,
          !isBuiltInFullDesktopActive,
          settings.defaultDisplayPreset == .matchScreen,
          !session.isReconfiguring
    else { return }
    let geometry = currentSafeAreaViewportGeometry()
    let targetPixelSize = ViewportInputCoordinateMapper.physicalDisplaySize(
      forPointSize: geometry.size,
      displayScale: geometry.scale
    )
    let currentApplied = (session.committedDisplaySize ?? session.displaySize)
      .map(ViewportInputCoordinateMapper.evenPixelSize)
    guard let currentApplied,
          ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: currentApplied, to: targetPixelSize)
    else { return }
    session.requestDisplayModeReconfiguration(to: targetPixelSize, reason: reason)
  }

  // MARK: - Native Sheet Presentation & Follow-Finger Dock Drag

  private func ensureFrontLoadedLauncherIfNeeded() {
    guard isAutoOpenDrawerEnabled else { return }
    guard !externalDisplayCoordinator.shouldOutputToExternalDisplayOnConnect,
          !externalDisplayCoordinator.isOutputtingToExternalDisplay,
          !isBuiltInFullDesktopActive
    else { return }
    let epoch = session.currentUserConnectionEpoch
    guard epoch > 0, hasMountedInitialLauncherForEpoch != epoch else { return }
    guard !session.isInteractivePairingState, session.lockedUser == nil else { return }
    let isSessionStartingOrActive: Bool = session.isActiveStreamingSession || {
      if case .startingSession = session.state { return true }
      return false
    }()
    guard isSessionStartingOrActive else { return }

    hasMountedInitialLauncherForEpoch = epoch
    launcherPresentationMode = .fullScreenEntry
    activePopover = .none
    canvasControllerBox.controller?.isDrawerPresented = true
    librarySheetDetent = DockSheetDetentStage.largeDetent
    currentDetentStage = .large
    showLibrarySheet = true
    if (session.launcher == nil || session.launcherUpdatedAt == nil) && !session.isFetchingLauncher {
      session.fetchLauncher()
    } else {
      session.refreshLauncherIfNeeded(maxAge: 1.0)
    }
  }

  private func tryAutoOpenInitialDrawerIfReady() {
    guard isAutoOpenDrawerEnabled else { return }
    guard !externalDisplayCoordinator.shouldOutputToExternalDisplayOnConnect,
          !externalDisplayCoordinator.isOutputtingToExternalDisplay,
          !isBuiltInFullDesktopActive
    else { return }
    guard hasMountedInitialLauncherForEpoch != session.currentUserConnectionEpoch else { return }
    let isStreamingNow = session.isActiveStreamingSession || session.receivedVideoFrames > 0
    let firstSampleReady = session.hasRenderedFirstSampleInCurrentConnection && isLiveVideoLayerRevealed && isContainerPresentationSettled
    let isMaskActive = session.isTransitionMaskVisible || session.isReconfiguring
    let shouldOpen = autoOpenDrawerGate.evaluateShouldAutoOpen(
      connectionEpoch: session.currentUserConnectionEpoch,
      isStreaming: isStreamingNow,
      hasFirstSampleRendered: firstSampleReady,
      isMaskVisible: isMaskActive,
      isScreenLocked: session.lockedUser != nil,
      isDrawerPresented: showLibrarySheet
    )
    guard shouldOpen else { return }
    activePopover = .none
    launcherPresentationMode = .sessionDrawer
    canvasControllerBox.controller?.isDrawerPresented = true
    librarySheetDetent = DockSheetDetentStage.largeDetent
    currentDetentStage = .large
    showLibrarySheet = true
    if (session.launcher == nil || session.launcherUpdatedAt == nil) && !session.isFetchingLauncher {
      session.fetchLauncher()
    } else {
      session.refreshLauncherIfNeeded(maxAge: 1.0)
    }
  }

  private func openLibrarySheet(detent: PresentationDetent) {
    let stage = DockSheetDetentStage.from(detent: detent, isPresented: true)
    if isKeyboardVisible {
      isKeyboardVisible = false
    }
    launcherPresentationMode = .sessionDrawer
    canvasControllerBox.controller?.isDrawerPresented = true
    withAnimation(DrawerAxis.swiftUISpring) {
      activePopover = .none
      librarySheetDetent = stage.presentationDetent
      showLibrarySheet = true
      currentDetentStage = stage
    }
    session.refreshLauncherIfNeeded(maxAge: 1.0)
  }

  private func closeLibrarySheet() {
    session.clearLaunchError()
    isLandscapeSearchActive = false
    if !drawerSearchText.isEmpty {
      drawerSearchText = ""
    }
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    canvasControllerBox.controller?.isDrawerPresented = false
    withAnimation(DrawerAxis.swiftUISpring) {
      showLibrarySheet = false
      currentDetentStage = .collapsed
    }
  }

  private func applyLiveDrawerBackdrop(axis: DrawerAxis, progress rawProgress: CGFloat, animated: Bool = false) {
    guard let vc = canvasControllerBox.controller else { return }
    guard !externalDisplayCoordinator.isOutputtingToExternalDisplay, !vc.isVideoRoutedToExternalDisplay else { return }
    if launcherPresentationMode == .fullScreenEntry && showLibrarySheet {
      canvasControllerBox.lastBackdropFraction = 0
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      vc.videoContainerView.clipsToBounds = true
      vc.videoContainerView.layer.sublayerTransform = CATransform3DIdentity
      vc.videoView.layer.cornerRadius = 0
      vc.videoView.layer.borderWidth = 0
      vc.videoView.layer.opacity = 1.0
      CATransaction.commit()
      return
    }
    let clamped = min(max(rawProgress, 0), 1)
    let delta = abs(clamped - canvasControllerBox.lastBackdropFraction)
    canvasControllerBox.lastBackdropFraction = clamped
    let shouldAnimate = animated || delta > 0.14
    let metrics = axis.backdropTransformMetrics(progress: clamped)
    let isOpen = clamped > 0.005

    let containerLayer = vc.videoContainerView.layer
    let previousTransform = containerLayer.presentation()?.sublayerTransform ?? containerLayer.sublayerTransform

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    vc.videoContainerView.clipsToBounds = !(isOpen && axis == .trailing) || vc.isLocalViewportZoomed

    let containerBounds = vc.videoContainerView.bounds
    let containerFrame = vc.videoContainerView.frame
    let targetTransform: CATransform3D
    if isOpen, containerBounds.height > 1 {
      let s = metrics.scale
      let dy: CGFloat
      var tx = metrics.translateX
      if metrics.topPinnedVerticalScale {
        let topPinY: CGFloat = 12
        dy = (topPinY - containerBounds.height * 0.5) * (1.0 - s)
      } else {
        dy = 0
        // In `.trailing` landscape, when the session left rail shifted the video right to clear the left Dynamic Island
        // (e.g. `containerFrame.minX == 122pt`), glide the video left as the HUD hides so its left traffic lights still peek cleanly
        // outside the Dynamic Island (`~80pt`) right beside the drawer's leading edge (`115pt`).
        if axis == .trailing {
          let cutout = containerSafeAreaMetrics.effectiveLandscapeCutoutInsets
          let desiredOpenLeftEdge: CGFloat = cutout.leading > 0
            ? max(cutout.leading + 18, 80)
            : (cutout.trailing > 0 ? 60 : 80)
          let scaledNaturalLeftEdge = containerFrame.midX - (containerBounds.width * 0.5) * s
          let extraGlide = desiredOpenLeftEdge - (scaledNaturalLeftEdge + metrics.translateX)
          if abs(extraGlide) > 1, extraGlide < 0 {
            tx += extraGlide * clamped
          }
        }
      }
      var transform = CATransform3DMakeTranslation(tx, dy, 0)
      transform = CATransform3DScale(transform, s, s, 1.0)
      targetTransform = transform
    } else {
      targetTransform = CATransform3DIdentity
    }
    containerLayer.sublayerTransform = targetTransform

    let omega = (2.0 * CGFloat.pi) / DrawerAxis.springResponse
    let stiffness = omega * omega
    let damping = 2.0 * DrawerAxis.springDampingFraction * omega

    if shouldAnimate {
      let anim = CASpringAnimation(keyPath: "sublayerTransform")
      anim.mass = 1.0
      anim.stiffness = stiffness
      anim.damping = damping
      anim.initialVelocity = 0
      anim.fromValue = NSValue(caTransform3D: previousTransform)
      anim.toValue = NSValue(caTransform3D: targetTransform)
      anim.duration = anim.settlingDuration
      containerLayer.add(anim, forKey: "drawerBackdropSublayerScale")
    } else {
      containerLayer.removeAnimation(forKey: "drawerBackdropSublayerScale")
    }

    let videoLayer = vc.videoView.layer
    let previousOpacity = videoLayer.presentation()?.opacity ?? videoLayer.opacity
    let isOccludedLarge = (axis == .bottom && clamped >= 0.992)
    let targetOpacity: Float = isOccludedLarge ? 0.0 : Float(1.0 - metrics.dimOpacity)
    let targetCornerRadius: CGFloat = isOpen ? (axis == .trailing ? 18.0 : 20.0) : 0
    if videoLayer.masksToBounds != isOpen {
      videoLayer.masksToBounds = isOpen
    }
    videoLayer.cornerCurve = .continuous
    if abs(videoLayer.cornerRadius - targetCornerRadius) > 0.1 {
      videoLayer.cornerRadius = targetCornerRadius
    }
    let targetBorderWidth: CGFloat = isOpen ? 1.0 : 0
    if abs(videoLayer.borderWidth - targetBorderWidth) > 0.05 {
      videoLayer.borderWidth = targetBorderWidth
      videoLayer.borderColor = isOpen ? UIColor(white: 1.0, alpha: 0.20).cgColor : nil
    }
    videoLayer.opacity = targetOpacity
    if shouldAnimate {
      let fade = CASpringAnimation(keyPath: "opacity")
      fade.mass = 1.0
      fade.stiffness = stiffness
      fade.damping = damping
      fade.initialVelocity = 0
      fade.fromValue = previousOpacity
      fade.toValue = targetOpacity
      fade.duration = fade.settlingDuration
      videoLayer.add(fade, forKey: "drawerBackdropDimOpacity")
    } else {
      videoLayer.removeAnimation(forKey: "drawerBackdropDimOpacity")
    }

    CATransaction.commit()
  }

  private func applyDockDetentStage(_ stage: DockSheetDetentStage) {
    guard stage != currentDetentStage else { return }
    HapticFeedback.shared.impact(.light)
    currentDetentStage = stage

    withAnimation(DrawerAxis.swiftUISpring) {
      switch stage {
      case .collapsed:
        canvasControllerBox.controller?.isDrawerPresented = false
        showLibrarySheet = false
      case .peek, .large:
        if isKeyboardVisible {
          isKeyboardVisible = false
        }
        if !showLibrarySheet {
          launcherPresentationMode = .sessionDrawer
        }
        canvasControllerBox.controller?.isDrawerPresented = true
        librarySheetDetent = stage.presentationDetent
        showLibrarySheet = true
      }
    }
  }

  private func handleDockPanBegan() {
    guard let controller = drawerControllerBox.controller else { return }
    HapticFeedback.shared.prepare()
    suppressDockTap = true
    drawerControllerBox.isDockInteractiveDragActive = true
    if activePopover != .none {
      withAnimation(VeilMotion.dismiss) {
        activePopover = .none
      }
    }
    if isKeyboardVisible {
      isKeyboardVisible = false
    }
    launcherPresentationMode = .sessionDrawer
    session.refreshLauncherIfNeeded(maxAge: 1.0)
    hudWindowController.setDockFadeAlpha(1.0, animated: false)
    controller.beginExternalBottomDockDrag()
  }

  private func handleDockPanChanged(_ translationY: CGFloat) {
    guard let controller = drawerControllerBox.controller else { return }
    let visibleHeight = controller.updateExternalBottomDockDrag(translationY: translationY)
    let alpha: CGFloat = visibleHeight > 0.5 ? max(0.0, 1.0 - visibleHeight / 72.0) : 1.0
    hudWindowController.setDockFadeAlpha(alpha, animated: false)
  }

  private func handleDockPanEnded(translationY: CGFloat, velocityY: CGFloat) {
    guard let controller = drawerControllerBox.controller else {
      drawerControllerBox.isDockInteractiveDragActive = false
      hudWindowController.setDockFadeAlpha(1.0, animated: true)
      suppressDockTap = false
      return
    }
    controller.endExternalBottomDockDrag(translationY: translationY, velocityY: velocityY)
  }

  private func handleExternalDockDragSettled(_ targetStage: DockSheetDetentStage) {
    drawerControllerBox.isDockInteractiveDragActive = false
    switch targetStage {
    case .collapsed:
      hudWindowController.setDockFadeAlpha(1.0, animated: true)
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(120))
        if !drawerControllerBox.isDockInteractiveDragActive {
          suppressDockTap = false
        }
      }
    case .peek, .large:
      launcherPresentationMode = .sessionDrawer
      canvasControllerBox.controller?.isDrawerPresented = true
      librarySheetDetent = targetStage.presentationDetent
      currentDetentStage = targetStage
      showLibrarySheet = true
      hudWindowController.setDockFadeAlpha(1.0, animated: false)
      suppressDockTap = false
    }
  }

  private func handleTrailingEdgePanBegan() {
    guard let controller = drawerControllerBox.controller else { return }
    HapticFeedback.shared.prepare()
    suppressDockTap = true
    drawerControllerBox.isTrailingEdgeDragActive = true
    if activePopover != .none {
      withAnimation(VeilMotion.dismiss) {
        activePopover = .none
      }
    }
    if isKeyboardVisible {
      isKeyboardVisible = false
    }
    launcherPresentationMode = .sessionDrawer
    session.refreshLauncherIfNeeded(maxAge: 1.0)
    hudWindowController.setDockFadeAlpha(1.0, animated: false)
    controller.beginExternalTrailingEdgeDrag()
  }

  private func handleTrailingEdgePanChanged(_ translationX: CGFloat) {
    guard let controller = drawerControllerBox.controller else { return }
    let openWidth = controller.updateExternalTrailingEdgeDrag(translationX: translationX)
    let alpha: CGFloat = openWidth > 0.5 ? max(0.0, 1.0 - openWidth / 72.0) : 1.0
    hudWindowController.setDockFadeAlpha(alpha, animated: false)
  }

  private func handleTrailingEdgePanEnded(translationX: CGFloat, velocityX: CGFloat) {
    guard let controller = drawerControllerBox.controller else {
      drawerControllerBox.isTrailingEdgeDragActive = false
      hudWindowController.setDockFadeAlpha(1.0, animated: true)
      suppressDockTap = false
      return
    }
    controller.endExternalTrailingEdgeDrag(translationX: translationX, velocityX: velocityX)
  }

  private func handleExternalTrailingDragSettled(isOpen: Bool) {
    drawerControllerBox.isTrailingEdgeDragActive = false
    if isOpen {
      launcherPresentationMode = .sessionDrawer
      canvasControllerBox.controller?.isDrawerPresented = true
      librarySheetDetent = DockSheetDetentStage.largeDetent
      currentDetentStage = .large
      showLibrarySheet = true
      hudWindowController.setDockFadeAlpha(1.0, animated: true)
      suppressDockTap = false
    } else {
      canvasControllerBox.controller?.isDrawerPresented = false
      if showLibrarySheet {
        showLibrarySheet = false
      }
      currentDetentStage = .collapsed
      hudWindowController.setDockFadeAlpha(1.0, animated: true)
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(120))
        if !drawerControllerBox.isTrailingEdgeDragActive {
          suppressDockTap = false
        }
      }
    }
  }

  // MARK: - Mode Switch & Toast

  private func syncAutoAuthPromptPresentation() {
    guard let prompt = session.activeAuthPrompt else {
      lastAutoPresentedAuthPromptID = nil
      if isAuthSheetAutoPresented {
        isAuthSheetAutoPresented = false
        showMacAuthApprovalSheet = false
      }
      return
    }
    guard session.isActiveStreamingSession,
          session.lockedUser == nil,
          lastAutoPresentedAuthPromptID != prompt.id
    else { return }

    lastAutoPresentedAuthPromptID = prompt.id
    activePopover = .none
    if !showMacAuthApprovalSheet {
      isAuthSheetAutoPresented = true
      showMacAuthApprovalSheet = true
    }
  }

  private func resetLocalViewportZoomState(animated: Bool) {
    canvasControllerBox.controller?.resetLocalViewportZoom(animated: animated)
    if viewportZoomScale != 1.0 {
      viewportZoomScale = 1.0
    }
    if isViewportZoomed {
      isViewportZoomed = false
    }
    if zoomResetPillRect != .zero {
      zoomResetPillRect = .zero
    }
  }

  private func switchInteractionMode(to mode: InteractionMode) {
    settings.setInteractionMode(mode, for: session.activeHostKey)
    if let hostKey = session.activeHostKey, !hostKey.isEmpty {
      try? trustedStore?.updateInteractionMode(hostKey: hostKey, mode: mode)
    }
    showModeToast(mode.toastMessage)
  }

  private func showModeToast(_ message: String, symbol: String? = nil) {
    modeToastTask?.cancel()
    withAnimation(VeilMotion.panel) {
      modeToastText = message
      modeToastSymbol = symbol
    }
    modeToastTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(2.2))
      guard !Task.isCancelled else { return }
      withAnimation(VeilMotion.dismiss) {
        modeToastText = nil
        modeToastSymbol = nil
      }
    }
  }

  private func modeToastBanner(message: String) -> some View {
    Label(message, systemImage: modeToastSymbol ?? currentInteractionMode.symbolName)
      .font(.footnote.weight(.medium))
      .foregroundStyle(.primary)
      .lineLimit(2)
      .multilineTextAlignment(.center)
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .systemGlassCapsule(interactive: false)
      .accessibilityIdentifier("modeSwitchToast")
  }

  private var noDisplayableWindowMaskOverlay: some View {
    ZStack {
      Color.black.opacity(0.86)
      VStack(spacing: 10) {
        Image(systemName: "macwindow")
          .font(.system(size: 30, weight: .regular))
          .foregroundStyle(Color.white.opacity(0.54))
        Text("没有可显示的窗口")
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.76))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("noDisplayableWindowOverlay")
  }

  // MARK: - Reconnecting & Screen-Lock Bottom Card Helpers

  private func sendWakeFromReconnectBanner() async {
    guard !isSendingReconnectWake else { return }
    isSendingReconnectWake = true
    defer { isSendingReconnectWake = false }
    let result = await session.sendWakeOnLANForActiveHost()
    switch result {
    case .success(let info):
      HapticFeedback.shared.impact(.medium)
      reconnectWakeFeedback = info.summaryText
    case .failure(let error):
      reconnectWakeFeedback = error.localizedDescription
    }
  }

  // MARK: - Debug Command Hooks

  #if DEBUG
  private func handleDebugCommand(_ cmd: String) {
    if cmd == "takeControl" {
      session.takeControl()
      session.clearLaunchError()
    } else if cmd == "openMenuPopover" {
      menuNavState.reset()
      session.fetchMenuBarIfSupported()
      withAnimation(VeilMotion.panel) {
        activePopover = .menuBar
      }
    } else if cmd == "toggleMenuPopover" {
      if activePopover == .menuBar {
        withAnimation(VeilMotion.panel) {
          activePopover = .none
        }
      } else {
        menuNavState.reset()
        session.fetchMenuBarIfSupported()
        withAnimation(VeilMotion.panel) {
          activePopover = .menuBar
        }
      }
    } else if cmd.hasPrefix("menuPushTop:") {
      if let idx = Int(cmd.dropFirst("menuPushTop:".count)) {
        session.fetchMenu(index: idx)
        withAnimation(VeilMotion.panel) {
          menuNavState.pushTopMenu(index: idx)
        }
      }
    } else if cmd == "menuPop" {
      withAnimation(VeilMotion.panel) {
        menuNavState.pop()
      }
    } else if cmd == "openOpsPopover" || cmd == "openTouchBarPopover" {
      if session.hasActiveTouchBar {
        withAnimation(VeilMotion.panel) {
          activePopover = .touchBar
        }
      }
    } else if cmd.hasPrefix("pressTouchBarIndex:") {
      if let idx = Int(cmd.dropFirst("pressTouchBarIndex:".count)), idx >= 0 {
        var buttonPaths: [[Int]] = []
        for item in session.touchBarItems {
          switch item {
          case .buttons(let buttons):
            buttonPaths.append(contentsOf: buttons.filter(\.isEnabled).map(\.path))
          case .scrubber(_, let items):
            buttonPaths.append(contentsOf: items.filter(\.isEnabled).map(\.path))
          case .slider:
            break
          }
        }
        if !buttonPaths.isEmpty {
          let targetPath = buttonPaths[idx % buttonPaths.count]
          session.pressTouchBarItem(path: targetPath)
        }
      }
    } else if cmd == "toggleLandscapeSearch" {
      if showLibrarySheet {
        let willOpen = !isLandscapeSearchActive
        withAnimation(VeilMotion.control) {
          isLandscapeSearchActive = willOpen
        }
        if !willOpen {
          drawerSearchText = ""
        }
      }
    } else if cmd == "openControlCenter" {
      controlCenterSubpage = .root
      if showLibrarySheet {
        isLandscapeSearchActive = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
      }
      withAnimation(VeilMotion.panel) {
        activePopover = .controlCenter
      }
    } else if cmd == "openControlInfo" {
      withAnimation(VeilMotion.panel) {
        activePopover = .controlCenter
        controlCenterSubpage = .connectionInfo
      }
    } else if cmd.hasPrefix("pressMenuPath:") {
      let raw = String(cmd.dropFirst("pressMenuPath:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      let path = raw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
      if !path.isEmpty {
        session.pressMenuItem(path: path)
      }
    } else if cmd == "simulateMenuActionHUD" {
      session.beginMenuActionLoadingHUD()
    } else if cmd.hasPrefix("debugMenuFetchDelayMs:") {
      if let ms = Int(cmd.dropFirst("debugMenuFetchDelayMs:".count).trimmingCharacters(in: .whitespaces)) {
        session.debugMenuFetchDelayMs = max(0, ms)
      }
    } else if cmd == "debugOpenNativeMenuBar" {
      _ = NativeContextMenuDebugDriver.triggerMenuBarButton()
    } else if cmd.hasPrefix("debugOpenDockMenu:") {
      let query = String(cmd.dropFirst("debugOpenDockMenu:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      _ = NativeContextMenuDebugDriver.triggerDockContextMenu(matching: query)
    } else if cmd.hasPrefix("debugSelectMenuRow:") {
      let query = String(cmd.dropFirst("debugSelectMenuRow:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      _ = NativeContextMenuDebugDriver.selectPresentedMenuRow(matching: query)
    } else if cmd == "debugDismissNativeMenu" {
      NativeContextMenuDebugDriver.dismissAllPresentedContextMenus()
    } else if cmd.hasPrefix("debugDumpMenuTree:") {
      let fn = String(cmd.dropFirst("debugDumpMenuTree:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      NativeContextMenuDebugDriver.dumpMenuViewHierarchy(to: fn)
    } else if cmd.hasPrefix("debugPinMaskBadge:") {
      let raw = String(cmd.dropFirst("debugPinMaskBadge:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      let pin = (raw == "true" || raw == "1")
      session.debugPinMaskBadge = pin
      if !pin {
        session.hideMaskDebugBadgeImmediately()
      }
    } else if cmd.hasPrefix("debugSimulateNoTouchBar:") {
      let raw = String(cmd.dropFirst("debugSimulateNoTouchBar:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      session.debugHideTouchBarForCapture = (raw == "true" || raw == "1")
    } else if cmd.hasPrefix("debugSimulateTouchBar:") {
      let mode = String(cmd.dropFirst("debugSimulateTouchBar:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      if mode == "off" || mode == "none" {
        session.debugSetSimulatedTouchBarItems(nil)
      } else if mode == "long" {
        let items: [TouchBarItem] = [
          .buttons([TouchBarButton(path: [0], title: "完成", symbol: "checkmark", isSelected: true)]),
          .buttons([
            TouchBarButton(path: [1, 0], symbol: "chevron.backward"),
            TouchBarButton(path: [1, 1], symbol: "chevron.forward"),
          ]),
          .buttons([TouchBarButton(path: [2], title: "新建标签页", symbol: "plus")]),
          .buttons([TouchBarButton(path: [3], title: "共享", symbol: "square.and.arrow.up")]),
          .buttons([TouchBarButton(path: [4], title: "显示边栏", symbol: "sidebar.leading")]),
          .buttons([TouchBarButton(path: [5], title: "标记", symbol: "pencil.tip.crop.circle")]),
          .buttons([TouchBarButton(path: [6], title: "查找", symbol: "magnifyingglass")]),
          .buttons([TouchBarButton(path: [7], title: "放大", symbol: "plus.magnifyingglass")]),
          .buttons([TouchBarButton(path: [8], title: "缩小", symbol: "minus.magnifyingglass")]),
          .buttons([TouchBarButton(path: [9], title: "旋转", symbol: "rotate.right")]),
          .slider(TouchBarSlider(path: [10], symbol: "speaker.wave.2", value: 0.65)),
        ]
        session.debugSetSimulatedTouchBarItems(items)
      } else {
        let items: [TouchBarItem] = [
          .buttons([TouchBarButton(path: [0], title: "完成", symbol: "checkmark", isSelected: true)]),
          .buttons([
            TouchBarButton(path: [1, 0], symbol: "chevron.backward"),
            TouchBarButton(path: [1, 1], symbol: "chevron.forward"),
          ]),
          .buttons([TouchBarButton(path: [2], title: "新建标签", symbol: "plus")]),
          .buttons([TouchBarButton(path: [3], title: "标记", symbol: "pencil.tip.crop.circle")]),
          .slider(TouchBarSlider(path: [4], symbol: "sun.max", value: 0.72)),
        ]
        session.debugSetSimulatedTouchBarItems(items)
      }
    } else if cmd.hasPrefix("debugAutoOpenDrawer:") {
      let raw = String(cmd.dropFirst("debugAutoOpenDrawer:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      isAutoOpenDrawerEnabled = !(raw == "false" || raw == "0")
    } else if cmd.hasPrefix("dumpMaskHistory:") {
      let fn = String(cmd.dropFirst("dumpMaskHistory:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      struct SettledDebugReport: Codable {
        let subscribed: Bool
        let subscribeCount: Int
        let maskHistory: [MaskHideEvidenceRecord]
        let maskLogLines: [String]
        let settleLogLines: [String]
        let receivedWindowSettledEvents: [ReceivedWindowSettledEvent]
      }
      let report = SettledDebugReport(
        subscribed: session.hasSubscribedWindowSettled,
        subscribeCount: session.windowSettledSubscribeCount,
        maskHistory: session.maskHideHistory,
        maskLogLines: session.maskHideHistory.map(\.maskLogLine),
        settleLogLines: session.maskHideHistory.map(\.settleLogLine),
        receivedWindowSettledEvents: session.receivedWindowSettledEvents
      )
      if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
         let data = try? JSONEncoder().encode(report)
      {
        try? data.write(to: docs.appendingPathComponent(fn.isEmpty ? "mask-history.json" : fn), options: .atomic)
      }
    } else if cmd.hasPrefix("focusOrOpenApp:") {
      let query = String(cmd.dropFirst("focusOrOpenApp:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !query.isEmpty else { return }
      let matchingWindows = (session.launcher?.windows ?? []).filter {
        $0.appName.localizedCaseInsensitiveContains(query)
          || ($0.appPath ?? "").localizedCaseInsensitiveContains(query)
      }
      if let win = matchingWindows.max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
        session.showWindow(id: win.id, pid: win.pid, appPath: win.appPath, displayName: win.appName)
      } else if let dock = session.launcher?.dock.first(where: {
        $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
      }) {
        session.openApp(path: dock.path, displayName: dock.name)
      } else if let app = session.launcher?.apps.first(where: {
        $0.name.localizedCaseInsensitiveContains(query)
          || $0.fileName.localizedCaseInsensitiveContains(query)
          || $0.path.localizedCaseInsensitiveContains(query)
      }) {
        session.openApp(path: app.path, displayName: app.name)
      } else if query.hasPrefix("/") {
        session.openApp(path: query)
      }
    } else if cmd == "clearLaunchError" {
      session.clearLaunchError()
    } else if cmd == "openClipboardSheet" {
      if showLibrarySheet {
        showLibrarySheet = false
      }
      activePopover = .none
      showClipboardSheet = true
    } else if cmd == "openMacAuthApprovalSheet" {
      if showLibrarySheet {
        showLibrarySheet = false
      }
      activePopover = .none
      showMacAuthApprovalSheet = true
    } else if cmd == "openFileTransferSheet" {
      if showLibrarySheet {
        showLibrarySheet = false
      }
      activePopover = .none
      showFileTransferSheet = true
    } else if cmd == "openSettingsSheet" {
      if showLibrarySheet {
        showLibrarySheet = false
      }
      activePopover = .none
      showSettingsSheet = true
    } else if cmd.hasPrefix("debugCopyToPasteboard:") {
      let text = String(cmd.dropFirst("debugCopyToPasteboard:".count))
      UIPasteboard.general.string = text
    } else if cmd == "closePopovers" {
      withAnimation(VeilMotion.panel) {
        activePopover = .none
      }
    } else if cmd == "openLibrary" || cmd == "openDrawer" || cmd == "setDetent:peek" || cmd == "setDetent:medium" {
      openLibrarySheet(detent: DockSheetDetentStage.peekDetent)
    } else if cmd == "setDetent:large" {
      openLibrarySheet(detent: DockSheetDetentStage.largeDetent)
    } else if cmd == "stepDetentUp" {
      applyDockDetentStage(currentDetentStage.steppedUp)
    } else if cmd == "stepDetentDown" {
      applyDockDetentStage(currentDetentStage.steppedDown)
    } else if cmd == "closeLibrary" || cmd == "closeDrawer" || cmd == "setDetent:collapsed" {
      closeLibrarySheet()
    } else if cmd.hasPrefix("simulateDockPanMidDrag:") {
      let raw = String(cmd.dropFirst("simulateDockPanMidDrag:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      let targetH = Double(raw) ?? 240
      handleDockPanBegan()
      dockPanDebugSimBox.start(
        mode: "mid:\(targetH)",
        onUpdate: { tY in handleDockPanChanged(tY) },
        onFinish: { tY, vY in handleDockPanEnded(translationY: tY, velocityY: vY) }
      )
    } else if cmd == "simulateDockPanToPeek" {
      handleDockPanBegan()
      dockPanDebugSimBox.start(
        mode: "toPeek",
        onUpdate: { tY in handleDockPanChanged(tY) },
        onFinish: { tY, vY in handleDockPanEnded(translationY: tY, velocityY: vY) }
      )
    } else if cmd == "simulateDockPanToLarge" {
      handleDockPanBegan()
      dockPanDebugSimBox.start(
        mode: "toLarge",
        onUpdate: { tY in handleDockPanChanged(tY) },
        onFinish: { tY, vY in handleDockPanEnded(translationY: tY, velocityY: vY) }
      )
    } else if cmd == "simulateDockPanCancelBack" {
      handleDockPanBegan()
      dockPanDebugSimBox.start(
        mode: "cancel",
        onUpdate: { tY in handleDockPanChanged(tY) },
        onFinish: { tY, vY in handleDockPanEnded(translationY: tY, velocityY: vY) }
      )
    } else if cmd == "simulateDockPanRelease" {
      let currentH = drawerControllerBox.controller?.debugBottomVisibleHeight ?? 0
      dockPanDebugSimBox.stop()
      handleDockPanEnded(translationY: -currentH, velocityY: 0)
    } else if cmd == "tapDockLibraryButton" {
      if !suppressDockTap {
        if showLibrarySheet {
          closeLibrarySheet()
        } else {
          openLibrarySheet(detent: DockSheetDetentStage.peekDetent)
        }
      }
    } else if cmd.hasPrefix("dumpDrawerState:") {
      let fileName = String(cmd.dropFirst("dumpDrawerState:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      struct DrawerDebugState: Codable {
        let showLibrarySheet: Bool
        let currentDetentStage: String
        let launcherPresentationMode: String
        let isDockInteractiveDragActive: Bool
        let suppressDockTap: Bool
        let dockFadeVisibleHeight: CGFloat
        let bottomVisibleHeight: CGFloat
        let appliedStage: String
        let isAppliedPresented: Bool
        let isExternalDockDragActive: Bool
        let isHUDOverlayVisible: Bool
        let bottomBarRect: [CGFloat]
        let hudInteractiveRects: [[CGFloat]]
        let portraitDockPanHitRects: [[CGFloat]]
        let hudHitTestsGrabberCenter: Bool
        let hudHitTestsBarCenter: Bool
        let hudHitTestsVideoAboveGrabber: Bool
      }
      let stageName: (DockSheetDetentStage) -> String = { s in
        switch s {
        case .collapsed: "collapsed"
        case .peek: "peek"
        case .large: "large"
        }
      }
      let hudWin = hudWindowController.window
      let grabberHit: Bool = {
        guard !bottomBarRect.isEmpty, let hudWin else { return false }
        let probe = CGPoint(x: bottomBarRect.midX, y: bottomBarRect.minY - 6)
        return hudWin.hitTest(probe, with: nil) != nil
      }()
      let barHit: Bool = {
        guard !bottomBarRect.isEmpty, let hudWin else { return false }
        let probe = CGPoint(x: bottomBarRect.minX + 80, y: bottomBarRect.midY)
        return hudWin.hitTest(probe, with: nil) != nil
      }()
      let videoAboveGrabberHit: Bool = {
        guard !bottomBarRect.isEmpty, let hudWin else { return false }
        let probe = CGPoint(x: bottomBarRect.midX, y: bottomBarRect.minY - 36)
        return hudWin.hitTest(probe, with: nil) != nil
      }()
      let dc = drawerControllerBox.controller
      let state = DrawerDebugState(
        showLibrarySheet: showLibrarySheet,
        currentDetentStage: stageName(currentDetentStage),
        launcherPresentationMode: launcherPresentationMode == .fullScreenEntry ? "fullScreenEntry" : "sessionDrawer",
        isDockInteractiveDragActive: drawerControllerBox.isDockInteractiveDragActive,
        suppressDockTap: suppressDockTap,
        dockFadeVisibleHeight: dc?.debugBottomVisibleHeight ?? 0,
        bottomVisibleHeight: dc?.debugBottomVisibleHeight ?? -1,
        appliedStage: dc.map { stageName($0.debugAppliedStage) } ?? "none",
        isAppliedPresented: dc?.debugIsAppliedPresented ?? false,
        isExternalDockDragActive: dc?.debugIsExternalDockDragActive ?? false,
        isHUDOverlayVisible: hudWin != nil && hudWin?.isHidden == false,
        bottomBarRect: [bottomBarRect.minX, bottomBarRect.minY, bottomBarRect.width, bottomBarRect.height],
        hudInteractiveRects: hudInteractiveWindowRects.map { [$0.minX, $0.minY, $0.width, $0.height] },
        portraitDockPanHitRects: hudWindowController.portraitDockPanHitRects.map { [$0.minX, $0.minY, $0.width, $0.height] },
        hudHitTestsGrabberCenter: grabberHit,
        hudHitTestsBarCenter: barHit,
        hudHitTestsVideoAboveGrabber: videoAboveGrabberHit
      )
      if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
         let data = try? JSONEncoder().encode(state)
      {
        try? data.write(to: docs.appendingPathComponent(fileName.isEmpty ? "drawer-state.json" : fileName), options: .atomic)
      }
    } else if cmd == "openDiagnostics" {
      activePopover = .none
      showDiagnosticsSheet = true
    } else if cmd == "openSettings" {
      activePopover = .none
      showSettingsSheet = true
    } else if cmd == "toggleKeyboard" {
      if activePopover != .none {
        activePopover = .none
      }
      isKeyboardVisible.toggle()
    } else if cmd == "showKeyboard" {
      if activePopover != .none {
        activePopover = .none
      }
      isKeyboardVisible = true
    } else if cmd == "hideKeyboard" {
      isKeyboardVisible = false
      canvasControllerBox.controller?.setSoftKeyboardVisible(false)
    } else if cmd.hasPrefix("simulateTextInputFocus:") {
      let spec = String(cmd.dropFirst("simulateTextInputFocus:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      if let state = Self.parseDebugTextInputState(spec) {
        session.handleControlResponseForTesting(.textInputFocus(state: state))
      }
    } else if cmd.hasPrefix("simulateTextInputMoved:") {
      let spec = String(cmd.dropFirst("simulateTextInputMoved:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      if let state = Self.parseDebugTextInputState(spec) {
        session.handleControlResponseForTesting(.textInputMoved(state: state))
      }
    } else if cmd == "simulateTextInputBlur" {
      session.handleControlResponseForTesting(.textInputFocus(state: nil))
    } else if cmd.hasPrefix("simulateKeyboardFrame:") {
      let parts = cmd.dropFirst("simulateKeyboardFrame:".count).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
      if parts.count == 2, let vc = canvasControllerBox.controller {
        let topY = CGFloat(parts[0])
        let height = CGFloat(parts[1])
        vc.handleKeyboardFrameChangeForTesting(
          endFrameInView: CGRect(x: 0, y: topY, width: vc.view.bounds.width, height: height),
          isHiding: false,
          duration: 0.25
        )
      }
    } else if cmd == "simulateKeyboardHide" {
      if let vc = canvasControllerBox.controller {
        vc.handleKeyboardFrameChangeForTesting(
          endFrameInView: CGRect(x: 0, y: vc.view.bounds.maxY, width: vc.view.bounds.width, height: 0),
          isHiding: true,
          duration: 0.25
        )
      }
      isKeyboardVisible = false
    } else if cmd == "triggerShortcut:cmd_c" {
      session.sendKeyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("c").value))
    } else if cmd == "triggerShortcut:cmd_v" {
      session.sendKeyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("v").value))
    } else if cmd.hasPrefix("accessoryTapModifier:") {
      let raw = cmd.dropFirst("accessoryTapModifier:".count).trimmingCharacters(in: .whitespacesAndNewlines)
      let keysym: UInt32? = switch raw {
      case "ctrl", "control": Keysym.controlLeft
      case "opt", "option", "alt": Keysym.optionLeft
      case "cmd", "command": Keysym.commandLeft
      case "shift": Keysym.shiftLeft
      default: UInt32(raw)
      }
      if let keysym,
         let bar = canvasControllerBox.controller?.debugInputAccessoryBar,
         let btn = bar.modifierButtons[keysym]
      {
        btn.sendActions(for: .touchUpInside)
      }
    } else if cmd.hasPrefix("accessoryHighlight:") {
      let raw = cmd.dropFirst("accessoryHighlight:".count).trimmingCharacters(in: .whitespacesAndNewlines)
      if let idx = Int(raw),
         let bar = canvasControllerBox.controller?.debugInputAccessoryBar,
         bar.shortcutButtons.indices.contains(idx)
      {
        let btn = bar.shortcutButtons[idx]
        btn.isHighlighted = true
        btn.setNeedsUpdateConfiguration()
        btn.updateConfiguration()
      }
    } else if cmd.hasPrefix("accessoryUnhighlight:") {
      let raw = cmd.dropFirst("accessoryUnhighlight:".count).trimmingCharacters(in: .whitespacesAndNewlines)
      if let idx = Int(raw),
         let bar = canvasControllerBox.controller?.debugInputAccessoryBar,
         bar.shortcutButtons.indices.contains(idx)
      {
        let btn = bar.shortcutButtons[idx]
        btn.isHighlighted = false
        btn.setNeedsUpdateConfiguration()
        btn.updateConfiguration()
      }
    } else if cmd.hasPrefix("accessoryScrollX:") {
      let raw = cmd.dropFirst("accessoryScrollX:".count).trimmingCharacters(in: .whitespacesAndNewlines)
      if let x = Double(raw),
         let bar = canvasControllerBox.controller?.debugInputAccessoryBar
      {
        bar.scrollView.setContentOffset(CGPoint(x: x, y: 0), animated: false)
      }
    } else if cmd == "accessoryTapDismiss" {
      canvasControllerBox.controller?.debugInputAccessoryBar?.dismissButton.sendActions(for: .touchUpInside)
    } else if cmd == "setScaleMode:fill" {
      settings.videoScaleMode = .aspectFill
    } else if cmd == "setScaleMode:fit" {
      settings.videoScaleMode = .aspectFit
    } else if cmd.hasPrefix("closeWindow:") {
      // Real close path, minus the finger: the library's context-menu button calls the same method.
      let raw = cmd.dropFirst("closeWindow:".count).trimmingCharacters(in: .whitespacesAndNewlines)
      let windows = (session.launcher?.windows ?? []).map { window in
        RunningWindowItem(window: window, isActiveOnSession: window.id == session.activeWindow?.id)
      }
      if let index = Int(raw), windows.indices.contains(index) {
        session.closeWindow(windows[index])
      }
    } else if cmd.hasPrefix("dumpWindows:") {
      let fileName = cmd.dropFirst("dumpWindows:".count).trimmingCharacters(in: .whitespacesAndNewlines)
      let windows = session.launcher?.windows ?? []
      let lines = ["count=\(windows.count)", "pending=\(session.pendingClosingWindowIDs.count)"]
        + windows.map { "\($0.id) pid=\($0.pid) \($0.appName) | \($0.title)" }
      if let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
        .appendingPathComponent(fileName) {
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
      }
    } else if cmd == "disconnectViaControlCenter" {
      activePopover = .none
      triggerDisconnectCollapseIfNeeded()
      session.disconnect()
    } else if cmd.hasPrefix("dumpLayoutMetrics:") {
      let fileName = String(cmd.dropFirst("dumpLayoutMetrics:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      let scene = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.session.role == .windowApplication }
      let mainWindows = scene?.windows.filter { !($0 is PassthroughHUDWindow) } ?? []
      let keyWindow = mainWindows.first(where: \.isKeyWindow) ?? mainWindows.first
      let screenBounds = scene?.screen.bounds ?? CGRect(x: 0, y: 0, width: 402, height: 874)
      let insets = keyWindow?.safeAreaInsets ?? .zero
      let windowSafeFrame = keyWindow?.safeAreaLayoutGuide.layoutFrame ?? .zero

      let vc = canvasControllerBox.controller
      let containerInWindow = vc.map { $0.videoContainerView.convert($0.videoContainerView.bounds, to: nil) } ?? .zero
      let vcMatchesGuide = vc.map { $0.videoContainerView.frame == $0.view.safeAreaLayoutGuide.layoutFrame } ?? false

      let hudWin = hudWindowController.window
      let orientation = scene?.effectiveGeometry.interfaceOrientation ?? .unknown
      let orientationName: String = switch orientation {
      case .portrait: "portrait"
      case .portraitUpsideDown: "portraitUpsideDown"
      case .landscapeLeft: "landscapeLeft"
      case .landscapeRight: "landscapeRight"
      default: "unknown"
      }
      let cutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
        interfaceOrientation: orientation,
        safeAreaLeading: insets.left,
        safeAreaTrailing: insets.right
      )
      let landscapeRightRail: LandscapeRailGeometry? = (screenBounds.width > screenBounds.height)
        ? SessionBottomBarLayout.rightRailGeometry(
          screenHeight: screenBounds.height,
          showsTouchBar: session.hasActiveTouchBar,
          trailingCutoutInset: cutout.trailing,
          isDrawerPresented: showLibrarySheet
        )
        : nil
      let moreProbePoint: CGPoint = {
        if let rail = landscapeRightRail {
          let moreFrame = rail.buttonFrame(
            at: max(0, rail.buttonCount - 1),
            inScreenWidth: screenBounds.width,
            isLeading: false
          )
          return CGPoint(x: moreFrame.midX, y: moreFrame.midY)
        } else {
          let bottomPad = SessionBottomBarLayout.bottomPaddingFromScreenEdge(safeAreaBottom: insets.bottom, isLandscape: false)
          return CGPoint(
            x: screenBounds.width - SessionBottomBarLayout.horizontalMargin - SessionBottomBarLayout.moreButtonDiameter * 0.5,
            y: screenBounds.height - bottomPad - SessionBottomBarLayout.moreButtonDiameter * 0.5
          )
        }
      }()
      let hudHitsMore = hudWin?.hitTest(moreProbePoint, with: nil) != nil
      let hudHitsLeadingShortcuts = false
      let hudHitsZoomResetPill: Bool = {
        guard !zoomResetPillRect.isEmpty, let hudWin else { return false }
        let probe = CGPoint(x: zoomResetPillRect.midX, y: zoomResetPillRect.midY)
        return hudWin.hitTest(probe, with: nil) != nil
      }()

      let anchorDir = SessionBottomBarLayout.popoverAnchorDirection(screenSize: screenBounds.size)
      let snapshot = SessionLayoutMetricsSnapshot(
        screenWidth: screenBounds.width,
        screenHeight: screenBounds.height,
        safeAreaTop: insets.top,
        safeAreaBottom: insets.bottom,
        safeAreaLeading: insets.left,
        safeAreaTrailing: insets.right,
        interfaceOrientation: orientationName,
        leadingCutoutInset: cutout.leading,
        trailingCutoutInset: cutout.trailing,
        videoContainerFrameInWindow: [
          containerInWindow.minX,
          containerInWindow.minY,
          containerInWindow.width,
          containerInWindow.height,
        ],
        safeAreaLayoutFrameInWindow: [
          windowSafeFrame.minX,
          windowSafeFrame.minY,
          windowSafeFrame.width,
          windowSafeFrame.height,
        ],
        videoContainerMatchesSafeAreaLayoutFrame: vcMatchesGuide,
        bottomBarRect: [bottomBarRect.minX, bottomBarRect.minY, bottomBarRect.width, bottomBarRect.height],
        leadingRailRect: [leadingRailRect.minX, leadingRailRect.minY, leadingRailRect.width, leadingRailRect.height],
        hudInteractiveRects: hudInteractiveWindowRects.map { [$0.minX, $0.minY, $0.width, $0.height] },
        popoverRect: [popoverRect.minX, popoverRect.minY, popoverRect.width, popoverRect.height],
        popoverAnchorDirection: anchorDir == .trailing ? "trailing" : "bottom",
        hudWindowLevel: hudWin?.windowLevel.rawValue ?? 0,
        mainWindowLevel: keyWindow?.windowLevel.rawValue ?? 0,
        hudHitTestsMoreButton: hudHitsMore,
        hudHitTestsLeadingShortcuts: hudHitsLeadingShortcuts,
        isReconfiguring: session.isReconfiguring,
        committedDisplayWidth: session.committedDisplaySize?.width ?? session.displaySize?.width ?? 0,
        committedDisplayHeight: session.committedDisplaySize?.height ?? session.displaySize?.height ?? 0,
        isKeyboardVisible: effectiveKeyboardVisible,
        isSoftKeyboardState: isKeyboardVisible,
        isSystemKeyboardState: isSystemKeyboardVisible,
        isInputFirstResponder: vc?.isInputFirstResponder ?? false,
        isHUDOverlayVisible: hudWin != nil && hudWin?.isHidden == false,
        keyboardAvoidanceOffsetY: vc?.keyboardAvoidanceOffsetY ?? 0,
        keyboardTopY: vc?.keyboardTopYInView ?? screenBounds.height,
        keyboardEvents: vc?.debugKeyboardEventLog ?? [],
        hasTextInputState: session.textInputState != nil,
        textInputFrame: session.textInputState.map { [
          $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height,
        ] },
        textInputEventSequence: session.textInputEventSequence,
        textInputEventKind: SessionLayoutMetricsSnapshot.name(for: session.lastTextInputEventKind),
        isAutoShowKeyboardEnabled: settings.autoShowKeyboardOnTextInput,
        keyboardAutoShowLastHandledSequence: keyboardAutoShow.lastHandledSequence,
        keyboardAutoShowLastDecision: keyboardAutoShow.lastDecision.map { decision in
          switch decision {
          case .show: "show"
          case .ignore(let reason): "ignore:\(reason.rawValue)"
          }
        },
        activeDesktopMode: session.activeDesktopMode == .fullDesktop ? "fullDesktop" : "singleApp",
        preferredBuiltInDesktopMode: session.preferredBuiltInDesktopMode == .fullDesktop ? "fullDesktop" : "singleApp",
        effectiveVideoScaleMode: effectiveBuiltInVideoScaleMode == .aspectFit ? "aspectFit" : "aspectFill",
        isReconnectBannerVisible: isReconnectBannerVisible,
        isLaunchErrorCardVisible: isLaunchErrorCardVisible,
        showIslandDisconnectConfirm: showIslandDisconnectConfirm,
        viewportZoomScale: vc?.viewportZoomScale ?? 1.0,
        viewportZoomTranslation: [
          vc?.viewportZoomTranslation.x ?? 0,
          vc?.viewportZoomTranslation.y ?? 0,
        ],
        isViewportZoomed: vc?.isLocalViewportZoomed ?? false,
        zoomResetPillRect: [
          zoomResetPillRect.minX,
          zoomResetPillRect.minY,
          zoomResetPillRect.width,
          zoomResetPillRect.height,
        ],
        hudHitTestsZoomResetPill: hudHitsZoomResetPill,
        lastMappedTapNormalized: vc?.debugLastMappedTapNormalized.map { [$0.x, $0.y] },
        magnifyEventCount: vc?.debugMagnifyEventCount ?? 0
      )
      if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
         let data = try? JSONEncoder().encode(snapshot)
      {
        let outName = fileName.isEmpty ? "layout-metrics.json" : fileName
        try? data.write(to: docs.appendingPathComponent(outName), options: .atomic)
      }
    } else if cmd == "setDesktopMode:fullDesktop" {
      if session.activeHostKey == "debug-sim-host" {
        session.debugSetSimulatedDesktopMode(.fullDesktop)
      } else {
        switchBuiltInDesktopMode(to: .fullDesktop)
      }
    } else if cmd == "setDesktopMode:singleApp" {
      if session.activeHostKey == "debug-sim-host" {
        session.debugSetSimulatedDesktopMode(.singleApp)
      } else {
        switchBuiltInDesktopMode(to: .singleApp)
      }
    } else if cmd == "resetDebugCounters" {
      canvasControllerBox.controller?.resetDebugZoomCountersForTesting()
    } else if cmd == "tapZoomResetPill" {
      canvasControllerBox.controller?.resetLocalViewportZoom(animated: true)
    } else if cmd.hasPrefix("routedTouchPinch:") {
      let parts = cmd.dropFirst("routedTouchPinch:".count).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
      if parts.count >= 3, let vc = canvasControllerBox.controller {
        vc.performTouchPinchRoutingForTesting(
          scale: CGFloat(parts[0]),
          anchorNormalized: CGPoint(x: parts[1], y: parts[2])
        )
      }
    } else if cmd.hasPrefix("localZoomPinch:") {
      let parts = cmd.dropFirst("localZoomPinch:".count).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
      if parts.count >= 3, let vc = canvasControllerBox.controller {
        let scale = CGFloat(parts[0])
        let ax = CGFloat(parts[1])
        let ay = CGFloat(parts[2])
        let panDx = parts.count > 3 ? CGFloat(parts[3]) : 0
        let panDy = parts.count > 4 ? CGFloat(parts[4]) : 0
        let mapper = vc.currentViewportCoordinateMapper()
        let startMid = mapper.viewPoint(fromNormalized: CGPoint(x: ax, y: ay))
        let endMid = CGPoint(x: startMid.x + panDx, y: startMid.y + panDy)
        vc.performLocalViewportPinchForTesting(scaleRatio: scale, fromMidpoint: startMid, toMidpoint: endMid, release: true)
      }
    } else if cmd.hasPrefix("localZoomPan:") {
      let parts = cmd.dropFirst("localZoomPan:".count).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
      if parts.count == 2, let vc = canvasControllerBox.controller {
        vc.performLocalViewportPanForTesting(delta: CGPoint(x: parts[0], y: parts[1]))
      }
    } else if cmd.hasPrefix("tapScreenPoint:") {
      let parts = cmd.dropFirst("tapScreenPoint:".count).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
      if parts.count == 2, let vc = canvasControllerBox.controller {
        vc.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: parts[0], y: parts[1]))
      }
    } else if cmd == "simulateReconnecting" {
      activePopover = .none
      showLibrarySheet = false
      lastReconnectAttempt = 2
      lastReconnectReason = "正在尝试连接 192.168.1.100:5988"
      lastReconnectRouteText = "局域网 · 192.168.1.100"
      debugForceReconnectFailedMessage = nil
      debugForceReconnectBannerVisible = true
      withAnimation(VeilMotion.emphasis) {
        isReconnectBannerVisible = true
      }
    } else if cmd == "clearSimulatedReconnecting" {
      debugForceReconnectBannerVisible = false
      debugForceReconnectFailedMessage = nil
      syncReconnectBannerState()
    } else if cmd == "simulateReconnectFailed" {
      activePopover = .none
      showLibrarySheet = false
      lastReconnectRouteText = "Cloudflare · 远程信令"
      debugForceReconnectBannerVisible = false
      debugForceReconnectFailedMessage = "等待 Mac 恢复已超时，请确认 Mac 已开机并运行 VeilHost 后重试。"
      withAnimation(VeilMotion.emphasis) {
        isReconnectBannerVisible = true
      }
    } else if cmd == "clearSimulatedReconnectFailed" {
      debugForceReconnectFailedMessage = nil
      syncReconnectBannerState()
    } else if cmd == "simulateLaunchError" {
      activePopover = .none
      showLibrarySheet = false
      session.debugSimulateLaunchErrorForTesting(
        appName: "Safari 浏览器",
        message: "宿主未能启动该应用窗口，请确认权限或稍后重试。"
      )
    } else if cmd == "clearLaunchError" {
      session.clearLaunchError()
    } else if cmd == "simulateDisconnectConfirm" {
      activePopover = .none
      showLibrarySheet = false
      withAnimation(VeilMotion.emphasis) {
        showIslandDisconnectConfirm = true
      }
    } else if cmd == "clearDisconnectConfirm" {
      withAnimation(VeilMotion.emphasis) {
        showIslandDisconnectConfirm = false
      }
    } else if cmd == "setMode:touchscreen" {
      switchInteractionMode(to: .touchscreen)
    } else if cmd == "setMode:trackpad" {
      switchInteractionMode(to: .trackpad)
    } else if cmd == "toggleMode" {
      switchInteractionMode(to: currentInteractionMode.toggled)
    } else if cmd == "togglePointerVisible" {
      settings.isTrackpadPointerHidden.toggle()
    } else if cmd.hasPrefix("trackpadRealTap:") {
      let parts = cmd.dropFirst("trackpadRealTap:".count).split(separator: ",")
      if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
        canvasControllerBox.controller?.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: x, y: y))
      }
    } else if cmd.hasPrefix("touchTap:") {
      let parts = cmd.dropFirst("touchTap:".count).split(separator: ",")
      if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
        canvasControllerBox.controller?.performTouchTapForTesting(normalized: CGPoint(x: x, y: y))
      }
    } else if cmd.hasPrefix("touchDoubleTap:") {
      let parts = cmd.dropFirst("touchDoubleTap:".count).split(separator: ",")
      if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
        canvasControllerBox.controller?.performTouchDoubleTapForTesting(normalized: CGPoint(x: x, y: y))
      }
    } else if cmd.hasPrefix("touchRightClick:") {
      let parts = cmd.dropFirst("touchRightClick:".count).split(separator: ",")
      if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
        canvasControllerBox.controller?.performTouchLongPressRightClickForTesting(normalized: CGPoint(x: x, y: y))
      }
    } else if cmd.hasPrefix("touchScroll:") {
      let parts = cmd.dropFirst("touchScroll:".count).split(separator: ",")
      if parts.count >= 3, let x = Double(parts[0]), let y = Double(parts[1]), let dy = Double(parts[2]) {
        let vy = parts.count > 3 ? (Double(parts[3]) ?? -600) : -600
        canvasControllerBox.controller?.performTouchScrollForTesting(
          anchor: CGPoint(x: x, y: y),
          deltaY: dy,
          velocityY: vy
        )
      }
    } else if cmd.hasPrefix("touchPinch:") {
      let parts = cmd.dropFirst("touchPinch:".count).split(separator: ",")
      if parts.count >= 3, let scale = Double(parts[0]), let ax = Double(parts[1]), let ay = Double(parts[2]) {
        let steps = parts.count > 3 ? max(1, Int(parts[3]) ?? 1) : 1
        canvasControllerBox.controller?.performTouchPinchForTesting(
          scale: scale,
          anchor: CGPoint(x: ax, y: ay),
          steps: steps
        )
      }
    } else if cmd.hasPrefix("trackpadPinch:") {
      let parts = cmd.dropFirst("trackpadPinch:".count).split(separator: ",")
      if let scale = parts.first.flatMap({ Double($0) }) {
        let steps = parts.count > 1 ? max(1, Int(parts[1]) ?? 1) : 1
        canvasControllerBox.controller?.performTrackpadMagnifyForTesting(scale: scale, steps: steps)
      }
    } else if cmd.hasPrefix("trackpadScroll:") {
      let parts = cmd.dropFirst("trackpadScroll:".count).split(separator: ",")
      if let dy = parts.first.flatMap({ Double($0) }) {
        let vy = parts.count > 1 ? (Double(parts[1]) ?? -600) : -600
        let steps = parts.count > 2 ? max(1, Int(parts[2]) ?? 1) : 1
        canvasControllerBox.controller?.performTrackpadScrollForTesting(deltaY: dy, velocityY: vy, steps: steps)
      }
    } else if cmd.hasPrefix("trackpadGlide:") {
      let parts = cmd.dropFirst("trackpadGlide:".count).split(separator: ",")
      if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
        canvasControllerBox.controller?.performTrackpadGlideForTesting(to: CGPoint(x: x, y: y))
      }
    } else if cmd == "trackpadClick" {
      canvasControllerBox.controller?.performTrackpadClickForTesting()
    } else if cmd == "trackpadDoubleClick" {
      canvasControllerBox.controller?.performTrackpadDoubleClickForTesting()
    } else if cmd == "trackpadRightClick" {
      canvasControllerBox.controller?.performTrackpadRightClickForTesting()
    }
  }

  private static func parseDebugTextInputState(_ spec: String) -> TextInputState? {
    let sections = spec.split(separator: "|", omittingEmptySubsequences: false)
    guard let framePart = sections.first else { return nil }
    let frameVals = framePart.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard frameVals.count == 4 else { return nil }
    let frame = CGRect(x: frameVals[0], y: frameVals[1], width: frameVals[2], height: frameVals[3])
    var caret: CGRect? = nil
    if sections.count > 1 {
      let caretVals = sections[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
      if caretVals.count == 4 {
        caret = CGRect(x: caretVals[0], y: caretVals[1], width: caretVals[2], height: caretVals[3])
      }
    }
    return TextInputState(frame: frame, caret: caret)
  }
  #endif

  // MARK: - Screenshot Annotate & Share

  private func registerScreenshotShareHandler() {
    ScreenshotShareCoordinator.shared.onRequestCapture = {
      captureAndPresentScreenshotShare()
    }
  }

  private func captureAndPresentScreenshotShare() {
    activePopover = .none
    let wasDrawerOpen = showLibrarySheet
    if !wasDrawerOpen {
      presentScreenshotAnnotateSheetFromLiveFrame()
      return
    }
    showLibrarySheet = false
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(220))
      presentScreenshotAnnotateSheetFromLiveFrame()
    }
  }

  private func presentScreenshotAnnotateSheetFromLiveFrame() {
    guard session.isActiveStreamingSession || session.receivedVideoFrames > 0 else {
      showModeToast("当前未在实时会话中", symbol: "exclamationmark.circle")
      return
    }
    let capturedImage = canvasControllerBox.controller?.videoView.captureCurrentFrameImage()
      ?? session.initialVideoFrameImage
      ?? initialPreviewImage
    guard let image = capturedImage else {
      showModeToast("暂时无法截取当前画面，请稍后再试", symbol: "exclamationmark.circle")
      return
    }
    screenshotShareSession = ScreenshotAnnotateSession(image: image)
  }

  // MARK: - Symmetric Disconnect Collapse, Launch Transition & Debounced Reconnect (#4 / #5 / #9)

  private func triggerDisconnectCollapseIfNeeded() {
    dismissWindowLaunchTransition(animated: false)
    externalDisplayCoordinator.detachSession(canvas: canvasControllerBox.controller)
    reconnectBannerHideTask?.cancel()
    reconnectBannerHideTask = nil
    isReconnectBannerVisible = false
    activePopover = .none
    if showLibrarySheet {
      showLibrarySheet = false
    }
    hudWindowController.teardown()
    let snapshot = canvasControllerBox.controller?.captureCanvasSnapshotInWindow()
      ?? (image: nil, frameInWindow: nil)
    onPrepareDisconnectCollapse?(
      snapshot.image ?? session.initialVideoFrameImage ?? initialPreviewImage,
      snapshot.frameInWindow
    )
  }

  private func startWindowLaunchTransition(_ intent: WindowLaunchTransitionIntent) {
    launchTransitionCleanupTask?.cancel()
    launchTransitionCleanupTask = nil
    launchTransitionSafetyTask?.cancel()
    launchTransitionSafetyTask = nil

    if externalDisplayCoordinator.isOutputtingToExternalDisplay {
      activePopover = .none
      if showLibrarySheet {
        showLibrarySheet = false
      }
      activeLaunchTransition = nil
      return
    }

    let snapshot = canvasControllerBox.controller?.captureCanvasSnapshotInWindow()
      ?? (image: nil, frameInWindow: nil)
    let targetRect: CGRect = if let rect = snapshot.frameInWindow, rect.width > 10, rect.height > 10 {
      rect
    } else {
      CGRect(origin: .zero, size: containerScreenSize)
    }

    activePopover = .none
    if showLibrarySheet {
      showLibrarySheet = false
    }

    let transitionID = intent.id
    activeLaunchTransition = ActiveLaunchTransitionState(
      id: transitionID,
      intent: intent,
      previousFrameImage: snapshot.image ?? session.initialVideoFrameImage ?? initialPreviewImage,
      targetCanvasRect: targetRect,
      isExpanded: false,
      opacity: 1.0
    )

    Task { @MainActor in
      await Task.yield()
      guard activeLaunchTransition?.id == transitionID else { return }
      withAnimation(.smooth(duration: 0.24, extraBounce: 0)) {
        activeLaunchTransition?.isExpanded = true
      }
    }

    launchTransitionSafetyTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(600))
      guard !Task.isCancelled, activeLaunchTransition?.id == transitionID else { return }
      if !session.isLaunchTransitionMaskActive, session.launchState == .idle {
        dismissWindowLaunchTransition(animated: true)
        return
      }
      try? await Task.sleep(for: .seconds(16.0))
      guard !Task.isCancelled, activeLaunchTransition?.id == transitionID else { return }
      dismissWindowLaunchTransition(animated: true)
    }
  }

  private func dismissWindowLaunchTransition(animated: Bool) {
    launchTransitionSafetyTask?.cancel()
    launchTransitionSafetyTask = nil
    launchTransitionCleanupTask?.cancel()
    launchTransitionCleanupTask = nil

    guard let currentID = activeLaunchTransition?.id else { return }
    if !animated {
      activeLaunchTransition = nil
      return
    }
    withAnimation(VeilMotion.dismiss) {
      activeLaunchTransition?.opacity = 0
    }
    launchTransitionCleanupTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(220))
      guard !Task.isCancelled, activeLaunchTransition?.id == currentID else { return }
      activeLaunchTransition = nil
    }
  }

  private func syncReconnectBannerState() {
    if let liveRoute = ConnectionRouteDescriptor.resolve(
      routeSource: session.routeSource,
      pathKind: session.pathKind,
      peerIP: session.activePeerIP,
      endpointHost: session.activeEndpoint?.host ?? session.currentDialingEndpoint?.host,
      fallbackHost: session.activeTrustedHost?.addresses.first?.host
    )?.displayText, !liveRoute.isEmpty {
      lastReconnectRouteText = liveRoute
    }

    #if DEBUG
    if debugForceReconnectBannerVisible || debugForceReconnectFailedMessage != nil {
      if !isReconnectBannerVisible {
        isReconnectBannerVisible = true
      }
      return
    }
    #endif
    let isReconnectingNow: Bool = switch session.state {
    case .reconnecting(let attempt, let reason):
      {
        lastReconnectAttempt = max(1, attempt)
        if let target = session.reconnectDialTarget, !target.isEmpty {
          lastReconnectReason = target.hasPrefix("正在") ? target : "正在尝试连接 \(target)"
        } else {
          lastReconnectReason = reason
        }
        return true
      }()
    default:
      if session.isAutoReconnecting {
        true
      } else {
        false
      }
    }

    let isMidSessionFailure: Bool = {
      if case .failed = session.state,
         isReconnectBannerVisible
          || session.hostInfo != nil
          || session.initialVideoFrameImage != nil
          || initialPreviewImage != nil
      {
        return true
      }
      return false
    }()

    if isReconnectingNow || isMidSessionFailure {
      reconnectBannerHideTask?.cancel()
      reconnectBannerHideTask = nil
      if !isReconnectBannerVisible {
        reconnectBannerShownAt = ContinuousClock.now
        withAnimation(VeilMotion.emphasis) {
          isReconnectBannerVisible = true
        }
      }
      return
    }

    guard isReconnectBannerVisible else { return }
    if case .idle = session.state {
      reconnectBannerHideTask?.cancel()
      reconnectBannerHideTask = nil
      reconnectBannerShownAt = nil
      isReconnectBannerVisible = false
      return
    }

    let minDwell: Duration = .milliseconds(400)
    let elapsed = reconnectBannerShownAt.map { ContinuousClock.now - $0 } ?? minDwell
    if elapsed >= minDwell {
      reconnectBannerHideTask?.cancel()
      reconnectBannerHideTask = nil
      reconnectBannerShownAt = nil
      withAnimation(VeilMotion.dismiss) {
        isReconnectBannerVisible = false
      }
    } else if reconnectBannerHideTask == nil {
      let remaining = minDwell - elapsed
      reconnectBannerHideTask = Task { @MainActor in
        try? await Task.sleep(for: remaining)
        guard !Task.isCancelled else { return }
        reconnectBannerHideTask = nil
        let stillActive: Bool = switch session.state {
        case .reconnecting, .failed:
          true
        default:
          session.isAutoReconnecting
        }
        guard !stillActive else { return }
        reconnectBannerShownAt = nil
        withAnimation(VeilMotion.dismiss) {
          isReconnectBannerVisible = false
        }
      }
    }
  }
}

private struct ActiveLaunchTransitionState: Identifiable {
  let id: UUID
  let intent: WindowLaunchTransitionIntent
  let previousFrameImage: UIImage?
  let targetCanvasRect: CGRect
  var isExpanded: Bool
  var opacity: Double
}

private struct WindowLaunchTransitionOverlay: View {
  let transition: ActiveLaunchTransitionState
  let stageSize: CGSize
  let safeAreaMetrics: SessionSafeAreaMetrics

  var body: some View {
    let intent = transition.intent
    let targetRect: CGRect = (transition.targetCanvasRect.width > 10 && transition.targetCanvasRect.height > 10)
      ? transition.targetCanvasRect
      : CGRect(origin: .zero, size: stageSize)
    let isLandscape = stageSize.width > stageSize.height
    let bottomExclusion: CGFloat = if isLandscape {
      max(48, safeAreaMetrics.bottomInset + 28)
    } else {
      SessionBottomBarLayout.bottomPaddingFromScreenEdge(
        safeAreaBottom: safeAreaMetrics.bottomInset,
        isLandscape: false
      ) + SessionBottomBarLayout.barHeight + 100
    }
    let minBadgeY: CGFloat = max(84, safeAreaMetrics.topInset + 44)
    let maxBadgeY: CGFloat = max(minBadgeY, stageSize.height - bottomExclusion)
    let safeBadgeY: CGFloat = min(max(targetRect.midY, minBadgeY), maxBadgeY)

    ZStack(alignment: .topLeading) {
      if let thumb = intent.thumbnailImage {
        let startRect = intent.sourceRectInWindow ?? CGRect(
          x: targetRect.midX - 75,
          y: targetRect.midY - 47,
          width: 150,
          height: 94
        )
        let currentRect = transition.isExpanded ? targetRect : startRect
        let currentCornerRadius: CGFloat = transition.isExpanded ? 0 : AppLibraryWindowCardSpec.cornerRadius

        Color.black
          .opacity(transition.isExpanded ? 0.78 : 0.22)
          .ignoresSafeArea()

        Image(uiImage: thumb)
          .resizable()
          .scaledToFill()
          .frame(width: max(1, currentRect.width), height: max(1, currentRect.height))
          .blur(radius: transition.isExpanded ? 16 : 0)
          .clipped()
          .overlay(Color.black.opacity(transition.isExpanded ? 0.36 : 0.14))
          .clipShape(RoundedRectangle(cornerRadius: currentCornerRadius, style: .continuous))
          .position(x: currentRect.midX, y: currentRect.midY)

        if transition.isExpanded {
          launchStatusCenterStack(intent: intent)
            .position(x: targetRect.midX, y: safeBadgeY)
            .transition(.opacity)
        }
      } else {
        ZStack {
          if let previous = transition.previousFrameImage {
            Image(uiImage: previous)
              .resizable()
              .scaledToFill()
              .frame(width: targetRect.width, height: targetRect.height)
              .clipped()
              .blur(radius: 18)
              .overlay(Color.black.opacity(0.45))
          } else {
            Color(red: 18 / 255, green: 20 / 255, blue: 26 / 255)
              .overlay(Color.black.opacity(0.25))
          }
        }
        .frame(width: targetRect.width, height: targetRect.height)
        .clipped()
        .position(x: targetRect.midX, y: targetRect.midY)

        launchStatusCenterStack(intent: intent)
          .position(x: targetRect.midX, y: safeBadgeY)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .opacity(transition.opacity)
  }

  private func launchStatusCenterStack(intent: WindowLaunchTransitionIntent) -> some View {
    VStack(spacing: 14) {
      if let icon = intent.appIconImage {
        Image(uiImage: icon)
          .resizable()
          .scaledToFit()
          .frame(width: 64, height: 64)
          .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
          .shadow(color: Color.black.opacity(0.32), radius: 12, y: 4)
      } else {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(Color.white.opacity(0.12))
          .frame(width: 64, height: 64)
          .overlay(
            Text(String(intent.appName.prefix(1)))
              .font(.system(size: 26, weight: .semibold))
              .foregroundStyle(.white.opacity(0.92))
          )
      }

      launchStatusBadge(appName: intent.appName)
    }
  }

  private func launchStatusBadge(appName: String) -> some View {
    HStack(spacing: 8) {
      ProgressView()
        .tint(.white)
        .scaleEffect(0.82)
      Text("正在打开 \(appName)…")
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.92))
        .lineLimit(1)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .background(.ultraThinMaterial, in: Capsule())
    .environment(\.colorScheme, .dark)
  }
}

private struct ExternalDisplayTrackpadDeckHostView: View {
  let session: PinnaceSessionClient
  let coordinator: ExternalDisplayCoordinator
  let containerSize: CGSize
  let safeAreaMetrics: SessionSafeAreaMetrics
  let reservedBottomHeight: CGFloat
  let isKeyboardVisible: Bool
  let keyboardOverlapHeight: CGFloat
  let isDrawerPresented: Bool
  let hasActivePopover: Bool
  let touchFeedbackController: TrackpadTouchFeedbackController?
  let onOpenDiagnostics: () -> Void
  let onToggleKeyboard: () -> Void
  let onOpenAppLibrary: () -> Void

  var body: some View {
    let _ = coordinator.liveStatusRevision
    let statusSummary = coordinator.liveStatusSummary(
      liveDecodeFPS: Double(session.liveDecodeFPS.rounded()),
      showsWindow: session.showsWindow,
      hostName: session.hostInfo?.computerName,
      desktopMode: session.activeDesktopMode
    )
    ExternalDisplayTrackpadDeckView(
      isOutputtingToExternalDisplay: coordinator.isOutputtingToExternalDisplay,
      resolutionLabel: coordinator.externalDisplayResolutionLabel,
      statusSummary: statusSummary,
      containerSize: containerSize,
      safeAreaMetrics: safeAreaMetrics,
      reservedBottomHeight: reservedBottomHeight,
      isKeyboardVisible: isKeyboardVisible,
      keyboardOverlapHeight: keyboardOverlapHeight,
      isDrawerPresented: isDrawerPresented,
      hasActivePopover: hasActivePopover,
      touchFeedbackController: touchFeedbackController,
      onSwitchToBuiltIn: {
        coordinator.switchToBuiltInDisplay()
      },
      onResumeExternal: {
        coordinator.resumeExternalDisplayOutput()
      },
      onRefreshExternalDisplay: {
        coordinator.refreshExternalDisplayOutput()
      },
      onOpenDiagnostics: onOpenDiagnostics,
      onSendShortcut: { shortcut in
        if shortcut.modifiers.isEmpty {
          session.sendKey(keysym: shortcut.keysym, down: true)
          session.sendKey(keysym: shortcut.keysym, down: false)
        } else {
          session.sendKeyCombo(modifiers: shortcut.modifiers, keysym: shortcut.keysym)
        }
      },
      onToggleKeyboard: onToggleKeyboard,
      onOpenAppLibrary: onOpenAppLibrary
    )
  }
}
