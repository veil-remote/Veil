import AVFoundation
import PinnaceProtocol
import SwiftUI
import UIKit

/// Hidden/overlay `UIResponder` & `UIKeyInput` view enabling Chinese/English IME input and shortcut bar.
final class SessionInputView: UIView, UIKeyInput, UITextInputTraits {
  var onInsertText: ((String) -> Void)?
  var onDeleteBackward: (() -> Void)?
  var onKeyEvent: ((UInt32, Bool) -> Void)?
  var onKeyTap: ((UInt32) -> Void)?
  var onKeyCombo: (([UInt32], UInt32) -> Void)?
  var onPasteClipboard: (() -> Void)?
  var onKeyboardStateChanged: ((Bool) -> Void)?
  var onManualDismiss: (() -> Void)?

  private lazy var accessoryBar = InputAccessoryBar(
    handlers: .init(
      onKeyTap: { [weak self] keysym in self?.dispatchWithLatched(keysym: keysym) },
      onModifierChanged: { [weak self] keysym, down in self?.onKeyEvent?(keysym, down) },
      onShortcutCombo: { [weak self] mods, keysym in self?.onKeyCombo?(mods, keysym) },
      onPasteClipboard: { [weak self] in self?.onPasteClipboard?() },
      onDismiss: { [weak self] in
        self?.onManualDismiss?()
        _ = self?.resignFirstResponder()
      }
    )
  )

  override var canBecomeFirstResponder: Bool { true }

  override var inputAccessoryView: UIView? { accessoryBar }

  var hasText: Bool { true }

  var autocorrectionType: UITextAutocorrectionType = .default
  var autocapitalizationType: UITextAutocapitalizationType = .none
  var spellCheckingType: UITextSpellCheckingType = .no
  var smartQuotesType: UITextSmartQuotesType = .no
  var smartDashesType: UITextSmartDashesType = .no
  var returnKeyType: UIReturnKeyType = .default

  @discardableResult
  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became {
      onKeyboardStateChanged?(true)
    }
    return became
  }

  @discardableResult
  override func resignFirstResponder() -> Bool {
    let activeMods = accessoryBar.consumeLatchedModifiers()
    for mod in activeMods.reversed() {
      onKeyEvent?(mod, false)
    }
    let resigned = super.resignFirstResponder()
    if resigned {
      onKeyboardStateChanged?(false)
    }
    return resigned
  }

  func insertText(_ text: String) {
    let latched = accessoryBar.consumeLatchedModifiers()
    if !latched.isEmpty {
      for scalar in text.unicodeScalars {
        if let sym = Keysym.forScalar(scalar) {
          onKeyTap?(sym)
        }
      }
      for mod in latched.reversed() {
        onKeyEvent?(mod, false)
      }
      return
    }

    if text == "\n" {
      onKeyTap?(Keysym.returnKey)
      return
    }
    if text == "\t" {
      onKeyTap?(Keysym.tab)
      return
    }
    onInsertText?(text)
  }

  func deleteBackward() {
    let latched = accessoryBar.consumeLatchedModifiers()
    onKeyTap?(Keysym.backSpace)
    for mod in latched.reversed() {
      onKeyEvent?(mod, false)
    }
  }

  private func dispatchWithLatched(keysym: UInt32) {
    let latched = accessoryBar.consumeLatchedModifiers()
    onKeyTap?(keysym)
    for mod in latched.reversed() {
      onKeyEvent?(mod, false)
    }
  }
}

/// Thread-safe `CADisplayLink` driver for trackpad pointer smoothing ticks without blocking `deinit` in Swift 6.
private final class PointerDisplayLinkDriver: NSObject, @unchecked Sendable {
  private let lock = NSLock()
  private var displayLink: CADisplayLink?
  private var onTickMain: (@MainActor () -> Void)?

  func setTickHandler(_ handler: (@MainActor () -> Void)?) {
    lock.withLock {
      onTickMain = handler
    }
  }

  func startOnMain() {
    let alreadyRunning = lock.withLock { displayLink != nil }
    guard !alreadyRunning else { return }

    let link = CADisplayLink(target: self, selector: #selector(onTick))
    link.add(to: .main, forMode: .common)
    lock.withLock {
      if displayLink == nil {
        displayLink = link
      } else {
        link.invalidate()
      }
    }
  }

  func stop() {
    let existing: CADisplayLink? = lock.withLock {
      let current = displayLink
      displayLink = nil
      return current
    }
    guard let existing else { return }
    if Thread.isMainThread {
      existing.invalidate()
    } else {
      DispatchQueue.main.async {
        existing.invalidate()
      }
    }
  }

  @objc private func onTick() {
    let handler = lock.withLock { onTickMain }
    guard let handler else { return }
    MainActor.assumeIsolated {
      handler()
    }
  }
}

/// Dark frosted resize mask view displaying centered app icon/placeholder (`56pt`), `17pt` semibold app name,
/// and `13pt` secondary `"正在调整画面…"` status row with a small spinner (zero action buttons, touches absorbed while visible).
public final class ViewportResizeMaskView: UIView {
  public let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
  public let iconSlotContainer = UIView()
  public let iconImageView = UIImageView()
  public let placeholderBoxView = UIView()
  public let placeholderGlyphLabel = UILabel()
  public let appNameLabel = UILabel()
  public let activityIndicator = UIActivityIndicatorView(style: .medium)
  public let statusLabel = UILabel()

  private let rootStack = UIStackView()
  private let statusRowStack = UIStackView()
  public private(set) var appliedContent = ResizeMaskPresentationContent(state: .statusOnly)

  public override init(frame: CGRect) {
    super.init(frame: frame)
    setupHierarchy()
    apply(content: appliedContent)
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupHierarchy() {
    backgroundColor = UIColor(white: 0.03, alpha: 0.88)
    clipsToBounds = true
    accessibilityIdentifier = "viewportResizeMaskView"

    blurView.frame = bounds
    blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    blurView.isUserInteractionEnabled = false
    addSubview(blurView)

    let iconSize = ResizeMaskPresentationContent.iconDimension
    let cornerRadius: CGFloat = 13.5

    iconSlotContainer.translatesAutoresizingMaskIntoConstraints = false
    iconSlotContainer.isUserInteractionEnabled = false

    iconImageView.translatesAutoresizingMaskIntoConstraints = false
    iconImageView.contentMode = .scaleAspectFit
    iconImageView.clipsToBounds = true
    iconImageView.layer.cornerRadius = cornerRadius
    iconImageView.layer.cornerCurve = .continuous
    iconImageView.alpha = 0.88
    iconImageView.accessibilityIdentifier = "resizeMaskAppIcon"

    placeholderBoxView.translatesAutoresizingMaskIntoConstraints = false
    placeholderBoxView.backgroundColor = UIColor(white: 1.0, alpha: 0.10)
    placeholderBoxView.layer.cornerRadius = cornerRadius
    placeholderBoxView.layer.cornerCurve = .continuous
    placeholderBoxView.layer.borderWidth = 0.75
    placeholderBoxView.layer.borderColor = UIColor(white: 1.0, alpha: 0.18).cgColor
    placeholderBoxView.accessibilityIdentifier = "resizeMaskIconPlaceholder"

    placeholderGlyphLabel.translatesAutoresizingMaskIntoConstraints = false
    placeholderGlyphLabel.font = .systemFont(ofSize: 22, weight: .semibold)
    placeholderGlyphLabel.textColor = UIColor(white: 1.0, alpha: 0.68)
    placeholderGlyphLabel.textAlignment = .center
    placeholderBoxView.addSubview(placeholderGlyphLabel)

    iconSlotContainer.addSubview(placeholderBoxView)
    iconSlotContainer.addSubview(iconImageView)

    appNameLabel.translatesAutoresizingMaskIntoConstraints = false
    appNameLabel.font = .systemFont(ofSize: 17, weight: .semibold)
    appNameLabel.textColor = UIColor(white: 1.0, alpha: 0.78)
    appNameLabel.textAlignment = .center
    appNameLabel.numberOfLines = 1
    appNameLabel.lineBreakMode = .byTruncatingTail
    appNameLabel.accessibilityIdentifier = "resizeMaskAppNameLabel"

    activityIndicator.translatesAutoresizingMaskIntoConstraints = false
    activityIndicator.color = UIColor(white: 1.0, alpha: 0.60)
    activityIndicator.hidesWhenStopped = false
    activityIndicator.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
    activityIndicator.accessibilityIdentifier = "resizeMaskSpinner"

    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.font = .systemFont(ofSize: 13, weight: .regular)
    statusLabel.textColor = UIColor(white: 1.0, alpha: 0.60)
    statusLabel.text = ResizeMaskPresentationContent.statusText
    statusLabel.textAlignment = .center
    statusLabel.numberOfLines = 1
    statusLabel.accessibilityIdentifier = "resizeMaskStatusLabel"

    statusRowStack.translatesAutoresizingMaskIntoConstraints = false
    statusRowStack.axis = .horizontal
    statusRowStack.alignment = .center
    statusRowStack.spacing = 6
    statusRowStack.isUserInteractionEnabled = false
    statusRowStack.addArrangedSubview(activityIndicator)
    statusRowStack.addArrangedSubview(statusLabel)

    rootStack.translatesAutoresizingMaskIntoConstraints = false
    rootStack.axis = .vertical
    rootStack.alignment = .center
    rootStack.spacing = 12
    rootStack.setCustomSpacing(6, after: appNameLabel)
    rootStack.isUserInteractionEnabled = false
    rootStack.addArrangedSubview(iconSlotContainer)
    rootStack.addArrangedSubview(appNameLabel)
    rootStack.addArrangedSubview(statusRowStack)
    addSubview(rootStack)

    NSLayoutConstraint.activate([
      iconSlotContainer.widthAnchor.constraint(equalToConstant: iconSize),
      iconSlotContainer.heightAnchor.constraint(equalToConstant: iconSize),

      iconImageView.topAnchor.constraint(equalTo: iconSlotContainer.topAnchor),
      iconImageView.bottomAnchor.constraint(equalTo: iconSlotContainer.bottomAnchor),
      iconImageView.leadingAnchor.constraint(equalTo: iconSlotContainer.leadingAnchor),
      iconImageView.trailingAnchor.constraint(equalTo: iconSlotContainer.trailingAnchor),

      placeholderBoxView.topAnchor.constraint(equalTo: iconSlotContainer.topAnchor),
      placeholderBoxView.bottomAnchor.constraint(equalTo: iconSlotContainer.bottomAnchor),
      placeholderBoxView.leadingAnchor.constraint(equalTo: iconSlotContainer.leadingAnchor),
      placeholderBoxView.trailingAnchor.constraint(equalTo: iconSlotContainer.trailingAnchor),

      placeholderGlyphLabel.centerXAnchor.constraint(equalTo: placeholderBoxView.centerXAnchor),
      placeholderGlyphLabel.centerYAnchor.constraint(equalTo: placeholderBoxView.centerYAnchor),

      activityIndicator.widthAnchor.constraint(equalToConstant: 16),
      activityIndicator.heightAnchor.constraint(equalToConstant: 16),

      appNameLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),

      rootStack.centerXAnchor.constraint(equalTo: centerXAnchor),
      rootStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      rootStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
      rootStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
    ])
  }

  /// Synchronously updates subviews for the 3 degradation states without adding separate subview animations.
  public func apply(content: ResizeMaskPresentationContent) {
    appliedContent = content
    statusLabel.text = content.resolvedStatusText

    switch content.state {
    case .iconAndName(let icon, let appName):
      iconSlotContainer.isHidden = false
      iconImageView.image = icon
      iconImageView.isHidden = false
      placeholderBoxView.isHidden = true
      placeholderGlyphLabel.text = nil
      appNameLabel.text = appName
      appNameLabel.isHidden = false

    case .placeholderAndName(let glyph, let appName):
      iconSlotContainer.isHidden = false
      iconImageView.image = nil
      iconImageView.isHidden = true
      placeholderBoxView.isHidden = false
      placeholderGlyphLabel.text = glyph
      appNameLabel.text = appName
      appNameLabel.isHidden = false

    case .statusOnly:
      iconSlotContainer.isHidden = true
      iconImageView.image = nil
      iconImageView.isHidden = true
      placeholderBoxView.isHidden = true
      placeholderGlyphLabel.text = nil
      appNameLabel.text = nil
      appNameLabel.isHidden = true
    }
  }
}

/// Hosts `VideoDisplayView` (`AVSampleBufferDisplayLayer`), dual touchscreen/trackpad gesture state machines,
/// relative cursor overlay, and hardware/soft keyboard input.
public final class SessionCanvasViewController: UIViewController, UIGestureRecognizerDelegate {
  public let videoContainerView = UIView()
  public let videoView = VideoDisplayView()
  public let viewportResizeMaskView = ViewportResizeMaskView()
  private let inputViewProxy = SessionInputView()
  private let touchFeedbackLayer = CAShapeLayer()
  private let trackpadPointerView = TrackpadPointerView()
  private let macCursorOverlayView = MacCursorOverlayView()
  private var remoteCursorShape: MacCursorShape?
  private var latestHardwareCursorState = IndirectPointerController.HardwareCursorState(
    isVisible: false,
    normalizedPoint: CGPoint(x: 0.5, y: 0.5)
  )
  private let pointerDisplayLink = PointerDisplayLinkDriver()
  private let magnifyMomentumDisplayLink = PointerDisplayLinkDriver()
  private var touchFeedbackHideWorkItem: DispatchWorkItem?
  private var delayedReleaseWorkItems: [(id: UUID, work: DispatchWorkItem)] = []

  /// The session's Picture in Picture controller, created lazily against the current display layer.
  ///
  /// `AVPictureInPictureController.ContentSource` captures one `AVSampleBufferDisplayLayer`, so the controller is
  /// rebuilt whenever the swapchain replaces the layer.
  public private(set) var pictureInPictureController: SessionPictureInPictureController?
  private var pipRebuildTask: Task<Void, Never>?
  /// Called after the PiP controller was (re)built, so the lifecycle coordinator can adopt the new one.
  public var onPictureInPictureControllerChanged: ((SessionPictureInPictureController?) -> Void)?

  public var onPointerEvent: ((Double, Double, PointerButtons) -> Void)?
  public var onStylusEvent: ((Double, Double, Float, Float, Float, PointerButtons, StylusPhase) -> Void)?
  public var onScrollEvent: ((Double, Double, Double, Double, ScrollGesturePhase) -> Void)?
  public var onMagnifyEvent: ((Double, Double, Double, MagnifyPhase) -> Void)?
  public var onKeyEvent: ((UInt32, Bool) -> Void)?
  public var onKeyCombo: (([UInt32], UInt32) -> Void)?
  public var onTextInput: ((String) -> Void)?
  public var onPasteClipboard: (() -> Void)?
  public var onNeedsKeyframe: (() -> Void)?
  public var onVideoDimensionsChanged: ((CGSize) -> Void)?
  public var onKeyboardStateChanged: ((Bool) -> Void)?
  public var onSystemKeyboardVisibilityChanged: ((Bool) -> Void)?
  public var onKeyboardOverlapHeightChanged: ((CGFloat) -> Void)?
  public var onManualKeyboardDismissed: (() -> Void)?
  public var onUserCanvasTap: ((CGPoint) -> Void)?
  public var onPencilBarrelDoubleTap: ((UIPencilPreferredAction) -> Void)?
  public var onToggleHUD: (() -> Void)?
  public var onCanvasTap: (() -> Void)?
  public var onViewportPixelSizeChanged: ((DisplaySize) -> Void)?
  public var onViewportPixelSizeChangedWithReason: ((DisplaySize, String) -> Void)?
  public var onResolveResizeMaskContent: (() -> ResizeMaskPresentationContent)?
  public var onLayoutEnvironmentChanged: ((SessionSafeAreaMetrics) -> Void)?
  public var onWillTransitionSize: ((CGSize) -> Void)?
  public var onExternalTrackpadOperationCompleted: (() -> Void)?
  public var onUnsupportedSystemGestureHint: ((String) -> Void)?
  public var onViewportZoomChanged: ((CGFloat, Bool) -> Void)?

  public var activeDesktopMode: DesktopMode = .singleApp {
    didSet {
      guard oldValue != activeDesktopMode else { return }
      if activeDesktopMode != .fullDesktop {
        resetLocalViewportZoom(animated: false)
      }
      if isViewLoaded {
        applyModeConfiguration()
      }
    }
  }

  public var isLocalViewportZoomEnabled: Bool {
    activeDesktopMode == .fullDesktop && !isVideoRoutedToExternalDisplay
  }

  public var viewportZoomScale: CGFloat {
    isLocalViewportZoomEnabled ? localViewportZoom.scale : 1.0
  }

  public var viewportZoomTranslation: CGPoint {
    isLocalViewportZoomEnabled ? localViewportZoom.translation : .zero
  }

  public var isLocalViewportZoomed: Bool {
    isLocalViewportZoomEnabled && localViewportZoom.isZoomed
  }

  #if DEBUG
  public private(set) var debugMagnifyEventCount: Int = 0
  public private(set) var debugLastMappedTapNormalized: CGPoint? = nil
  #endif

  public var touchFeedbackController: TrackpadTouchFeedbackController?
  public var isNaturalScrollingEnabled: Bool = true {
    didSet {
      trackpadMachine.isNaturalScrolling = isNaturalScrollingEnabled
    }
  }

  public var trackpadSensitivity: Double = AppSettings.defaultTrackpadSensitivity {
    didSet {
      let clamped = AppSettings.clampedTrackpadSensitivity(trackpadSensitivity)
      if clamped != trackpadSensitivity {
        trackpadSensitivity = clamped
        return
      }
      trackpadMachine.pointerSensitivity = trackpadSensitivity
    }
  }

  public var reservedBottomViewportHeight: CGFloat = 0 {
    didSet {
      // Single source of truth: ignore SwiftUI-driven reservedBottomViewportHeight whenever autoReserveBottomDockHeight owns layout.
      guard !autoReserveBottomDockHeight else { return }
      guard abs(oldValue - reservedBottomViewportHeight) > 0.5 else { return }
      if isViewLoaded {
        applyViewport(reason: "reservedBottomChanged")
      }
    }
  }

  public var enforceLandscapeSideSafeArea: Bool = false {
    didSet {
      guard oldValue != enforceLandscapeSideSafeArea else { return }
      if isViewLoaded {
        applyViewport(reason: "landscapeSideSafeAreaChanged")
      }
    }
  }

  /// When `true`, computes safe-area-adjacent bottom clearance directly from `view.bounds.size` and `view.safeAreaInsets.bottom`
  /// on every UIKit layout/transition pass so rotation computes the exact final height immediately without waiting for SwiftUI state.
  public var autoReserveBottomDockHeight: Bool = false {
    didSet {
      guard oldValue != autoReserveBottomDockHeight else { return }
      if isViewLoaded {
        applyViewport(reason: "autoReserveBottomDockChanged")
      }
    }
  }

  /// When `true`, viewport geometry changes automatically emit display reconfiguration callbacks and pre-hold the resize mask.
  /// Set to `false` when the user selects a fixed Mac resolution preset (e.g. `1440×900`) so layout passes never flash `"正在调整画面…"`.
  public var shouldAutoMatchViewportSize: Bool = true

  /// True while the App Library drawer is presented; suppresses non-authoritative `viewDidLayoutSubviews` / `viewSafeAreaInsetsDidChange`
  /// resize-mask triggers during drawer open, drag, detent change, and close (with a short post-close settle grace window),
  /// while genuine rotations (`viewWillTransition` / `sceneDidActivate` / `traitCollectionChanged`) still bypass immediately.
  public var isDrawerPresented: Bool = false {
    didSet {
      if oldValue != isDrawerPresented {
        drawerTransitionGraceUntil = CACurrentMediaTime() + 0.45
        if isDrawerPresented {
          indirectPointerController.reset()
          dismissSoftKeyboardDueToBlockingState()
        }
        indirectPointerController.invalidatePointerInteraction()
      }
    }
  }
  public var isRemoteKeyboardInputBlocked: Bool {
    isOverlayPresented || isDrawerPresented || isScreenLocked
  }

  public var isOverlayPresented: Bool = false {
    didSet {
      if oldValue != isOverlayPresented {
        if isOverlayPresented {
          indirectPointerController.reset()
          releaseActiveHardwareKeysymsIfNeeded()
          dismissSoftKeyboardDueToBlockingState()
          if isFirstResponder {
            _ = resignFirstResponder()
          }
        }
        indirectPointerController.invalidatePointerInteraction()
      }
    }
  }

  private func releaseActiveHardwareKeysymsIfNeeded() {
    guard !activeHardwareKeysyms.isEmpty else { return }
    let pending = activeHardwareKeysyms
    activeHardwareKeysyms.removeAll()
    for sym in pending.values {
      onKeyEvent?(sym, false)
    }
  }
  public var isScreenLocked: Bool = false {
    didSet {
      if oldValue != isScreenLocked {
        if isScreenLocked {
          indirectPointerController.reset()
          dismissSoftKeyboardDueToBlockingState()
        }
        indirectPointerController.invalidatePointerInteraction()
      }
    }
  }

  private func dismissSoftKeyboardDueToBlockingState() {
    let hadPendingOrActive = wantsSoftKeyboard || isSoftKeyboardActive || inputViewProxy.isFirstResponder
    guard hadPendingOrActive || keyboardAvoidance.isKeyboardVisible else { return }
    wantsSoftKeyboard = false
    softKeyboardRaiseAttempts = 0
    isSoftKeyboardActive = false
    var resignedInPlace = false
    if inputViewProxy.isFirstResponder {
      resignedInPlace = inputViewProxy.resignFirstResponder()
    }
    if hadPendingOrActive && !resignedInPlace {
      onKeyboardStateChanged?(false)
    }
    if keyboardAvoidance.isKeyboardVisible && !inputViewProxy.isFirstResponder {
      _ = keyboardAvoidance.updateKeyboardFrame(
        isVisible: false,
        keyboardTopY: view.bounds.maxY,
        keyboardOverlapHeight: 0,
        textInputState: latestTextInputState,
        videoContainerFrame: videoContainerView.frame,
        hostDisplaySize: resolvedHostDisplaySizeForAvoidance(),
        videoDimensions: videoView.videoDimensions,
        scaleMode: videoScaleMode,
        zoomScale: viewportZoomScale,
        zoomTranslation: viewportZoomTranslation,
        now: CACurrentMediaTime()
      )
      reportKeyboardOverlapHeightIfNeeded(0)
      applyVideoTransform(duration: 0.24)
      onSystemKeyboardVisibilityChanged?(false)
    }
  }
  public var suppressLaunchVisualMask: Bool = false
  private var drawerTransitionGraceUntil: CFTimeInterval = 0
  private var isSoftKeyboardActive: Bool = false
  private var keyboardTransitionGraceUntil: CFTimeInterval = 0
  /// The keyboard the client asked for. It stays true while UIKit has not raised the input view yet, so the raise can be
  /// retried (view still attaching, window not key, presentation transition running) instead of silently leaving the
  /// soft keyboard down while the bottom bar is already hidden.
  private var wantsSoftKeyboard = false
  private var softKeyboardRaiseAttempts = 0
  private var keyboardReconcileWorkItem: DispatchWorkItem?
  private static let maxSoftKeyboardRaiseAttempts = 4
  private static let softKeyboardRaiseRetryDelay: TimeInterval = 0.12

  public static let absoluteMaskWatchdogSeconds: TimeInterval = 1.5
  public static let launchMaskSafetyCeilingSeconds: TimeInterval = 16.0
  public static let rotationFallbackMaskDelaySeconds: TimeInterval = 2.2
  public static let rotationSafetyCeilingSeconds: TimeInterval = 5.0

  public private(set) var lastAppliedViewportPixelSize: DisplaySize?
  public private(set) var isReconfiguringMaskPresented = false
  private var isSessionLaunchMaskActive = false
  private var activeTransitionReason: String?
  private var isHoldingMaskForPendingCommit = false
  private var maskHoldWorkItem: DispatchWorkItem?
  private var maskWatchdogWorkItem: DispatchWorkItem?
  private var videoTransformAnimator: UIViewPropertyAnimator?
  private var lastTargetVideoTransform: CGAffineTransform = .identity
  private var isRotationTransitionActive = false
  private var rotationExpectsSwapchainCommit = false
  private var hasSwapchainRecreatedForCurrentRotation = false
  private var hasReadyFrameAwaitingRotationAnimationEnd = false
  private var rotationPendingTargetPixelSize: DisplaySize?
  private var rotationFallbackMaskWorkItem: DispatchWorkItem?
  private var rotationSafetyCeilingWorkItem: DispatchWorkItem?
  private var rotationCrossfadeDelayTask: Task<Void, Never>?

  // Unified keyboard avoidance transform state (never triggers resizeDisplay).
  private var keyboardAvoidance = KeyboardAvoidanceCoordinator()
  private var latestTextInputState: TextInputState?

  /// Mirrors the `autoShowKeyboardOnTextInput` setting: a tap inside the focused Mac text input may raise the keyboard
  /// when the host sends no new focus event for it.
  public var isAutoShowKeyboardEnabled = false
  public var isHardwareKeyboardConnected = false
  public var isStylusPressureEnabled = false {
    didSet {
      pencilController.isStylusPressureEnabled = isStylusPressureEnabled
    }
  }
  public private(set) var isVideoRoutedToExternalDisplay = false
  public private(set) var externalDisplayPixelSize: DisplaySize?
  private var lastAppliedTextInputSequence: UInt64 = 0

  public func updateExternalDisplayPixelSize(_ size: DisplaySize?) {
    externalDisplayPixelSize = size
  }

  public var keyboardAvoidanceOffsetY: CGFloat {
    keyboardAvoidance.currentOffsetY
  }

  public var isSystemKeyboardVisible: Bool {
    keyboardAvoidance.isKeyboardVisible
  }

  public var keyboardTopYInView: CGFloat {
    keyboardAvoidance.keyboardTopY
  }

  public var keyboardOverlapHeightInView: CGFloat {
    keyboardAvoidance.keyboardOverlapHeight
  }

  public var isUserManuallyPannedDuringKeyboard: Bool {
    keyboardAvoidance.isUserManuallyPanned
  }

  public var keyboardAvoidanceFocusSource: KeyboardAvoidanceFocusSource {
    keyboardAvoidance.lastFocusSource
  }

  public var isInputFirstResponder: Bool {
    inputViewProxy.isFirstResponder
  }

  /// The keyboard the client last asked for, whether or not UIKit could raise it yet.
  public var isAwaitingSoftKeyboard: Bool {
    wantsSoftKeyboard
  }

  var isAwaitingSoftKeyboardForTesting: Bool {
    wantsSoftKeyboard
  }

  #if DEBUG
  public private(set) var debugKeyboardEventLog: [String] = []
  #endif

  public var videoScaleMode: VideoScaleMode = .aspectFill {
    didSet {
      guard oldValue != videoScaleMode else { return }
      if isViewLoaded && !isVideoRoutedToExternalDisplay {
        videoView.videoScaleMode = videoScaleMode
        if isLocalViewportZoomed {
          reclampLocalViewportZoomIfNeeded()
        }
        indirectPointerController.invalidatePointerInteraction()
        if interactionMode == .trackpad {
          let viewPt = viewPoint(fromNormalized: trackpadMachine.smoothedCursor)
          trackpadPointerView.update(
            position: viewPt,
            style: .trackpadHover,
            visible: shouldShowVirtualTrackpadPointer
          )
        }
      }
    }
  }

  public var interactionMode: InteractionMode = .touchscreen {
    didSet {
      guard oldValue != interactionMode else { return }
      isIndirectPointerSuppressingVirtualCursor = false
      magnifyMomentumDisplayLink.stop()
      isPinchMomentumActive = false
      pinchMomentumVelocity = 0
      pinchSettleKeyframeWorkItem?.cancel()
      pinchSettleKeyframeWorkItem = nil
      pinchObservedTwoTouches = false
      pinchHasEndedEarlyOnSingleFinger = false
      pinchDidEmitValidSamples = false
      activePinchAnchorNormalized = nil
      indirectPinchLastScale = 1.0
      indirectPinchLastSampleTime = 0
      indirectPinchSmoothedVelocity = 0
      indirectPinchActivated = false
      indirectPinchDidEmitValidSamples = false
      indirectLocalPinchLastScale = 1.0
      isLocalViewportPinchActive = false
      localPinchActivated = false
      localPinchLastScale = 1.0
      localPinchLastMidpoint = nil
      isLocalViewportPanActive = false
      lastLocalViewportPanTranslation = .zero
      if indirectPointerController.isPinching {
        indirectPointerController.reset()
      }
      let resetActions: [GestureAction] = switch oldValue {
      case .touchscreen: touchscreenMachine.reset()
      case .trackpad: trackpadMachine.reset()
      }
      execute(actions: resetActions)
      pointerDisplayLink.stop()
      if isViewLoaded {
        applyModeConfiguration()
      }
    }
  }

  public var isTrackpadPointerHidden: Bool = false {
    didSet {
      guard oldValue != isTrackpadPointerHidden else { return }
      let actions = trackpadMachine.setPointerHiddenByUser(isTrackpadPointerHidden)
      if interactionMode == .trackpad, isViewLoaded {
        execute(actions: actions)
      }
    }
  }

  public var excludedHUDRects: [CGRect] = [] {
    didSet {
      if oldValue != excludedHUDRects {
        indirectPointerController.invalidatePointerInteraction()
      }
    }
  }

  public var isPointerOverHUD: Bool = false {
    didSet {
      guard oldValue != isPointerOverHUD else { return }
      indirectPointerController.invalidatePointerInteraction()
      guard interactionMode == .trackpad, isViewLoaded else { return }
      execute(actions: trackpadMachine.setPointerOverHUD(isPointerOverHUD))
    }
  }

  private var touchscreenMachine = TouchscreenGestureStateMachine()
  private var trackpadMachine = TrackpadGestureStateMachine()
  private var lastPanTranslation: CGPoint = .zero
  private var lastTouchscreenPanTranslation: CGPoint = .zero
  private var isTouchscreenPanUsingRemoteScroll: Bool = false
  private var touchscreenRemoteScrollOriginOffset: CGPoint = .zero
  private var lastLongPressLocation: CGPoint = .zero
  private var lastLongPressTimestamp: CFTimeInterval = 0
  private var lastThreeFingerTranslation: CGPoint = .zero
  private var oneFingerPanMovedSignificantly: Bool = false
  private var scrollPendingRightEdgeResolution: Bool = false
  private var didTriggerRightEdgeInCurrentScroll: Bool = false
  private var didMoveInCurrentScroll: Bool = false
  private var activeHardwareKeysyms: [UIKeyboardHIDUsage: UInt32] = [:]
  private var activePinchAnchorNormalized: CGPoint?
  private var pinchObservedTwoTouches = false
  private var pinchHasEndedEarlyOnSingleFinger = false
  private var pinchDidEmitValidSamples = false
  private var lastPinchScaleSample: CGFloat = 1.0
  private var lastPinchSampleTime: CFTimeInterval = 0
  private var smoothedPinchRelativeVelocity: Double = 0
  private var postPinchSingleTouchSuppressionUntil: CFTimeInterval = 0
  private enum PinchMomentumSource {
    case touchscreen
    case trackpad
    case indirectPointer
  }

  private var isPinchMomentumActive = false
  private var pinchMomentumAnchor = CGPoint(x: 0.5, y: 0.5)
  private var pinchMomentumVelocity: Double = 0
  private var pinchMomentumLastTickTime: CFTimeInterval = 0
  private var pinchMomentumStartedAt: CFTimeInterval = 0
  private var pinchMomentumSource: PinchMomentumSource = .touchscreen
  private var pinchSettleKeyframeWorkItem: DispatchWorkItem?
  private var lastPinchKeyframeRequestAt: CFTimeInterval = 0
  private var indirectPinchLastScale: CGFloat = 1.0
  private var indirectPinchLastSampleTime: CFTimeInterval = 0
  private var indirectPinchSmoothedVelocity: Double = 0
  private var indirectPinchActivated = false
  private var indirectPinchDidEmitValidSamples = false
  private var indirectPinchAnchor = CGPoint(x: 0.5, y: 0.5)
  private var indirectLocalPinchLastScale: CGFloat = 1.0
  private var localViewportZoom = LocalViewportZoomState()
  private var isLocalViewportPinchActive = false
  private var localPinchActivated = false
  private var localPinchLastScale: CGFloat = 1.0
  private var localPinchLastMidpoint: CGPoint?
  private var isLocalViewportPanActive = false
  private var lastLocalViewportPanTranslation: CGPoint = .zero
  private var lastReportedZoomIsActive = false
  private var lastReportedZoomTenths = 10

  // Mode-explicit UIKit gesture recognizers
  private var singleTapGesture: UITapGestureRecognizer!
  private var twoFingerTapGesture: UITapGestureRecognizer!
  private var secondaryClickGesture: UITapGestureRecognizer!
  private var twoFingerDoubleTapGesture: ShortWindowTwoFingerDoubleTapRecognizer!
  private var threeFingerTapGesture: UITapGestureRecognizer!
  private var longPressGesture: UILongPressGestureRecognizer!
  private var oneFingerPanGesture: UIPanGestureRecognizer!
  private var twoFingerScrollGesture: UIPanGestureRecognizer!
  private var threeFingerDragGesture: UIPanGestureRecognizer!
  private var pinchGesture: UIPinchGestureRecognizer!
  private var rotationGesture: UIRotationGestureRecognizer!
  private var fourFingerGesture: TrackpadFourFingerGestureRecognizer!
  private var touchObserverGesture: TrackpadTouchObservationRecognizer!
  private let pencilController = PencilInteractionController()
  private let indirectPointerController = IndirectPointerController()
  private var isIndirectPointerSuppressingVirtualCursor = false

  private var shouldShowVirtualTrackpadPointer: Bool {
    interactionMode == .trackpad
      && !isVideoRoutedToExternalDisplay
      && !isIndirectPointerSuppressingVirtualCursor
      && trackpadMachine.isPointerVisible
  }

  deinit {
    pointerDisplayLink.stop()
    magnifyMomentumDisplayLink.stop()
    NotificationCenter.default.removeObserver(self)
  }

  public var hidesLandscapeSystemChrome: Bool = false {
    didSet {
      guard hidesLandscapeSystemChrome != oldValue else { return }
      setNeedsStatusBarAppearanceUpdate()
      setNeedsUpdateOfHomeIndicatorAutoHidden()
    }
  }

  public override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
    UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
  }

  public override var prefersStatusBarHidden: Bool {
    hidesLandscapeSystemChrome
  }

  public override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
    .fade
  }

  public override var prefersHomeIndicatorAutoHidden: Bool {
    hidesLandscapeSystemChrome
  }

  public override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
    .all
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = isVideoRoutedToExternalDisplay ? .clear : .black
    view.isOpaque = !isVideoRoutedToExternalDisplay
    view.clipsToBounds = true

    inputViewProxy.translatesAutoresizingMaskIntoConstraints = false
    inputViewProxy.backgroundColor = .clear
    view.addSubview(inputViewProxy)

    videoContainerView.backgroundColor = isVideoRoutedToExternalDisplay ? .clear : .black
    videoContainerView.isHidden = isVideoRoutedToExternalDisplay
    videoContainerView.clipsToBounds = true
    videoContainerView.isUserInteractionEnabled = false
    view.addSubview(videoContainerView)

    videoView.isUserInteractionEnabled = false
    if !isVideoRoutedToExternalDisplay {
      videoView.videoScaleMode = videoScaleMode
      if videoView.superview == nil {
        videoContainerView.addSubview(videoView)
      }
    }

    viewportResizeMaskView.isUserInteractionEnabled = false
    viewportResizeMaskView.alpha = 0
    viewportResizeMaskView.isHidden = true

    NSLayoutConstraint.activate([
      inputViewProxy.topAnchor.constraint(equalTo: view.topAnchor),
      inputViewProxy.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      inputViewProxy.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      inputViewProxy.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])

    registerForTraitChanges([
      UITraitHorizontalSizeClass.self,
      UITraitVerticalSizeClass.self,
      UITraitDisplayScale.self,
    ]) { (self: Self, _) in
      self.applyViewport(reason: "traitCollectionChanged")
    }

    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleSceneGeometryNotification),
      name: UIScene.didActivateNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleSceneGeometryNotification),
      name: UIDevice.orientationDidChangeNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleKeyboardNotification(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleKeyboardNotification(_:)),
      name: UIResponder.keyboardWillShowNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleKeyboardDidShowNotification(_:)),
      name: UIResponder.keyboardDidShowNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleKeyboardNotification(_:)),
      name: UIResponder.keyboardWillHideNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleKeyboardNotification(_:)),
      name: UIResponder.keyboardDidHideNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleKeyboardWindowOrAppActivation(_:)),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleKeyboardWindowOrAppActivation(_:)),
      name: UIWindow.didBecomeKeyNotification,
      object: nil
    )

    applyViewport(reason: "viewDidLoad")

    videoView.onNeedsKeyframe = { [weak self] in
      Task { @MainActor [weak self] in
        self?.onNeedsKeyframe?()
      }
    }
    videoView.onVideoDimensionsChanged = { [weak self] dims in
      self?.reclampLocalViewportZoomIfNeeded()
      self?.indirectPointerController.invalidatePointerInteraction()
      self?.refreshMacCursorOverlay()
      self?.onVideoDimensionsChanged?(dims)
    }
    videoView.onDisplayLayerReplaced = { [weak self] newLayer in
      self?.schedulePictureInPictureControllerRebuildIfNeeded(for: newLayer)
    }
    videoView.onSampleRenderedInCurrentSwapchain = { [weak self] dims in
      self?.handleRenderedFrameDuringRotation(dims)
    }
    rebuildPictureInPictureController()

    pointerDisplayLink.setTickHandler { [weak self] in
      self?.handlePointerSmoothingTick()
    }
    magnifyMomentumDisplayLink.setTickHandler { [weak self] in
      self?.handlePinchMomentumTick()
    }

    wireInputCallbacks()
    configureOverlays()
    configureGestureRecognizers()
    applyModeConfiguration()
  }

  /// Schedules a PiP controller rebuild when the swapchain genuinely installs a new `AVSampleBufferDisplayLayer`,
  /// deferring past any in-flight AVKit delegate callback so an active/stopping controller is never torn down
  /// synchronously inside `pictureInPictureControllerDidStopPictureInPicture`.
  private func schedulePictureInPictureControllerRebuildIfNeeded(for newLayer: AVSampleBufferDisplayLayer) {
    guard pictureInPictureController?.displayLayer !== newLayer else { return }
    pipRebuildTask?.cancel()
    pipRebuildTask = Task { @MainActor [weak self, weak newLayer] in
      guard let self, let newLayer else { return }
      // Wait off-stack and allow any in-flight PiP transition to settle before replacing AVPictureInPictureController.
      for _ in 0..<40 {
        guard !Task.isCancelled else { return }
        if self.pictureInPictureController?.isActive != true,
           self.pictureInPictureController?.isStopping != true
        {
          break
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
      guard !Task.isCancelled else { return }
      guard self.videoView.displayLayer === newLayer else { return }
      guard self.pictureInPictureController?.displayLayer !== newLayer else { return }
      self.rebuildPictureInPictureController()
    }
  }

  /// Builds a PiP controller around the layer the session is currently presenting into.
  private func rebuildPictureInPictureController() {
    pipRebuildTask?.cancel()
    pipRebuildTask = nil
    let targetLayer = videoView.displayLayer
    guard pictureInPictureController?.displayLayer !== targetLayer else { return }
    pictureInPictureController?.stop()
    let controller = SessionPictureInPictureController(displayLayer: targetLayer)
    pictureInPictureController = controller
    onPictureInPictureControllerChanged?(controller)
  }

  private var isModalPresentationOrDismissalInFlight: Bool {
    var cursor: UIViewController? = self
    while let vc = cursor {
      if vc.isBeingPresented || vc.isBeingDismissed {
        return true
      }
      cursor = vc.parent
    }
    return false
  }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    HapticFeedback.shared.prepare()
    activeTransitionReason = nil
    applyViewport(reason: "viewDidAppear")
    retrySoftKeyboardIfNeeded()
  }

  public override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    activeTransitionReason = nil
    keyboardReconcileWorkItem?.cancel()
    keyboardReconcileWorkItem = nil
    magnifyMomentumDisplayLink.stop()
    pinchSettleKeyframeWorkItem?.cancel()
    pinchSettleKeyframeWorkItem = nil
    cancelPinchMomentumAndFinishIfNeeded()
    isLocalViewportPinchActive = false
    localPinchActivated = false
    localPinchLastScale = 1.0
    localPinchLastMidpoint = nil
    isLocalViewportPanActive = false
    lastLocalViewportPanTranslation = .zero
    pencilController.reset()
    indirectPointerController.reset()
    cancelRotationVisualTransitionForLaunchMask()
    if isReconfiguringMaskPresented {
      setReconfiguringMaskVisible(false)
    }
  }

  @objc private func handleSceneGeometryNotification(_ notification: Notification) {
    if let scene = notification.object as? UIScene {
      guard scene.session.role == .windowApplication else { return }
      if let hostScene = view.window?.windowScene, scene !== hostScene {
        return
      }
    }
    guard isViewLoaded, view.window != nil else { return }
    applyViewport(reason: "sceneDidActivate")
  }

  public override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
    super.viewWillTransition(to: size, with: coordinator)
    hidesLandscapeSystemChrome = (size.width > size.height && size.height > 0)
    onWillTransitionSize?(size)
    let isGenuineSizeTransition = (
      size != view.bounds.size
        && !isModalPresentationOrDismissalInFlight
        && shouldAutoMatchViewportSize
        && !isSessionLaunchMaskActive
    )
    if size != view.bounds.size && !isModalPresentationOrDismissalInFlight {
      resetLocalViewportZoom(animated: false)
    }
    if isGenuineSizeTransition {
      activeTransitionReason = "viewWillTransition"
      beginRotationVisualTransition(targetPixelSize: nil)
    }
    coordinator.animate(alongsideTransition: { [weak self] _ in
      self?.applyViewport(reason: "viewWillTransition")
    }, completion: { [weak self] _ in
      guard let self else { return }
      self.activeTransitionReason = nil
      self.applyViewport(reason: "viewWillTransitionCompleted")
      if self.isRotationTransitionActive {
        if self.hasReadyFrameAwaitingRotationAnimationEnd {
          self.completeRotationVisualTransition(animated: true, delayMs: 50)
        } else if !self.rotationExpectsSwapchainCommit && !(self.lastKnownSessionReconfiguringState ?? false) {
          self.completeRotationVisualTransition(animated: true, delayMs: 0)
        }
      }
    })
  }

  public override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyViewport(reason: "viewSafeAreaInsetsDidChange")
  }

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyViewport(reason: "viewDidLayoutSubviews")
    if interactionMode == .trackpad {
      let viewPt = viewPoint(fromNormalized: trackpadMachine.smoothedCursor)
      let style: CursorVisualStyle = trackpadMachine.isDragging ? .trackpadDrag : .trackpadHover
      trackpadPointerView.update(
        position: viewPt,
        style: style,
        visible: shouldShowVirtualTrackpadPointer
      )
    }
    refreshMacCursorOverlay()
  }

  private func syncHostedSafeAreaInsetsIfNeeded() {
    guard parent != nil,
          let window = view.window,
          view.bounds.width > 0,
          view.bounds.height > 0,
          window.bounds.width > 0,
          window.bounds.height > 0
    else { return }

    let windowSafeInView = view.convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
    let desiredTop = max(0, windowSafeInView.minY - view.bounds.minY)
    let desiredLeft = max(0, windowSafeInView.minX - view.bounds.minX)
    let desiredBottom = max(0, view.bounds.maxY - windowSafeInView.maxY)
    let desiredRight = max(0, view.bounds.maxX - windowSafeInView.maxX)

    let currentSafe = view.safeAreaInsets
    let currentAdd = additionalSafeAreaInsets
    let baseTop = currentSafe.top - currentAdd.top
    let baseLeft = currentSafe.left - currentAdd.left
    let baseBottom = currentSafe.bottom - currentAdd.bottom
    let baseRight = currentSafe.right - currentAdd.right

    let targetAdd = UIEdgeInsets(
      top: desiredTop - baseTop,
      left: desiredLeft - baseLeft,
      bottom: desiredBottom - baseBottom,
      right: desiredRight - baseRight
    )

    if abs(currentAdd.top - targetAdd.top) > 0.5
      || abs(currentAdd.left - targetAdd.left) > 0.5
      || abs(currentAdd.bottom - targetAdd.bottom) > 0.5
      || abs(currentAdd.right - targetAdd.right) > 0.5
    {
      additionalSafeAreaInsets = targetAdd
    }
  }

  private var lastKnownSessionReconfiguringState: Bool?
  private var lastReportedSafeAreaMetrics: SessionSafeAreaMetrics?
  private var lastReportedKeyboardOverlapHeight: CGFloat = 0

  /// Idempotent viewport layout and physical-pixel display-mode detector shared across
  /// `viewWillTransition(to:with:)`, `viewDidLayoutSubviews()`, and `UIScene` / trait changes.
  public func applyViewport(reason: String = "layout") {
    let resolvedReason = activeTransitionReason ?? reason
    let baseSafeFrame: CGRect
    let effectiveReservedBottom: CGFloat

    if autoReserveBottomDockHeight {
      // Single source of truth: when hosted in SwiftUI (`parent != nil`), read `UIWindow` safe-area directly
      // without mutating `additionalSafeAreaInsets` (preventing _UIHostingView <-> viewSafeAreaInsetsDidChange loops).
      if parent != nil,
         let window = view.window,
         view.bounds.width > 0,
         view.bounds.height > 0,
         window.bounds.width > 0,
         window.bounds.height > 0
      {
        let converted = view.convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
        let clamped = converted.intersection(view.bounds)
        baseSafeFrame = clamped.isNull ? view.safeAreaLayoutGuide.layoutFrame : clamped
      } else {
        baseSafeFrame = view.safeAreaLayoutGuide.layoutFrame
      }
      let safeBottom = max(0, view.bounds.maxY - baseSafeFrame.maxY)
      effectiveReservedBottom = SessionBottomBarLayout.reservedBottomViewportHeight(
        screenSize: view.bounds.size,
        safeAreaBottom: safeBottom
      )
    } else {
      syncHostedSafeAreaInsetsIfNeeded()
      baseSafeFrame = view.safeAreaLayoutGuide.layoutFrame
      effectiveReservedBottom = reservedBottomViewportHeight
    }

    let interfaceOrientation = view.window?.windowScene?.effectiveGeometry.interfaceOrientation
      ?? SessionSafeAreaMetrics.currentInterfaceOrientation()
    let leftSafe = max(0, baseSafeFrame.minX - view.bounds.minX)
    let rightSafe = max(0, view.bounds.maxX - baseSafeFrame.maxX)
    let topSafe = max(0, baseSafeFrame.minY - view.bounds.minY)
    let bottomSafe = max(0, view.bounds.maxY - baseSafeFrame.maxY)
    let safeMetrics = SessionSafeAreaMetrics(
      topInset: topSafe,
      bottomInset: bottomSafe,
      leadingInset: leftSafe,
      trailingInset: rightSafe,
      interfaceOrientation: interfaceOrientation
    )
    if view.bounds.width > 10, view.bounds.height > 10, lastReportedSafeAreaMetrics != safeMetrics {
      lastReportedSafeAreaMetrics = safeMetrics
      onLayoutEnvironmentChanged?(safeMetrics)
    }
    let cutout = safeMetrics.effectiveLandscapeCutoutInsets
    let leadingReserved = SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutout.leading)
    let trailingReserved = SessionBottomBarLayout.landscapeTrailingReservedWidth(
      forTrailingCutoutInset: cutout.trailing,
      screenHeight: view.bounds.height
    )

    let targetFrame = ViewportInputCoordinateMapper.videoContainerFrame(
      in: view.bounds,
      safeAreaLayoutFrame: baseSafeFrame,
      reservedBottomHeight: effectiveReservedBottom,
      enforceLandscapeSideMargin: enforceLandscapeSideSafeArea,
      leadingReservedSideWidth: leadingReserved,
      trailingReservedSideWidth: trailingReserved
    )

    let previousContainerFrame = videoContainerView.frame
    let containerFrameChanged = (previousContainerFrame != targetFrame)
    if containerFrameChanged {
      videoContainerView.frame = targetFrame
      indirectPointerController.invalidatePointerInteraction()
      let resizedSignificantly = previousContainerFrame.width > 10
        && previousContainerFrame.height > 10
        && (abs(previousContainerFrame.width - targetFrame.width) > 2
          || abs(previousContainerFrame.height - targetFrame.height) > 2)
      if resizedSignificantly {
        resetLocalViewportZoom(animated: false)
      } else if isLocalViewportZoomed {
        reclampLocalViewportZoomIfNeeded()
      }
    }
    let containerBounds = videoContainerView.bounds
    if !isVideoRoutedToExternalDisplay && videoView.superview === videoContainerView {
      if videoView.bounds.size != containerBounds.size || videoView.center != CGPoint(x: containerBounds.midX, y: containerBounds.midY) {
        videoView.transform = .identity
        videoView.frame = containerBounds
        let targetTransform = composedVideoTransform()
        videoView.transform = targetTransform
        lastTargetVideoTransform = targetTransform
      }
      if containerFrameChanged, keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: CACurrentMediaTime())
        applyVideoTransform(duration: 0)
      }
    }
    if viewportResizeMaskView.frame != targetFrame {
      viewportResizeMaskView.frame = targetFrame
    }
    refreshMacCursorOverlay()

    guard !isVideoRoutedToExternalDisplay else { return }
    guard containerBounds.width >= 64, containerBounds.height >= 64 else { return }
    guard view.window != nil, !isModalPresentationOrDismissalInFlight else { return }
    if let windowScene = view.window?.windowScene, windowScene.activationState == .background {
      return
    }
    if PictureInPicturePresenter.shared.isActive {
      return
    }
    let displayScale = resolvedPhysicalDisplayScale()
    let pixelSize = ViewportInputCoordinateMapper.physicalDisplaySize(
      forPointSize: containerBounds.size,
      displayScale: displayScale
    )

    // Drawer open/drag/detent/close and keyboard show/hide/frame changes (plus short post-transition HUD restore grace)
    // must NEVER trigger a non-authoritative display reconfiguration or flash `"正在调整画面…"`;
    // real rotations/scene changes still bypass immediately.
    let isAuthoritative = ViewportInputCoordinateMapper.isAuthoritativeTransitionReason(resolvedReason)
    if let windowScene = view.window?.windowScene,
       windowScene.activationState != .foregroundActive,
       !isAuthoritative
    {
      return
    }
    let nowMedia = CACurrentMediaTime()
    let inDrawerSuppression = isDrawerPresented || nowMedia < drawerTransitionGraceUntil
    let inKeyboardSuppression = isSoftKeyboardActive
      || keyboardAvoidance.isKeyboardVisible
      || nowMedia < keyboardTransitionGraceUntil
    if (inDrawerSuppression || inKeyboardSuppression) && !isAuthoritative {
      return
    }
    guard shouldAutoMatchViewportSize else {
      return
    }

    if let previous = lastAppliedViewportPixelSize {
      guard ViewportInputCoordinateMapper.isSignificantDisplaySizeChange(from: previous, to: pixelSize) else {
        return
      }
    }
    let hadPrevious = (lastAppliedViewportPixelSize != nil)
    lastAppliedViewportPixelSize = pixelSize
    videoView.expectedHostDisplaySize = pixelSize

    if hadPrevious {
      if !isSessionLaunchMaskActive {
        rotationExpectsSwapchainCommit = true
        beginRotationVisualTransition(targetPixelSize: pixelSize)
      }
      remapInputStateForNewViewport()
    }
    onViewportPixelSizeChanged?(pixelSize)
    onViewportPixelSizeChangedWithReason?(pixelSize, resolvedReason)
  }

  /// Flushes old frames, recreates the `AVSampleBufferDisplayLayer` swapchain (only if even-rounded dimensions changed),
  /// and resets input zoom/pan for a newly committed display mode.
  public func prepareForCommittedDisplayMode(_ displaySize: DisplaySize) {
    let evenSize = ViewportInputCoordinateMapper.evenPixelSize(displaySize)
    if !isVideoRoutedToExternalDisplay && shouldAutoMatchViewportSize {
      lastAppliedViewportPixelSize = evenSize
    }
    if !isSessionLaunchMaskActive && !isVideoRoutedToExternalDisplay {
      rotationExpectsSwapchainCommit = true
      hasSwapchainRecreatedForCurrentRotation = true
      beginRotationVisualTransition(targetPixelSize: evenSize)
    } else if isVideoRoutedToExternalDisplay {
      videoView.endRotationTailFrameHold(animated: false)
    }
    remapInputStateForNewViewport()
    videoView.recreateSwapchain(targetDisplaySize: evenSize)
    view.bringSubviewToFront(viewportResizeMaskView)
    if isReconfiguringMaskPresented {
      armAbsoluteMaskWatchdog()
    }
  }

  /// Synchronizes the stored single-app viewport baseline without triggering a swapchain recreate or resize event.
  public func syncBuiltInViewportBaseline(_ displaySize: DisplaySize?) {
    guard !isVideoRoutedToExternalDisplay else { return }
    lastAppliedViewportPixelSize = displaySize.map(ViewportInputCoordinateMapper.evenPixelSize)
  }

  /// Applies a host-confirmed desktop mode/display change without polluting the single-app viewport baseline.
  public func applyDesktopModeDisplayChange(mode: DesktopMode, displaySize: DisplaySize) {
    let evenSize = ViewportInputCoordinateMapper.evenPixelSize(displaySize)
    videoView.expectedHostDisplaySize = evenSize
    if mode == .singleApp && !isVideoRoutedToExternalDisplay && shouldAutoMatchViewportSize {
      lastAppliedViewportPixelSize = evenSize
    }
    videoView.endRotationTailFrameHold(animated: false)
    remapInputStateForNewViewport()
    videoView.recreateSwapchain(
      targetDisplaySize: evenSize,
      force: false,
      preserveDisplayedFrame: true
    )
    onNeedsKeyframe?()
  }

  /// Captures the currently displayed decoded Mac video frame if the live surface is active.
  public func copyCurrentDisplayedPixelBuffer() -> CVPixelBuffer? {
    guard !isReconfiguringMaskPresented else { return nil }
    return videoView.copyCurrentDisplayedPixelBuffer()
  }

  /// Captures the currently visible Mac canvas image and its frame in window coordinates
  /// for seamless shared-element collapse on disconnect and frosted cold-start transitions.
  public func captureCanvasSnapshotInWindow() -> (image: UIImage?, frameInWindow: CGRect?) {
    guard isViewLoaded else { return (nil, nil) }
    let frameInWindow: CGRect? = if let window = view.window {
      videoContainerView.convert(videoContainerView.bounds, to: window)
    } else if videoContainerView.bounds.width > 1, videoContainerView.bounds.height > 1 {
      videoContainerView.frame
    } else {
      nil
    }
    let image = videoView.captureCurrentFrameImage()
    return (image, frameInWindow)
  }

  public func updateResizeMaskContent(_ content: ResizeMaskPresentationContent) {
    if viewportResizeMaskView.appliedContent != content {
      viewportResizeMaskView.apply(content: content)
    }
  }

  private func armAbsoluteMaskWatchdog() {
    maskWatchdogWorkItem?.cancel()
    if !isSessionLaunchMaskActive && isRotationTransitionActive {
      maskWatchdogWorkItem = nil
      return
    }
    let timeout = isSessionLaunchMaskActive
      ? Self.launchMaskSafetyCeilingSeconds
      : Self.absoluteMaskWatchdogSeconds
    let watchdog = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.activeTransitionReason = nil
      self.isHoldingMaskForPendingCommit = false
      self.lastKnownSessionReconfiguringState = false
      self.isSessionLaunchMaskActive = false
      self.setReconfiguringMaskVisible(false)
    }
    maskWatchdogWorkItem = watchdog
    DispatchQueue.main.asyncAfter(
      deadline: .now() + timeout,
      execute: watchdog
    )
  }

  private func beginRotationVisualTransition(targetPixelSize: DisplaySize?) {
    rotationCrossfadeDelayTask?.cancel()
    rotationCrossfadeDelayTask = nil
    videoView.beginRotationTailFrameHold()
    isRotationTransitionActive = true
    videoView.isAwaitingRotationRenderedFrame = true
    hasReadyFrameAwaitingRotationAnimationEnd = false
    if let targetPixelSize {
      rotationPendingTargetPixelSize = targetPixelSize
    }

    rotationFallbackMaskWorkItem?.cancel()
    let fallbackItem = DispatchWorkItem { [weak self] in
      guard let self, self.isRotationTransitionActive, !self.isSessionLaunchMaskActive else { return }
      self.setReconfiguringMaskVisible(true)
    }
    rotationFallbackMaskWorkItem = fallbackItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + Self.rotationFallbackMaskDelaySeconds,
      execute: fallbackItem
    )

    rotationSafetyCeilingWorkItem?.cancel()
    let ceilingItem = DispatchWorkItem { [weak self] in
      guard let self, self.isRotationTransitionActive else { return }
      self.activeTransitionReason = nil
      self.lastKnownSessionReconfiguringState = false
      self.completeRotationVisualTransition(animated: true, delayMs: 0)
    }
    rotationSafetyCeilingWorkItem = ceilingItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + Self.rotationSafetyCeilingSeconds,
      execute: ceilingItem
    )
  }

  private func handleRenderedFrameDuringRotation(_ dims: CGSize) {
    guard isRotationTransitionActive && !isSessionLaunchMaskActive else { return }
    let w = Int(dims.width.rounded())
    let h = Int(dims.height.rounded())
    guard w > 0, h > 0 else { return }

    if let target = rotationPendingTargetPixelSize {
      let exactMatch = abs(w - target.width) <= 4 && abs(h - target.height) <= 4
      let orientationMatch = (w > h) == (target.width > target.height)
      guard exactMatch || (hasSwapchainRecreatedForCurrentRotation && orientationMatch) else { return }
    } else {
      guard hasSwapchainRecreatedForCurrentRotation else { return }
    }

    if activeTransitionReason != nil {
      hasReadyFrameAwaitingRotationAnimationEnd = true
    } else {
      completeRotationVisualTransition(animated: true, delayMs: 50)
    }
  }

  private func completeRotationVisualTransition(animated: Bool, delayMs: Int) {
    rotationFallbackMaskWorkItem?.cancel()
    rotationFallbackMaskWorkItem = nil
    rotationSafetyCeilingWorkItem?.cancel()
    rotationSafetyCeilingWorkItem = nil
    rotationCrossfadeDelayTask?.cancel()
    rotationCrossfadeDelayTask = nil

    let finish: @MainActor () -> Void = { [weak self] in
      guard let self else { return }
      self.isRotationTransitionActive = false
      self.videoView.isAwaitingRotationRenderedFrame = false
      self.rotationExpectsSwapchainCommit = false
      self.hasSwapchainRecreatedForCurrentRotation = false
      self.hasReadyFrameAwaitingRotationAnimationEnd = false
      self.rotationPendingTargetPixelSize = nil
      if self.isReconfiguringMaskPresented && !self.isSessionLaunchMaskActive {
        self.setReconfiguringMaskVisible(false)
      }
      self.videoView.endRotationTailFrameHold(animated: animated, duration: 0.18)
    }

    if delayMs > 0 && animated {
      rotationCrossfadeDelayTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(delayMs))
        guard let self, !Task.isCancelled else { return }
        self.rotationCrossfadeDelayTask = nil
        finish()
      }
    } else {
      finish()
    }
  }

  public func notifyReconfigurationSkippedNoOp() {
    guard isRotationTransitionActive && !isSessionLaunchMaskActive else { return }
    rotationExpectsSwapchainCommit = false
    if activeTransitionReason == nil {
      completeRotationVisualTransition(animated: true, delayMs: 0)
    }
  }

  private func cancelRotationVisualTransitionForLaunchMask() {
    rotationFallbackMaskWorkItem?.cancel()
    rotationFallbackMaskWorkItem = nil
    rotationSafetyCeilingWorkItem?.cancel()
    rotationSafetyCeilingWorkItem = nil
    rotationCrossfadeDelayTask?.cancel()
    rotationCrossfadeDelayTask = nil
    isRotationTransitionActive = false
    videoView.isAwaitingRotationRenderedFrame = false
    rotationExpectsSwapchainCommit = false
    hasSwapchainRecreatedForCurrentRotation = false
    hasReadyFrameAwaitingRotationAnimationEnd = false
    rotationPendingTargetPixelSize = nil
    videoView.endRotationTailFrameHold(animated: false)
  }

  /// Presents the resize mask while awaiting coalesced reconfiguration commit; never dismisses on a fixed 0.25s/0.38s timer
  /// (dismissal is strictly driven by `MaskDismissalEvidenceMachine` via `syncSessionReconfiguringMask(false)` or the 1.5s safety watchdog).
  private func holdReconfiguringMaskForPendingCommit() {
    maskHoldWorkItem?.cancel()
    maskHoldWorkItem = nil
    isHoldingMaskForPendingCommit = true
    setReconfiguringMaskVisible(true)
    armAbsoluteMaskWatchdog()
  }

  /// Foreground return: drops any mask bookkeeping left over from before the app was backgrounded, so a stale
  /// "正在调整画面…" veil can never reappear over a live stream that never changed size.
  public func discardStaleReconfigurationAfterForeground() {
    activeTransitionReason = nil
    isHoldingMaskForPendingCommit = false
    lastKnownSessionReconfiguringState = false
    isSessionLaunchMaskActive = false
    maskHoldWorkItem?.cancel()
    maskHoldWorkItem = nil
    maskWatchdogWorkItem?.cancel()
    maskWatchdogWorkItem = nil
    cancelRotationVisualTransitionForLaunchMask()
    setReconfiguringMaskVisible(false)
  }

  public func syncSessionReconfiguringMask(_ isSessionReconfiguring: Bool, isLaunchTransition: Bool = false) {
    let wasSessionReconfiguring = lastKnownSessionReconfiguringState ?? false
    let wasLaunchTransition = isSessionLaunchMaskActive
    lastKnownSessionReconfiguringState = isSessionReconfiguring
    isSessionLaunchMaskActive = isSessionReconfiguring && isLaunchTransition
    if isSessionReconfiguring {
      maskHoldWorkItem?.cancel()
      isHoldingMaskForPendingCommit = false
      if isVideoRoutedToExternalDisplay {
        activeTransitionReason = nil
        cancelRotationVisualTransitionForLaunchMask()
        setReconfiguringMaskVisible(false)
        videoView.endRotationTailFrameHold(animated: false)
        return
      }
      if isLaunchTransition {
        activeTransitionReason = nil
        cancelRotationVisualTransitionForLaunchMask()
        if suppressLaunchVisualMask {
          setReconfiguringMaskVisible(false)
        } else {
          setReconfiguringMaskVisible(true)
          if !wasSessionReconfiguring || wasLaunchTransition != isSessionLaunchMaskActive {
            armAbsoluteMaskWatchdog()
          }
        }
      } else {
        let targetPixelSize = lastAppliedViewportPixelSize
        beginRotationVisualTransition(targetPixelSize: targetPixelSize)
      }
    } else {
      isHoldingMaskForPendingCommit = false
      if isRotationTransitionActive {
        let readyWithoutSwapchain = !hasSwapchainRecreatedForCurrentRotation
        let readyWithRenderedFrame = hasSwapchainRecreatedForCurrentRotation && videoView.hasRenderedFrameInCurrentSwapchain
        if activeTransitionReason == nil && (readyWithoutSwapchain || readyWithRenderedFrame) {
          completeRotationVisualTransition(
            animated: true,
            delayMs: readyWithRenderedFrame ? 50 : 0
          )
        }
      } else if activeTransitionReason == nil {
        setReconfiguringMaskVisible(false)
      }
    }
  }

  /// Fades the dark frosted resize mask in (`0.12s`) on `.reconfiguring` and out (`0.18s`) once the first-frame gate passes,
  /// enabling `isUserInteractionEnabled = true` while visible so mid-rotation touches never leak to the remote display,
  /// backed by an unconditional `1.5s` (or `16s` for launch transitions) watchdog so canvas gestures can never stay permanently blocked.
  public func setReconfiguringMaskVisible(_ visible: Bool) {
    guard visible != isReconfiguringMaskPresented else { return }
    isReconfiguringMaskPresented = visible
    if isViewLoaded {
      view.bringSubviewToFront(viewportResizeMaskView)
    }

    if visible {
      indirectPointerController.reset()
      armAbsoluteMaskWatchdog()
      if let resolved = onResolveResizeMaskContent?() {
        updateResizeMaskContent(resolved)
      }
      viewportResizeMaskView.isHidden = false
      viewportResizeMaskView.isUserInteractionEnabled = true
      viewportResizeMaskView.activityIndicator.startAnimating()
      UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
        self.viewportResizeMaskView.alpha = 1.0
      }
    } else {
      maskWatchdogWorkItem?.cancel()
      maskWatchdogWorkItem = nil
      maskHoldWorkItem?.cancel()
      maskHoldWorkItem = nil
      isHoldingMaskForPendingCommit = false
      isSessionLaunchMaskActive = false
      viewportResizeMaskView.isUserInteractionEnabled = false
      UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
        self.viewportResizeMaskView.alpha = 0.0
      } completion: { [weak self] _ in
        guard let self, !self.isReconfiguringMaskPresented else { return }
        self.viewportResizeMaskView.activityIndicator.stopAnimating()
        self.viewportResizeMaskView.isHidden = true
      }
    }
    indirectPointerController.invalidatePointerInteraction()
  }

  private func remapInputStateForNewViewport() {
    resetLocalViewportZoom(animated: false)
    keyboardAvoidance.resetForNewViewport()
    if !keyboardAvoidance.isKeyboardVisible {
      applyVideoTransform(duration: 0)
    }
    magnifyMomentumDisplayLink.stop()
    isPinchMomentumActive = false
    pinchMomentumVelocity = 0
    pinchSettleKeyframeWorkItem?.cancel()
    pinchSettleKeyframeWorkItem = nil
    pinchObservedTwoTouches = false
    pinchHasEndedEarlyOnSingleFinger = false
    pinchDidEmitValidSamples = false
    activePinchAnchorNormalized = nil
    _ = touchscreenMachine.reset()
    _ = trackpadMachine.reset()
    pencilController.reset()
    indirectPointerController.reset()
    indirectPointerController.invalidatePointerInteraction()
    touchFeedbackHideWorkItem?.cancel()
    touchFeedbackLayer.removeAnimation(forKey: "touchFeedbackOpacityFade")
    touchFeedbackLayer.opacity = 0
    if interactionMode == .trackpad {
      let viewPt = viewPoint(fromNormalized: trackpadMachine.smoothedCursor)
      trackpadPointerView.update(
        position: viewPt,
        style: .trackpadHover,
        visible: shouldShowVirtualTrackpadPointer
      )
    }
  }

  private func resolvedPhysicalDisplayScale() -> CGFloat {
    if let windowScale = view.window?.windowScene?.screen.scale, windowScale >= 1.0 {
      return windowScale
    }
    if traitCollection.displayScale >= 1.0 {
      return traitCollection.displayScale
    }
    return 3.0
  }

  public func setSoftKeyboardVisible(_ visible: Bool) {
    if visible && isRemoteKeyboardInputBlocked {
      wantsSoftKeyboard = false
      softKeyboardRaiseAttempts = 0
      isSoftKeyboardActive = false
      if inputViewProxy.isFirstResponder {
        _ = inputViewProxy.resignFirstResponder()
      }
      onKeyboardStateChanged?(false)
      return
    }
    keyboardTransitionGraceUntil = CACurrentMediaTime() + 0.45
    isSoftKeyboardActive = visible
    if visible {
      wantsSoftKeyboard = true
      softKeyboardRaiseAttempts = 0
      raiseSoftKeyboardIfPossible()
      if view.window != nil {
        scheduleKeyboardReconciliation(after: 0.85)
      }
    } else {
      wantsSoftKeyboard = false
      softKeyboardRaiseAttempts = 0
      _ = inputViewProxy.resignFirstResponder()
      scheduleKeyboardReconciliation(after: 0.45)
      if !keyboardAvoidance.isKeyboardVisible, abs(keyboardAvoidance.currentOffsetY) > 0.01 {
        _ = keyboardAvoidance.updateKeyboardFrame(
          isVisible: false,
          keyboardTopY: view.bounds.maxY,
          keyboardOverlapHeight: 0,
          textInputState: latestTextInputState,
          videoContainerFrame: videoContainerView.frame,
          hostDisplaySize: resolvedHostDisplaySizeForAvoidance(),
          videoDimensions: videoView.videoDimensions,
          scaleMode: videoScaleMode,
          zoomScale: viewportZoomScale,
          zoomTranslation: viewportZoomTranslation,
          now: CACurrentMediaTime()
        )
        applyVideoTransform(duration: 0.24)
      }
    }
  }

  /// Reconciles orphaned keyboard/avoidance flags when UIKit drops a hide notification, fails an asynchronous raise,
  /// or returns from a system modal (e.g. Passkey/Face ID/Touch ID sheet) without Veil holding first responder.
  @discardableResult
  public func reconcileKeyboardStateIfNeeded(force: Bool = false) -> Bool {
    guard isViewLoaded else { return false }
    if inputViewProxy.isFirstResponder {
      return false
    }
    if !force && view.window == nil && wantsSoftKeyboard {
      return false
    }
    if !force && wantsSoftKeyboard && view.window != nil && softKeyboardRaiseAttempts < Self.maxSoftKeyboardRaiseAttempts {
      return false
    }

    var didClearAny = false
    if wantsSoftKeyboard || isSoftKeyboardActive {
      wantsSoftKeyboard = false
      softKeyboardRaiseAttempts = 0
      isSoftKeyboardActive = false
      onKeyboardStateChanged?(false)
      didClearAny = true
    }

    if keyboardAvoidance.isKeyboardVisible
      || abs(keyboardAvoidance.currentOffsetY) > 0.01
      || lastReportedKeyboardOverlapHeight > 0.5
    {
      let wasSystemVisible = keyboardAvoidance.isKeyboardVisible
      let previousOffset = keyboardAvoidance.currentOffsetY
      _ = keyboardAvoidance.updateKeyboardFrame(
        isVisible: false,
        keyboardTopY: view.bounds.maxY,
        keyboardOverlapHeight: 0,
        textInputState: latestTextInputState,
        videoContainerFrame: videoContainerView.frame,
        hostDisplaySize: resolvedHostDisplaySizeForAvoidance(),
        videoDimensions: videoView.videoDimensions,
        scaleMode: videoScaleMode,
        zoomScale: viewportZoomScale,
        zoomTranslation: viewportZoomTranslation,
        now: CACurrentMediaTime()
      )
      if wasSystemVisible {
        onSystemKeyboardVisibilityChanged?(false)
      }
      reportKeyboardOverlapHeightIfNeeded(0)
      if abs(keyboardAvoidance.currentOffsetY - previousOffset) > 0.5
        || abs(videoView.transform.ty - viewportZoomTranslation.y) > 0.5
      {
        applyVideoTransform(duration: 0.24)
      }
      didClearAny = true
    }

    return didClearAny
  }

  private func scheduleKeyboardReconciliation(after delay: TimeInterval) {
    keyboardReconcileWorkItem?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.keyboardReconcileWorkItem = nil
      _ = self.reconcileKeyboardStateIfNeeded(force: false)
    }
    keyboardReconcileWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
  }

  @objc private func handleKeyboardWindowOrAppActivation(_ notification: Notification) {
    guard isViewLoaded, let hostWindow = view.window else { return }
    if let win = notification.object as? UIWindow, win !== hostWindow {
      return
    }
    _ = reconcileKeyboardStateIfNeeded(force: false)
    scheduleKeyboardReconciliation(after: 0.25)
  }

  /// Ensures hardware keyboard events reach Mac even when the soft keyboard stays hidden.
  public func ensureHardwareKeyboardFocusIfPossible() {
    guard isViewLoaded,
          view.window != nil,
          !isRemoteKeyboardInputBlocked,
          !inputViewProxy.isFirstResponder,
          !isFirstResponder
    else {
      return
    }
    _ = becomeFirstResponder()
  }

  /// Moves `videoView` into an external display host view for full-screen output while keeping this
  /// view controller active as the built-in trackpad surface.
  public func attachVideoViewToExternalHost(
    _ hostView: UIView,
    externalDisplayPixelSize: DisplaySize? = nil,
    updateActiveSwapchainSize: Bool = true,
    requestKeyframe: Bool = true
  ) {
    isVideoRoutedToExternalDisplay = true
    self.externalDisplayPixelSize = externalDisplayPixelSize
    resetLocalViewportZoom(animated: false)
    pencilController.isDirectCanvasInputEnabled = false
    pencilController.reset()
    indirectPointerController.reset()
    indirectPointerController.invalidatePointerInteraction()
    cancelPinchMomentumAndFinishIfNeeded()
    cancelRotationVisualTransitionForLaunchMask()
    videoView.endRotationTailFrameHold(animated: false)
    setReconfiguringMaskVisible(false)
    if isViewLoaded {
      view.backgroundColor = .clear
      view.isOpaque = false
      view.isHidden = false
      view.alpha = 1.0
      view.isUserInteractionEnabled = true
      videoContainerView.backgroundColor = .clear
      videoContainerView.isHidden = true
      viewportResizeMaskView.layer.removeAllAnimations()
      viewportResizeMaskView.alpha = 0
      viewportResizeMaskView.isHidden = true
      viewportResizeMaskView.isUserInteractionEnabled = false
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    videoView.layer.removeAllAnimations()
    videoView.layer.masksToBounds = false
    videoView.layer.cornerRadius = 0
    videoView.layer.borderWidth = 0
    videoView.layer.opacity = 1.0
    videoView.transform = .identity
    CATransaction.commit()

    videoView.isHidden = false
    videoView.alpha = 1.0
    videoView.videoScaleMode = .aspectFit
    videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    if videoView.superview !== hostView {
      hostView.addSubview(videoView)
    }
    videoView.frame = hostView.bounds
    hostView.setNeedsLayout()
    hostView.layoutIfNeeded()
    videoView.setNeedsLayout()
    videoView.layoutIfNeeded()
    videoView.prepareForWindowSceneTransfer(
      targetDisplaySize: externalDisplayPixelSize,
      updateActiveSwapchainSize: updateActiveSwapchainSize,
      requestKeyframe: requestKeyframe
    )
    trackpadPointerView.update(position: .zero, style: .hidden, visible: false)
    mountMacCursorOverlay(in: hostView, below: nil)
    let initialCursor = trackpadMachine.ensureExternalCursorReady()
    refreshMacCursorOverlay()
    onPointerEvent?(initialCursor.x, initialCursor.y, [])
  }

  /// Re-syncs `videoView` frame, layer scale, and cursor overlay inside the external display host view
  /// after scene geometry transitions (e.g. initial zero bounds -> physical display bounds).
  public func syncExternalVideoHostLayout(
    in hostView: UIView,
    requestKeyframeIfNoFrames: Bool = true
  ) {
    guard isVideoRoutedToExternalDisplay else { return }
    let needsReparent = videoView.superview !== hostView
    let targetBounds = hostView.bounds
    let frameMismatch = abs(videoView.frame.minX - targetBounds.minX) > 0.5
      || abs(videoView.frame.minY - targetBounds.minY) > 0.5
      || abs(videoView.frame.width - targetBounds.width) > 0.5
      || abs(videoView.frame.height - targetBounds.height) > 0.5
    let layerFrameMismatch = abs(videoView.displayLayer.frame.minX - videoView.bounds.minX) > 0.5
      || abs(videoView.displayLayer.frame.minY - videoView.bounds.minY) > 0.5
      || abs(videoView.displayLayer.frame.width - videoView.bounds.width) > 0.5
      || abs(videoView.displayLayer.frame.height - videoView.bounds.height) > 0.5

    if needsReparent || frameMismatch || layerFrameMismatch || videoView.videoScaleMode != .aspectFit || videoView.isHidden {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      videoView.layer.removeAllAnimations()
      videoView.layer.masksToBounds = false
      videoView.layer.cornerRadius = 0
      videoView.layer.borderWidth = 0
      videoView.layer.opacity = 1.0
      videoView.transform = .identity
      CATransaction.commit()

      videoView.isHidden = false
      videoView.alpha = 1.0
      videoView.videoScaleMode = .aspectFit
      videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      if needsReparent {
        hostView.addSubview(videoView)
      }
      if frameMismatch || needsReparent {
        videoView.frame = targetBounds
      }
      hostView.setNeedsLayout()
      hostView.layoutIfNeeded()
      videoView.setNeedsLayout()
      videoView.layoutIfNeeded()
    }
    videoView.refreshExternalDisplaySurfaceLayoutIfNeeded(
      requestKeyframeIfNoFrames: requestKeyframeIfNoFrames
    )
    mountMacCursorOverlay(in: hostView, below: nil)
    refreshMacCursorOverlay()
  }

  /// Reclaims `videoView` back to the built-in session canvas and restores scaling and transforms.
  public func restoreVideoViewFromExternalHost(videoScaleMode restoredScaleMode: VideoScaleMode) {
    cancelRotationVisualTransitionForLaunchMask()
    isVideoRoutedToExternalDisplay = false
    externalDisplayPixelSize = nil
    resetLocalViewportZoom(animated: false)
    touchFeedbackController?.clearAll(animated: false)
    pencilController.isDirectCanvasInputEnabled = true
    indirectPointerController.reset()
    indirectPointerController.invalidatePointerInteraction()
    cancelPinchMomentumAndFinishIfNeeded()

    if isViewLoaded {
      view.backgroundColor = .black
      view.isOpaque = true
      view.isHidden = false
      view.alpha = 1.0
      videoContainerView.backgroundColor = .black
      videoContainerView.isHidden = false
      videoContainerView.clipsToBounds = true
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      videoContainerView.layer.sublayerTransform = CATransform3DIdentity
      videoView.layer.masksToBounds = false
      videoView.layer.cornerRadius = 0
      videoView.layer.borderWidth = 0
      videoView.layer.opacity = 1.0
      CATransaction.commit()
    }
    videoView.isHidden = false
    videoView.alpha = 1.0
    videoView.autoresizingMask = []
    videoView.videoScaleMode = restoredScaleMode
    if videoView.superview !== videoContainerView {
      videoContainerView.addSubview(videoView)
    }
    videoView.transform = .identity
    videoView.frame = videoContainerView.bounds
    let targetTransform = composedVideoTransform()
    videoView.transform = targetTransform
    lastTargetVideoTransform = targetTransform
    videoView.setNeedsLayout()
    videoView.layoutIfNeeded()
    videoView.prepareForWindowSceneTransfer(
      targetDisplaySize: nil,
      updateActiveSwapchainSize: false,
      requestKeyframe: true
    )
    macCursorOverlayView.setCursorScale(1.0)
    mountMacCursorOverlay(in: view, below: viewportResizeMaskView)
    refreshMacCursorOverlay()

    if isViewLoaded {
      applyViewport(reason: "layout")
      applyModeConfiguration()
    }
  }

  /// Raises the hidden input view, retrying briefly when UIKit cannot take first responder yet.
  private func raiseSoftKeyboardIfPossible() {
    guard wantsSoftKeyboard else { return }
    if inputViewProxy.becomeFirstResponder() {
      softKeyboardRaiseAttempts = 0
      return
    }
    guard view.window != nil else {
      // Still being attached: `viewDidAppear` retries once the view has a window.
      return
    }
    guard softKeyboardRaiseAttempts < Self.maxSoftKeyboardRaiseAttempts else {
      // Nothing will raise it: hand the intent back so the bottom bar returns instead of staying behind a keyboard that
      // is not up, rather than leaving the client convinced its keyboard is visible forever.
      wantsSoftKeyboard = false
      softKeyboardRaiseAttempts = 0
      isSoftKeyboardActive = false
      onKeyboardStateChanged?(false)
      return
    }
    softKeyboardRaiseAttempts += 1
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.softKeyboardRaiseRetryDelay) { [weak self] in
      guard let self, self.wantsSoftKeyboard, !self.inputViewProxy.isFirstResponder else { return }
      self.raiseSoftKeyboardIfPossible()
    }
  }

  /// A keyboard the client asked for before this view was in a window is raised now that it is.
  private func retrySoftKeyboardIfNeeded() {
    guard wantsSoftKeyboard, !inputViewProxy.isFirstResponder else { return }
    softKeyboardRaiseAttempts = 0
    raiseSoftKeyboardIfPossible()
  }

  /// Synchronizes host `TextInputState` (`textInputFocus` / `textInputMoved`) for live keyboard avoidance & caret tracking.
  public func updateTextInputState(
    _ state: TextInputState?,
    eventKind: TextInputEventKind,
    sequence: UInt64,
    now: TimeInterval = CACurrentMediaTime()
  ) {
    let stateChanged = (state != latestTextInputState)
    let sequenceChanged = (sequence != lastAppliedTextInputSequence)
    guard stateChanged || sequenceChanged else { return }

    latestTextInputState = state
    lastAppliedTextInputSequence = sequence

    let didOffsetChange = keyboardAvoidance.updateTextInputState(
      state,
      eventKind: eventKind,
      videoContainerFrame: videoContainerView.frame,
      hostDisplaySize: resolvedHostDisplaySizeForAvoidance(),
      videoDimensions: videoView.videoDimensions,
      scaleMode: videoScaleMode,
      zoomScale: viewportZoomScale,
      zoomTranslation: viewportZoomTranslation,
      now: now
    )
    if didOffsetChange {
      applyVideoTransform(duration: 0.24)
    }
    refreshMacCursorOverlay()
  }

  public var focusedTextInputFrame: CGRect? {
    guard let frame = latestTextInputState?.frame,
          KeyboardViewportAvoidanceCalculator.isValidFrame(frame)
    else { return nil }
    return frame
  }

  public var currentMacCursorShape: MacCursorShape {
    macCursorOverlayView.shape
  }

  public var isMacCursorVisible: Bool {
    macCursorOverlayView.isCursorVisible
  }

  /// Receives live `NSCursor` shape updates pushed by Host Batch B (`ControlResponse.cursorShape`).
  /// Pass `nil` to revert to client-side smart fallback inference (`.iBeam` inside `focusedTextInputFrame`, `.arrow` otherwise).
  public func updateRemoteCursorShape(_ shape: MacCursorShape?) {
    guard remoteCursorShape != shape else { return }
    remoteCursorShape = shape
    refreshMacCursorOverlay()
  }

  /// Returns a `ViewportInputCoordinateMapper` in root `view` coordinates that reflects the exact
  /// local viewport zoom/pan and keyboard avoidance vertical translation applied to `videoView`.
  public func currentViewportCoordinateMapper() -> ViewportInputCoordinateMapper {
    ViewportInputCoordinateMapper(
      viewportBounds: videoContainerView.frame,
      hostDisplaySize: resolvedHostDisplaySizeForAvoidance(),
      videoDimensions: videoView.videoDimensions,
      scaleMode: videoScaleMode,
      contentOffsetY: keyboardAvoidance.currentOffsetY,
      contentZoomScale: viewportZoomScale,
      contentZoomTranslation: viewportZoomTranslation
    )
  }

  private func resolvedHostDisplaySizeForAvoidance() -> DisplaySize {
    if let expected = videoView.expectedHostDisplaySize, expected.width > 0, expected.height > 0 {
      return expected
    }
    if let applied = lastAppliedViewportPixelSize, applied.width > 0, applied.height > 0 {
      return applied
    }
    let dims = videoView.videoDimensions
    if dims.width > 0, dims.height > 0 {
      return DisplaySize(width: Int(dims.width.rounded()), height: Int(dims.height.rounded()))
    }
    return DisplaySize(
      width: max(1, Int(videoContainerView.bounds.width.rounded())),
      height: max(1, Int(videoContainerView.bounds.height.rounded()))
    )
  }

  @objc private func handleKeyboardNotification(_ notification: Notification) {
    guard isViewLoaded else { return }
    let isHiding = (notification.name == UIResponder.keyboardWillHideNotification
      || notification.name == UIResponder.keyboardDidHideNotification)
    if isScreenLocked && !isHiding { return }
    // App Library search bar or modal editor sheet owns first-responder status while open; never let its
    // system keyboard trigger remote canvas avoidance transforms or dismiss sync.
    if (isDrawerPresented || isOverlayPresented) && !inputViewProxy.isFirstResponder && !isSoftKeyboardActive && !isHiding {
      return
    }
    guard let userInfo = notification.userInfo,
          let rawEndFrame = (userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
    else { return }

    let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
    let curveRaw = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue
      ?? UIView.AnimationCurve.easeInOut.rawValue

    let endFrameInView: CGRect
    if let window = view.window {
      let inWindow = window.convert(rawEndFrame, from: nil)
      endFrameInView = view.convert(inWindow, from: window)
    } else {
      endFrameInView = view.convert(rawEndFrame, from: nil)
    }

    #if DEBUG
    let accDesc: String = {
      guard let acc = inputViewProxy.inputAccessoryView, let aw = acc.window else { return "acc=nil" }
      let inAW = aw.convert(acc.bounds, from: acc)
      let inV = view.window.map { view.convert($0.convert(inAW, from: aw), from: $0) } ?? inAW
      return String(format: "acc=[%.0f,%.0f,%.0f,%.0f] hidden=%d", inV.minX, inV.minY, inV.width, inV.height, acc.isHidden ? 1 : 0)
    }()
    let shortName = notification.name.rawValue.replacingOccurrences(of: "UIKeyboard", with: "").replacingOccurrences(of: "Notification", with: "")
    debugKeyboardEventLog.append(
      String(format: "%@ end=[%.0f,%.0f,%.0f,%.0f] fr=%d soft=%d %@",
             shortName, endFrameInView.minX, endFrameInView.minY, endFrameInView.width, endFrameInView.height,
             inputViewProxy.isFirstResponder ? 1 : 0, isSoftKeyboardActive ? 1 : 0, accDesc)
    )
    if debugKeyboardEventLog.count > 20 {
      debugKeyboardEventLog.removeFirst(debugKeyboardEventLog.count - 20)
    }
    #endif

    // Ignore spurious keyboardWillChangeFrame / keyboardWillShow notifications emitted when our input view
    // is neither first responder nor actively requested for Veil input (e.g. OS Passkey / AutoFill / transition chrome).
    let allowZeroDurationFallback = (notification.name != UIResponder.keyboardDidHideNotification)
    if (notification.name == UIResponder.keyboardWillChangeFrameNotification
      || notification.name == UIResponder.keyboardWillShowNotification),
       !inputViewProxy.isFirstResponder,
       !isSoftKeyboardActive
    {
      applyKeyboardFrameUpdate(
        endFrameInView: CGRect(x: 0, y: view.bounds.maxY, width: view.bounds.width, height: 0),
        isHiding: true,
        duration: duration,
        curveRaw: curveRaw,
        now: CACurrentMediaTime(),
        allowZeroDurationFallback: allowZeroDurationFallback
      )
      return
    }

    applyKeyboardFrameUpdate(
      endFrameInView: endFrameInView,
      isHiding: isHiding,
      duration: duration,
      curveRaw: curveRaw,
      now: CACurrentMediaTime(),
      allowZeroDurationFallback: allowZeroDurationFallback
    )
  }

  @objc private func handleKeyboardDidShowNotification(_ notification: Notification) {
    guard isViewLoaded, !isScreenLocked else { return }
    if !inputViewProxy.isFirstResponder && !isSoftKeyboardActive {
      return
    }
    guard keyboardAvoidance.isKeyboardVisible else { return }
    let currentTopY = keyboardAvoidance.keyboardTopY
    let adjustedTopY = resolvedKeyboardTopYIncludingAccessory(reportedTopY: currentTopY, isVisible: true)
    guard adjustedTopY < currentTopY - 1.5 else { return }
    let overlapHeight = max(0, view.bounds.maxY - adjustedTopY)
    let previousOffsetY = keyboardAvoidance.currentOffsetY
    _ = keyboardAvoidance.updateKeyboardFrame(
      isVisible: true,
      keyboardTopY: adjustedTopY,
      keyboardOverlapHeight: overlapHeight,
      textInputState: latestTextInputState,
      videoContainerFrame: videoContainerView.frame,
      hostDisplaySize: resolvedHostDisplaySizeForAvoidance(),
      videoDimensions: videoView.videoDimensions,
      scaleMode: videoScaleMode,
      zoomScale: viewportZoomScale,
      zoomTranslation: viewportZoomTranslation,
      now: CACurrentMediaTime()
    )
    if abs(keyboardAvoidance.currentOffsetY - previousOffsetY) > 0.5 {
      applyVideoTransform(duration: 0.20)
    }
    reportKeyboardOverlapHeightIfNeeded(overlapHeight)
  }

  private func reportKeyboardOverlapHeightIfNeeded(_ overlapHeight: CGFloat) {
    let clamped = max(0, overlapHeight)
    guard abs(clamped - lastReportedKeyboardOverlapHeight) > 0.5 else { return }
    lastReportedKeyboardOverlapHeight = clamped
    onKeyboardOverlapHeightChanged?(clamped)
  }

  private func resolvedKeyboardTopYIncludingAccessory(
    reportedTopY: CGFloat,
    isVisible: Bool
  ) -> CGFloat {
    guard isVisible,
          let accessory = inputViewProxy.inputAccessoryView,
          let accessoryWindow = accessory.window,
          !accessory.isHidden,
          accessory.alpha > 0.01,
          accessory.bounds.height > 1
    else {
      return reportedTopY
    }

    let inAccessoryWindow = accessoryWindow.convert(accessory.bounds, from: accessory)
    let accessoryInView: CGRect
    if let hostWindow = view.window {
      let inHostWindow = hostWindow.convert(inAccessoryWindow, from: accessoryWindow)
      accessoryInView = view.convert(inHostWindow, from: hostWindow)
    } else {
      accessoryInView = view.convert(inAccessoryWindow, from: accessoryWindow)
    }

    // On iOS 26+, keyboardWillChangeFrame can report the settled keyboard body frame excluding the
    // self-sizing UIInputView (46pt InputAccessoryBar) docked immediately above it. Include the live
    // accessory bar top edge so lifted inputs never tuck behind Esc/Tab/⌘C/⌘V.
    let accessorySitsAboveOrWithinKeyboard =
      accessoryInView.height > 1
      && accessoryInView.minY >= view.bounds.minY
      && accessoryInView.minY < reportedTopY
      && accessoryInView.maxY <= reportedTopY + accessoryInView.height + 24

    return accessorySitsAboveOrWithinKeyboard ? min(reportedTopY, accessoryInView.minY) : reportedTopY
  }

  private func applyKeyboardFrameUpdate(
    endFrameInView: CGRect,
    isHiding: Bool,
    duration: TimeInterval,
    curveRaw: Int,
    now: TimeInterval,
    allowZeroDurationFallback: Bool = true
  ) {
    keyboardTransitionGraceUntil = CACurrentMediaTime() + max(0.45, duration + 0.20)

    let intersection = view.bounds.intersection(endFrameInView)
    let isVisible = !isHiding && !intersection.isNull && intersection.height > 1.0
    let keyboardTopY = isVisible
      ? resolvedKeyboardTopYIncludingAccessory(reportedTopY: intersection.minY, isVisible: true)
      : view.bounds.maxY
    let overlapHeight = isVisible ? max(0, view.bounds.maxY - keyboardTopY) : 0

    let wasSystemVisible = keyboardAvoidance.isKeyboardVisible
    let previousOffsetY = keyboardAvoidance.currentOffsetY
    _ = keyboardAvoidance.updateKeyboardFrame(
      isVisible: isVisible,
      keyboardTopY: keyboardTopY,
      keyboardOverlapHeight: overlapHeight,
      textInputState: latestTextInputState,
      videoContainerFrame: videoContainerView.frame,
      hostDisplaySize: resolvedHostDisplaySizeForAvoidance(),
      videoDimensions: videoView.videoDimensions,
      scaleMode: videoScaleMode,
      zoomScale: viewportZoomScale,
      zoomTranslation: viewportZoomTranslation,
      now: now
    )

    if wasSystemVisible != keyboardAvoidance.isKeyboardVisible {
      onSystemKeyboardVisibilityChanged?(keyboardAvoidance.isKeyboardVisible)
    }
    if !keyboardAvoidance.isKeyboardVisible && !inputViewProxy.isFirstResponder && (isHiding || !wantsSoftKeyboard) {
      let hadKeyboardState = wantsSoftKeyboard || isSoftKeyboardActive || (wasSystemVisible != keyboardAvoidance.isKeyboardVisible)
      wantsSoftKeyboard = false
      softKeyboardRaiseAttempts = 0
      isSoftKeyboardActive = false
      if hadKeyboardState {
        onKeyboardStateChanged?(false)
      }
    }
    reportKeyboardOverlapHeightIfNeeded(overlapHeight)

    let offsetChanged = abs(keyboardAvoidance.currentOffsetY - previousOffsetY) > 0.5
    let effectiveDuration: TimeInterval
    let effectiveCurveRaw: Int?
    if duration > 0.001 {
      effectiveDuration = duration
      effectiveCurveRaw = curveRaw
    } else if allowZeroDurationFallback && offsetChanged {
      effectiveDuration = 0.24
      effectiveCurveRaw = nil
    } else {
      effectiveDuration = 0
      effectiveCurveRaw = nil
    }
    applyVideoTransform(duration: effectiveDuration, curveRaw: effectiveCurveRaw)
  }

  @discardableResult
  private func recomputeKeyboardAvoidance(now: TimeInterval) -> KeyboardAvoidanceResult {
    keyboardAvoidance.recompute(
      textInputState: latestTextInputState,
      videoContainerFrame: videoContainerView.frame,
      hostDisplaySize: resolvedHostDisplaySizeForAvoidance(),
      videoDimensions: videoView.videoDimensions,
      scaleMode: videoScaleMode,
      zoomScale: viewportZoomScale,
      zoomTranslation: viewportZoomTranslation,
      now: now
    )
  }

  private func handleLocalTypingResumed() {
    guard keyboardAvoidance.isKeyboardVisible else { return }
    let wasManual = keyboardAvoidance.isUserManuallyPanned
    keyboardAvoidance.noteLocalTypingOrKeyInput()
    if wasManual {
      let previousOffset = keyboardAvoidance.currentOffsetY
      _ = recomputeKeyboardAvoidance(now: CACurrentMediaTime())
      if abs(keyboardAvoidance.currentOffsetY - previousOffset) > 0.5 {
        applyVideoTransform(duration: 0.24)
      }
    }
  }

  private func composedVideoTransform() -> CGAffineTransform {
    let scale = viewportZoomScale
    let tx = viewportZoomTranslation.x
    let ty = viewportZoomTranslation.y + keyboardAvoidance.currentOffsetY
    if abs(scale - 1.0) < 0.0001 && abs(tx) < 0.0001 && abs(ty) < 0.0001 {
      return .identity
    }
    return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
  }

  /// Resets built-in Full Desktop local viewport zoom/pan back to `1.0x / .zero`.
  public func resetLocalViewportZoom(animated: Bool) {
    isLocalViewportPinchActive = false
    localPinchActivated = false
    localPinchLastScale = 1.0
    localPinchLastMidpoint = nil
    isLocalViewportPanActive = false
    lastLocalViewportPanTranslation = .zero
    indirectLocalPinchLastScale = 1.0

    let hadOffset = localViewportZoom.scale > 1.0001
      || abs(localViewportZoom.translation.x) > 0.01
      || abs(localViewportZoom.translation.y) > 0.01
    localViewportZoom.reset()
    if keyboardAvoidance.isKeyboardVisible {
      _ = recomputeKeyboardAvoidance(now: CACurrentMediaTime())
    }
    if hadOffset && isViewLoaded {
      applyVideoTransform(duration: animated ? 0.24 : 0)
    }
    syncLocalViewportGestureConfiguration()
    notifyViewportZoomChangedIfNeeded()
  }

  private func reclampLocalViewportZoomIfNeeded() {
    guard isLocalViewportZoomEnabled, localViewportZoom.scale > 1.0001 else { return }
    let previousTranslation = localViewportZoom.translation
    let mapper = currentViewportCoordinateMapper()
    localViewportZoom.reclamp(viewportBounds: mapper.viewportBounds, baseVideoRect: mapper.baseVideoRect())
    if hypot(localViewportZoom.translation.x - previousTranslation.x, localViewportZoom.translation.y - previousTranslation.y) > 0.05 {
      if keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: CACurrentMediaTime())
      }
      applyVideoTransform(duration: 0)
    }
  }

  private func syncLocalViewportGestureConfiguration() {
    let isTouchscreen = interactionMode == .touchscreen
    let localZoomEnabled = isLocalViewportZoomEnabled
    twoFingerScrollGesture?.isEnabled = !isTouchscreen || (localZoomEnabled && localViewportZoom.isZoomed)
    rotationGesture?.isEnabled = !isTouchscreen && !localZoomEnabled
    twoFingerDoubleTapGesture?.interTapFailTimeout = (isTouchscreen || localZoomEnabled) ? 0 : 0.185
  }

  private func notifyViewportZoomChangedIfNeeded() {
    let active = isLocalViewportZoomed
    let scale = active ? localViewportZoom.scale : 1.0
    let tenths = active ? Int((scale * 10.0).rounded()) : 10
    guard active != lastReportedZoomIsActive || tenths != lastReportedZoomTenths else { return }
    lastReportedZoomIsActive = active
    lastReportedZoomTenths = tenths
    onViewportZoomChanged?(scale, active)
  }

  private func followTrackpadCursorForLocalZoomIfNeeded() {
    guard interactionMode == .trackpad, isLocalViewportZoomed else { return }
    let mapper = currentViewportCoordinateMapper()
    var visibleRect = videoContainerView.frame
    if keyboardAvoidance.isKeyboardVisible {
      let aboveKeyboard = CGRect(
        x: view.bounds.minX,
        y: view.bounds.minY,
        width: view.bounds.width,
        height: max(0, keyboardAvoidance.keyboardTopY - view.bounds.minY)
      )
      let intersected = visibleRect.intersection(aboveKeyboard)
      if !intersected.isNull && intersected.height > 1 {
        visibleRect = intersected
      }
    }
    let moved = localViewportZoom.followTrackpadCursor(
      normalizedCursor: trackpadMachine.smoothedCursor,
      viewportBounds: mapper.viewportBounds,
      baseVideoRect: mapper.baseVideoRect(),
      visibleViewportRect: visibleRect,
      keyboardOffsetY: keyboardAvoidance.currentOffsetY
    )
    if moved {
      if keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: CACurrentMediaTime())
      }
      applyVideoTransform(duration: 0)
    }
  }

  private func applyVideoTransform(duration: TimeInterval, curveRaw: Int? = nil) {
    guard !isVideoRoutedToExternalDisplay, videoView.superview === videoContainerView else {
      return
    }
    let target = composedVideoTransform()
    let referenceTransform = (videoTransformAnimator != nil) ? lastTargetVideoTransform : videoView.transform
    let transformUnchanged = abs(referenceTransform.a - target.a) < 0.0001
      && abs(referenceTransform.b - target.b) < 0.0001
      && abs(referenceTransform.c - target.c) < 0.0001
      && abs(referenceTransform.d - target.d) < 0.0001
      && abs(referenceTransform.tx - target.tx) < 0.05
      && abs(referenceTransform.ty - target.ty) < 0.05
    if transformUnchanged && interactionMode != .trackpad && !latestHardwareCursorState.isVisible {
      return
    }
    if transformUnchanged && videoTransformAnimator != nil {
      let viewPt = viewPoint(fromNormalized: trackpadMachine.smoothedCursor)
      let style: CursorVisualStyle = trackpadMachine.isDragging ? .trackpadDrag : .trackpadHover
      trackpadPointerView.update(
        position: viewPt,
        style: style,
        visible: shouldShowVirtualTrackpadPointer
      )
      refreshMacCursorOverlay()
      return
    }
    videoTransformAnimator?.stopAnimation(true)
    videoTransformAnimator = nil
    lastTargetVideoTransform = target
    indirectPointerController.invalidatePointerInteraction()

    let applyBlock = {
      self.videoView.transform = target
      if self.interactionMode == .trackpad {
        let viewPt = self.viewPoint(fromNormalized: self.trackpadMachine.smoothedCursor)
        let style: CursorVisualStyle = self.trackpadMachine.isDragging ? .trackpadDrag : .trackpadHover
        self.trackpadPointerView.update(
          position: viewPt,
          style: style,
          visible: self.shouldShowVirtualTrackpadPointer
        )
      }
      self.refreshMacCursorOverlay()
    }

    guard isViewLoaded, duration > 0.001 else {
      applyBlock()
      return
    }
    if let curveRaw {
      // Preserve exact system keyboard animation curve when responding to UIKeyboard notifications.
      let curveOption = UIView.AnimationOptions(rawValue: UInt(max(0, curveRaw)) << 16)
      UIView.animate(
        withDuration: duration,
        delay: 0,
        options: [curveOption, .beginFromCurrentState, .allowUserInteraction],
        animations: applyBlock
      )
    } else {
      let response = max(0.16, min(0.32, CGFloat(duration)))
      let omega = (2.0 * CGFloat.pi) / response
      let timing = UISpringTimingParameters(
        mass: 1.0,
        stiffness: omega * omega,
        damping: 2.0 * 0.98 * omega,
        initialVelocity: .zero
      )
      let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
      animator.addAnimations(applyBlock)
      animator.addCompletion { [weak self] _ in
        if self?.videoTransformAnimator === animator {
          self?.videoTransformAnimator = nil
        }
      }
      videoTransformAnimator = animator
      animator.startAnimation()
    }
  }

  public override var canBecomeFirstResponder: Bool { true }

  public override var keyCommands: [UIKeyCommand]? {
    guard !isRemoteKeyboardInputBlocked else { return [] }
    let shortcuts: [(String, UIKeyModifierFlags, UInt32, [UInt32])] = [
      (UIKeyCommand.inputEscape, [], Keysym.escape, []),
      (UIKeyCommand.inputUpArrow, [], Keysym.up, []),
      (UIKeyCommand.inputDownArrow, [], Keysym.down, []),
      (UIKeyCommand.inputLeftArrow, [], Keysym.left, []),
      (UIKeyCommand.inputRightArrow, [], Keysym.right, []),
      ("c", .command, UInt32(UnicodeScalar("c").value), [Keysym.commandLeft]),
      ("v", .command, UInt32(UnicodeScalar("v").value), [Keysym.commandLeft]),
      ("x", .command, UInt32(UnicodeScalar("x").value), [Keysym.commandLeft]),
      ("a", .command, UInt32(UnicodeScalar("a").value), [Keysym.commandLeft]),
      ("z", .command, UInt32(UnicodeScalar("z").value), [Keysym.commandLeft]),
      ("w", .command, UInt32(UnicodeScalar("w").value), [Keysym.commandLeft]),
      ("q", .command, UInt32(UnicodeScalar("q").value), [Keysym.commandLeft]),
      ("\t", .command, Keysym.tab, [Keysym.commandLeft]),
      (" ", .command, UInt32(UnicodeScalar(" ").value), [Keysym.commandLeft]),
    ]
    return shortcuts.map { input, modifiers, _, _ in
      let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: #selector(handleKeyCommand(_:)))
      command.wantsPriorityOverSystemBehavior = true
      return command
    }
  }

  @objc private func handleKeyCommand(_ command: UIKeyCommand) {
    guard !isRemoteKeyboardInputBlocked else { return }
    guard let input = command.input else { return }
    let keysym: UInt32? = switch input {
    case UIKeyCommand.inputEscape: Keysym.escape
    case UIKeyCommand.inputUpArrow: Keysym.up
    case UIKeyCommand.inputDownArrow: Keysym.down
    case UIKeyCommand.inputLeftArrow: Keysym.left
    case UIKeyCommand.inputRightArrow: Keysym.right
    case "\t": Keysym.tab
    default: input.unicodeScalars.first.flatMap(Keysym.forScalar)
    }
    guard let keysym else { return }

    var mods: [UInt32] = []
    if command.modifierFlags.contains(.control) { mods.append(Keysym.controlLeft) }
    if command.modifierFlags.contains(.alternate) { mods.append(Keysym.optionLeft) }
    if command.modifierFlags.contains(.shift) { mods.append(Keysym.shiftLeft) }
    if command.modifierFlags.contains(.command) { mods.append(Keysym.commandLeft) }

    if mods.isEmpty {
      handleLocalTypingResumed()
      onKeyEvent?(keysym, true)
      onKeyEvent?(keysym, false)
    } else {
      handleLocalTypingResumed()
      onKeyCombo?(mods, keysym)
    }
  }

  internal func handleKeyCommandForTesting(_ command: UIKeyCommand) {
    handleKeyCommand(command)
  }

  internal func insertSoftKeyboardTextForTesting(_ text: String) {
    wireInputCallbacksIfNeededForTesting()
    inputViewProxy.insertText(text)
  }

  private func wireInputCallbacksIfNeededForTesting() {
    if inputViewProxy.onInsertText == nil {
      wireInputCallbacks()
    }
  }

  public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    guard !isRemoteKeyboardInputBlocked else {
      super.pressesBegan(presses, with: event)
      return
    }
    var handled = false
    for press in presses {
      guard let key = press.key, let sym = KeysymMapper.keysym(for: key) else { continue }
      activeHardwareKeysyms[key.keyCode] = sym
      handleLocalTypingResumed()
      onKeyEvent?(sym, true)
      handled = true
    }
    if !handled {
      super.pressesBegan(presses, with: event)
    }
  }

  public override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if isRemoteKeyboardInputBlocked {
      var releasedTracked = false
      for press in presses {
        guard let key = press.key, let sym = activeHardwareKeysyms.removeValue(forKey: key.keyCode) else { continue }
        onKeyEvent?(sym, false)
        releasedTracked = true
      }
      if !releasedTracked {
        super.pressesEnded(presses, with: event)
      }
      return
    }
    var handled = false
    for press in presses {
      guard let key = press.key else { continue }
      if let sym = activeHardwareKeysyms.removeValue(forKey: key.keyCode) ?? KeysymMapper.keysym(for: key) {
        onKeyEvent?(sym, false)
        handled = true
      }
    }
    if !handled {
      super.pressesEnded(presses, with: event)
    }
  }

  public override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    pressesEnded(presses, with: event)
  }

  // MARK: - Setup

  private func wireInputCallbacks() {
    inputViewProxy.onInsertText = { [weak self] text in
      guard let self, !self.isRemoteKeyboardInputBlocked else { return }
      self.handleLocalTypingResumed()
      self.onTextInput?(text)
    }
    inputViewProxy.onKeyEvent = { [weak self] sym, down in
      guard let self else { return }
      if down {
        guard !self.isRemoteKeyboardInputBlocked else { return }
        self.handleLocalTypingResumed()
      }
      self.onKeyEvent?(sym, down)
    }
    inputViewProxy.onKeyTap = { [weak self] sym in
      guard let self, !self.isRemoteKeyboardInputBlocked else { return }
      self.handleLocalTypingResumed()
      self.onKeyEvent?(sym, true)
      self.onKeyEvent?(sym, false)
    }
    inputViewProxy.onKeyCombo = { [weak self] mods, sym in
      guard let self, !self.isRemoteKeyboardInputBlocked else { return }
      self.handleLocalTypingResumed()
      self.onKeyCombo?(mods, sym)
    }
    inputViewProxy.onPasteClipboard = { [weak self] in
      guard let self, !self.isRemoteKeyboardInputBlocked else { return }
      self.handleLocalTypingResumed()
      self.onPasteClipboard?()
    }
    inputViewProxy.onKeyboardStateChanged = { [weak self] visible in
      guard let self else { return }
      self.keyboardTransitionGraceUntil = CACurrentMediaTime() + 0.45
      self.isSoftKeyboardActive = visible
      if visible {
        self.keyboardReconcileWorkItem?.cancel()
        self.keyboardReconcileWorkItem = nil
      } else {
        self.scheduleKeyboardReconciliation(after: 0.45)
      }
      self.onKeyboardStateChanged?(visible)
    }
    inputViewProxy.onManualDismiss = { [weak self] in
      self?.onManualKeyboardDismissed?()
    }
  }

  private func configureOverlays() {
    touchFeedbackLayer.path = UIBezierPath(ovalIn: CGRect(x: -10, y: -10, width: 20, height: 20)).cgPath
    touchFeedbackLayer.fillColor = UIColor.white.withAlphaComponent(0.32).cgColor
    touchFeedbackLayer.strokeColor = UIColor.white.withAlphaComponent(0.88).cgColor
    touchFeedbackLayer.lineWidth = 2.0
    touchFeedbackLayer.opacity = 0
    view.layer.addSublayer(touchFeedbackLayer)

    view.addSubview(trackpadPointerView)
    macCursorOverlayView.onBoundsDidChange = { [weak self] in
      self?.refreshMacCursorOverlay()
    }
    if !isVideoRoutedToExternalDisplay && macCursorOverlayView.superview == nil {
      mountMacCursorOverlay(in: view, below: nil)
    }
    view.addSubview(viewportResizeMaskView)
  }

  private func configureGestureRecognizers() {
    let directOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

    singleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
    singleTapGesture.numberOfTouchesRequired = 1
    singleTapGesture.numberOfTapsRequired = 1
    singleTapGesture.allowedTouchTypes = directOnly
    singleTapGesture.delegate = self

    twoFingerTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
    twoFingerTapGesture.numberOfTouchesRequired = 2
    twoFingerTapGesture.numberOfTapsRequired = 1
    twoFingerTapGesture.allowedTouchTypes = directOnly
    twoFingerTapGesture.delegate = self

    secondaryClickGesture = UITapGestureRecognizer(target: self, action: #selector(handleSecondaryClick(_:)))
    secondaryClickGesture.numberOfTouchesRequired = 1
    secondaryClickGesture.numberOfTapsRequired = 1
    secondaryClickGesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    secondaryClickGesture.buttonMaskRequired = .secondary
    secondaryClickGesture.isEnabled = false
    secondaryClickGesture.delegate = self

    twoFingerDoubleTapGesture = ShortWindowTwoFingerDoubleTapRecognizer(target: self, action: #selector(handleTwoFingerDoubleTap(_:)))
    twoFingerDoubleTapGesture.numberOfTouchesRequired = 2
    twoFingerDoubleTapGesture.numberOfTapsRequired = 2
    twoFingerDoubleTapGesture.allowedTouchTypes = directOnly
    twoFingerDoubleTapGesture.delegate = self

    threeFingerTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleToggleHUD(_:)))
    threeFingerTapGesture.numberOfTouchesRequired = 3
    threeFingerTapGesture.numberOfTapsRequired = 1
    threeFingerTapGesture.allowedTouchTypes = directOnly
    threeFingerTapGesture.delegate = self

    longPressGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    longPressGesture.minimumPressDuration = 0.5
    longPressGesture.numberOfTouchesRequired = 1
    longPressGesture.allowableMovement = 14
    longPressGesture.allowedTouchTypes = directOnly
    longPressGesture.delegate = self

    oneFingerPanGesture = UIPanGestureRecognizer(target: self, action: #selector(handleOneFingerPan(_:)))
    oneFingerPanGesture.minimumNumberOfTouches = 1
    oneFingerPanGesture.maximumNumberOfTouches = 1
    oneFingerPanGesture.allowedTouchTypes = directOnly
    oneFingerPanGesture.delegate = self

    twoFingerScrollGesture = UIPanGestureRecognizer(target: self, action: #selector(handleScrollPan(_:)))
    twoFingerScrollGesture.minimumNumberOfTouches = 2
    twoFingerScrollGesture.maximumNumberOfTouches = 2
    twoFingerScrollGesture.allowedTouchTypes = directOnly
    twoFingerScrollGesture.allowedScrollTypesMask = []
    twoFingerScrollGesture.delegate = self

    threeFingerDragGesture = UIPanGestureRecognizer(target: self, action: #selector(handleThreeFingerDrag(_:)))
    threeFingerDragGesture.minimumNumberOfTouches = 3
    threeFingerDragGesture.maximumNumberOfTouches = 3
    threeFingerDragGesture.allowedTouchTypes = directOnly
    threeFingerDragGesture.delegate = self

    pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    pinchGesture.allowedTouchTypes = directOnly
    pinchGesture.delegate = self

    rotationGesture = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))
    rotationGesture.allowedTouchTypes = directOnly
    rotationGesture.delegate = self

    fourFingerGesture = TrackpadFourFingerGestureRecognizer(target: self, action: #selector(handleFourFinger(_:)))
    fourFingerGesture.delegate = self

    touchObserverGesture = TrackpadTouchObservationRecognizer(target: nil, action: nil)
    touchObserverGesture.delegate = self
    touchObserverGesture.onTouchesBegan = { [weak self] _ in
      guard let self else { return }
      if self.interactionMode == .trackpad && self.trackpadMachine.state == .scrollMomentum {
        self.execute(actions: self.trackpadMachine.catchMomentumIfNeeded())
      }
    }
    touchObserverGesture.onActiveTouchesChanged = { [weak self] windowPoints, _ in
      guard let self else { return }
      guard self.isVideoRoutedToExternalDisplay, self.interactionMode == .trackpad else {
        if windowPoints.isEmpty {
          self.touchFeedbackController?.clearAll(animated: false)
        }
        return
      }
      self.touchFeedbackController?.updateActiveTouches(
        windowPoints: windowPoints,
        style: self.currentTouchFeedbackStyle()
      )
    }

    singleTapGesture.require(toFail: oneFingerPanGesture)
    singleTapGesture.require(toFail: longPressGesture)
    singleTapGesture.require(toFail: fourFingerGesture)
    twoFingerTapGesture.require(toFail: twoFingerScrollGesture)
    twoFingerTapGesture.require(toFail: pinchGesture)
    twoFingerTapGesture.require(toFail: rotationGesture)
    twoFingerTapGesture.require(toFail: twoFingerDoubleTapGesture)
    twoFingerTapGesture.require(toFail: fourFingerGesture)
    threeFingerTapGesture.require(toFail: threeFingerDragGesture)
    threeFingerTapGesture.require(toFail: fourFingerGesture)

    view.addGestureRecognizer(singleTapGesture)
    view.addGestureRecognizer(twoFingerTapGesture)
    view.addGestureRecognizer(twoFingerDoubleTapGesture)
    view.addGestureRecognizer(threeFingerTapGesture)
    view.addGestureRecognizer(longPressGesture)
    view.addGestureRecognizer(oneFingerPanGesture)
    view.addGestureRecognizer(twoFingerScrollGesture)
    view.addGestureRecognizer(threeFingerDragGesture)
    view.addGestureRecognizer(pinchGesture)
    view.addGestureRecognizer(rotationGesture)
    view.addGestureRecognizer(fourFingerGesture)
    view.addGestureRecognizer(touchObserverGesture)

    configurePencilInteractionController()
    configureIndirectPointerController()
  }

  private func configurePencilInteractionController() {
    pencilController.isDirectCanvasInputEnabled = !isVideoRoutedToExternalDisplay
    pencilController.isStylusPressureEnabled = isStylusPressureEnabled
    pencilController.isInputBlockedProvider = { [weak self] in
      guard let self else { return true }
      return self.isReconfiguringMaskPresented
        || self.viewportResizeMaskView.isUserInteractionEnabled
        || self.isRotationTransitionActive
    }
    pencilController.isPointInsideContentProvider = { [weak self] pointInView in
      guard let self else { return false }
      let pointInContainer = self.view.convert(pointInView, to: self.videoContainerView)
      guard self.videoContainerView.bounds.width > 0,
            self.videoContainerView.bounds.height > 0,
            self.videoContainerView.bounds.contains(pointInContainer)
      else { return false }
      return !self.excludedHUDRects.contains(where: { $0.contains(pointInView) })
    }
    pencilController.normalizedPointProvider = { [weak self] pointInView in
      guard let self else { return CGPoint(x: 0.5, y: 0.5) }
      let pointInVideo = self.view.convert(pointInView, to: self.videoView)
      return self.videoView.normalizedPoint(from: pointInVideo)
    }
    pencilController.onPointerEvent = { [weak self] x, y, buttons in
      guard let self else { return }
      self.indirectPointerController.hideHardwareCursor()
      if !buttons.isEmpty {
        for entry in self.delayedReleaseWorkItems {
          entry.work.cancel()
        }
        self.delayedReleaseWorkItems.removeAll()
      }
      self.onPointerEvent?(x, y, buttons)
    }
    pencilController.onStylusEvent = { [weak self] x, y, pressure, tiltX, tiltY, buttons, phase in
      guard let self else { return }
      self.indirectPointerController.hideHardwareCursor()
      if !buttons.isEmpty || phase == .down {
        for entry in self.delayedReleaseWorkItems {
          entry.work.cancel()
        }
        self.delayedReleaseWorkItems.removeAll()
      }
      self.onStylusEvent?(x, y, pressure, tiltX, tiltY, buttons, phase)
    }
    pencilController.onPencilCanvasTap = { [weak self] norm in
      guard let self else { return }
      self.indirectPointerController.hideHardwareCursor()
      let now = CACurrentMediaTime()
      self.onCanvasTap?()
      self.onUserCanvasTap?(norm)
      self.autoShowKeyboardIfTapLandsInFocusedTextInput(norm)
      self.recordRecentCanvasTapAndReevaluateIfNeeded(normalizedPoint: norm, timestamp: now)
    }
    pencilController.onBarrelDoubleTap = { [weak self] action in
      self?.onPencilBarrelDoubleTap?(action)
    }
    pencilController.attach(to: view)
    view.bringSubviewToFront(viewportResizeMaskView)
  }

  private func configureIndirectPointerController() {
    indirectPointerController.isInputBlockedProvider = { [weak self] in
      guard let self else { return true }
      return self.isReconfiguringMaskPresented
        || self.viewportResizeMaskView.isUserInteractionEnabled
        || self.isRotationTransitionActive
        || self.isDrawerPresented
        || self.isOverlayPresented
        || self.isScreenLocked
    }
    indirectPointerController.isPointerHidingBlockedProvider = { [weak self] in
      guard let self else { return true }
      return self.isReconfiguringMaskPresented
        || self.viewportResizeMaskView.isUserInteractionEnabled
        || self.isRotationTransitionActive
        || self.isDrawerPresented
        || self.isOverlayPresented
        || self.isScreenLocked
        || self.isPointerOverHUD
    }
    indirectPointerController.activeContentRectInViewProvider = { [weak self] in
      self?.activeIndirectContentRectInView() ?? .zero
    }
    indirectPointerController.isPointInsideContentProvider = { [weak self] pointInView in
      guard let self else { return false }
      let rect = self.activeIndirectContentRectInView()
      guard rect.width > 1, rect.height > 1, rect.contains(pointInView) else {
        return false
      }
      return !self.excludedHUDRects.contains(where: { $0.contains(pointInView) })
    }
    indirectPointerController.normalizedPointProvider = { [weak self] pointInView in
      self?.normalizedPointForIndirectPointer(fromViewPoint: pointInView) ?? CGPoint(x: 0.5, y: 0.5)
    }
    indirectPointerController.activeSurfaceSizeProvider = { [weak self] in
      self?.activeTrackpadSurfaceSize() ?? .zero
    }
    indirectPointerController.onPointerEvent = { [weak self] x, y, buttons in
      guard let self else { return }
      if !buttons.isEmpty {
        for entry in self.delayedReleaseWorkItems {
          entry.work.cancel()
        }
        self.delayedReleaseWorkItems.removeAll()
      }
      self.onPointerEvent?(x, y, buttons)
    }
    indirectPointerController.onScrollEvent = { [weak self] x, y, dx, dy, phase in
      self?.onScrollEvent?(x, y, dx, dy, phase)
    }
    indirectPointerController.onIndirectPinchEvent = { [weak self] phase, anchorNormalized, scale in
      self?.handleIndirectPinch(phase: phase, anchorNormalized: anchorNormalized, scale: scale)
    }
    indirectPointerController.onIndirectCanvasClick = { [weak self] norm, buttons in
      guard let self else { return }
      self.cancelPinchMomentumAndFinishIfNeeded()
      self.onCanvasTap?()
      self.onUserCanvasTap?(norm)
      if buttons.contains(.left) {
        self.ensureHardwareKeyboardFocusIfPossible()
        self.autoShowKeyboardIfTapLandsInFocusedTextInput(norm)
        self.recordRecentCanvasTapAndReevaluateIfNeeded(normalizedPoint: norm, timestamp: CACurrentMediaTime())
      }
    }
    indirectPointerController.onCursorNormalizedMoved = { [weak self] norm in
      guard let self else { return }
      self.trackpadMachine.syncCursorPosition(norm)
      if !self.isIndirectPointerSuppressingVirtualCursor {
        self.isIndirectPointerSuppressingVirtualCursor = true
        self.trackpadPointerView.update(position: .zero, style: .hidden, visible: false)
      }
      if self.isVideoRoutedToExternalDisplay {
        self.refreshMacCursorOverlay()
      }
    }
    indirectPointerController.onHardwareCursorStateChanged = { [weak self] state in
      guard let self else { return }
      self.latestHardwareCursorState = state
      if state.isVisible {
        self.trackpadMachine.syncCursorPosition(state.normalizedPoint)
        if !self.isIndirectPointerSuppressingVirtualCursor {
          self.isIndirectPointerSuppressingVirtualCursor = true
        }
        self.trackpadPointerView.update(position: .zero, style: .hidden, visible: false)
      }
      self.refreshMacCursorOverlay()
    }
    indirectPointerController.attach(to: view)
    view.bringSubviewToFront(viewportResizeMaskView)
  }

  private func mountMacCursorOverlay(in container: UIView, below sibling: UIView?) {
    macCursorOverlayView.frame = container.bounds
    macCursorOverlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    if let sibling, sibling.superview === container {
      container.insertSubview(macCursorOverlayView, belowSubview: sibling)
    } else if macCursorOverlayView.superview !== container {
      container.addSubview(macCursorOverlayView)
    } else {
      container.bringSubviewToFront(macCursorOverlayView)
    }
  }

  private func resolveEffectiveMacCursorShape(at normalizedPoint: CGPoint) -> MacCursorShape {
    if let remoteCursorShape {
      return remoteCursorShape
    }
    if let textFrame = focusedTextInputFrame, textFrame.contains(normalizedPoint) {
      return .iBeam
    }
    return .arrow
  }

  private func macCursorPoint(forNormalized norm: CGPoint) -> CGPoint {
    let ptInVideo = videoView.viewPoint(fromNormalized: norm)
    if isVideoRoutedToExternalDisplay {
      if macCursorOverlayView.superview != nil,
         macCursorOverlayView.window === videoView.window || macCursorOverlayView.superview === videoView.superview
      {
        return macCursorOverlayView.convert(ptInVideo, from: videoView)
      }
      let bounds = macCursorOverlayView.bounds
      return CGPoint(
        x: bounds.minX + min(max(norm.x, 0), 1) * bounds.width,
        y: bounds.minY + min(max(norm.y, 0), 1) * bounds.height
      )
    }
    if videoView.superview === videoContainerView && macCursorOverlayView.superview === view {
      return macCursorOverlayView.convert(ptInVideo, from: videoView)
    }
    return viewPoint(fromNormalized: norm)
  }

  private func refreshMacCursorOverlay() {
    guard isViewLoaded else { return }
    if isVideoRoutedToExternalDisplay {
      guard !isScreenLocked, macCursorOverlayView.superview != nil else {
        macCursorOverlayView.hide()
        return
      }
      let norm = trackpadMachine.smoothedCursor
      let videoRectSize = videoView.videoRect().size
      let screenScale = macCursorOverlayView.window?.windowScene?.screen.scale ?? 1.0
      let scale = MacCursorOverlayView.recommendedExternalDisplayCursorScale(
        videoRectSize: videoRectSize,
        screenScale: screenScale
      )
      macCursorOverlayView.setCursorScale(scale)
      let point = macCursorPoint(forNormalized: norm)
      let shape = resolveEffectiveMacCursorShape(at: norm)
      macCursorOverlayView.update(position: point, shape: shape, visible: true)
      return
    }

    macCursorOverlayView.setCursorScale(1.0)
    let blocked = isReconfiguringMaskPresented
      || viewportResizeMaskView.isUserInteractionEnabled
      || isRotationTransitionActive
      || isDrawerPresented
      || isOverlayPresented
      || isScreenLocked
      || isPointerOverHUD
    guard latestHardwareCursorState.isVisible, !blocked else {
      macCursorOverlayView.hide()
      return
    }
    let norm = latestHardwareCursorState.normalizedPoint
    let point = macCursorPoint(forNormalized: norm)
    let shape = resolveEffectiveMacCursorShape(at: norm)
    macCursorOverlayView.update(position: point, shape: shape, visible: true)
  }

  private func activeIndirectContentRectInView() -> CGRect {
    var rect: CGRect
    if !isVideoRoutedToExternalDisplay && videoView.superview === videoContainerView {
      let rawVideoInView = view.convert(videoView.videoRect(), from: videoView)
      rect = rawVideoInView.intersection(videoContainerView.frame)
    } else {
      rect = (videoContainerView.frame.width > 10 && videoContainerView.frame.height > 10)
        ? videoContainerView.frame
        : view.bounds
    }
    guard !rect.isNull else { return .zero }

    if keyboardAvoidance.isKeyboardVisible {
      let aboveKeyboard = CGRect(
        x: view.bounds.minX,
        y: view.bounds.minY,
        width: view.bounds.width,
        height: max(0, keyboardAvoidance.keyboardTopY - view.bounds.minY)
      )
      rect = rect.intersection(aboveKeyboard)
    }
    return rect.isNull ? .zero : rect
  }

  private func normalizedPointForIndirectPointer(fromViewPoint pointInView: CGPoint) -> CGPoint {
    if !isVideoRoutedToExternalDisplay && videoView.superview === videoContainerView {
      let ptInVideo = view.convert(pointInView, to: videoView)
      return videoView.normalizedPoint(from: ptInVideo)
    }
    let rect = (videoContainerView.frame.width > 10 && videoContainerView.frame.height > 10)
      ? videoContainerView.frame
      : view.bounds
    let nx = min(max((pointInView.x - rect.minX) / max(1, rect.width), 0), 1)
    let ny = min(max((pointInView.y - rect.minY) / max(1, rect.height), 0), 1)
    return CGPoint(x: nx, y: ny)
  }

  private func applyModeConfiguration() {
    let isTouchscreen = interactionMode == .touchscreen
    longPressGesture?.isEnabled = true
    twoFingerTapGesture?.isEnabled = !isTouchscreen
    secondaryClickGesture?.isEnabled = false
    threeFingerDragGesture?.isEnabled = !isTouchscreen
    fourFingerGesture?.isEnabled = !isTouchscreen
    touchObserverGesture?.isEnabled = !isTouchscreen
    syncLocalViewportGestureConfiguration()
    trackpadMachine.isNaturalScrolling = isNaturalScrollingEnabled
    trackpadMachine.pointerSensitivity = trackpadSensitivity

    if isTouchscreen || isVideoRoutedToExternalDisplay || isIndirectPointerSuppressingVirtualCursor {
      trackpadPointerView.update(position: .zero, style: .hidden, visible: false)
    } else {
      touchFeedbackHideWorkItem?.cancel()
      touchFeedbackLayer.opacity = 0
      let viewPt = viewPoint(fromNormalized: trackpadMachine.smoothedCursor)
      trackpadPointerView.update(
        position: viewPt,
        style: .trackpadHover,
        visible: shouldShowVirtualTrackpadPointer
      )
    }
  }

  // MARK: - Gesture Handlers

  @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
    guard gesture.state == .ended else { return }
    cancelPinchMomentumAndFinishIfNeeded()
    onCanvasTap?()
    let now = CACurrentMediaTime()
    switch interactionMode {
    case .touchscreen:
      let pointInView = gesture.location(in: view)
      let norm = currentViewportCoordinateMapper().normalizedPoint(fromViewPoint: pointInView)
      #if DEBUG
      debugLastMappedTapNormalized = norm
      #endif
      onUserCanvasTap?(norm)
      autoShowKeyboardIfTapLandsInFocusedTextInput(norm)
      recordRecentCanvasTapAndReevaluateIfNeeded(normalizedPoint: norm, timestamp: now)
      execute(actions: touchscreenMachine.handleTap(at: norm, timestamp: now, contentZoomScale: viewportZoomScale))
    case .trackpad:
      isIndirectPointerSuppressingVirtualCursor = false
      let norm = trackpadMachine.targetCursor
      onUserCanvasTap?(norm)
      autoShowKeyboardIfTapLandsInFocusedTextInput(norm)
      recordRecentCanvasTapAndReevaluateIfNeeded(normalizedPoint: norm, timestamp: now)
      execute(actions: trackpadMachine.handleTap(timestamp: now))
      if isVideoRoutedToExternalDisplay {
        touchFeedbackController?.emitPulse(atWindowPoints: activeFeedbackWindowPoints(from: gesture), style: .click)
        onExternalTrackpadOperationCompleted?()
      }
    }
  }

  /// Raises the keyboard when a tap lands inside the text input the host last reported, without waiting for another
  /// `textInputFocus`.
  ///
  /// The host only announces focus when Accessibility reports the focused element **changed**, see
  /// `FocusWatcher`/`FrontAppFeed.followFocus`. Tapping the field that is still focused on the Mac therefore sends
  /// nothing at all, so a focus-driven auto-show alone can never re-raise the keyboard after the phone put it away
  /// (the `leaveTextInput` round trip covers most inputs, but not the ones that refuse to let go). The tap is inside
  /// the input's own frame, and auto-show is on, so the tap is into the field the user means to type into: raise it.
  func autoShowKeyboardIfTapLandsInFocusedTextInput(_ normalizedPoint: CGPoint) {
    guard isAutoShowKeyboardEnabled,
          !isHardwareKeyboardConnected,
          !inputViewProxy.isFirstResponder,
          let state = latestTextInputState,
          KeyboardViewportAvoidanceCalculator.isValidFrame(state.frame),
          state.frame.contains(normalizedPoint)
    else { return }
    setSoftKeyboardVisible(true)
  }

  private func recordRecentCanvasTapAndReevaluateIfNeeded(normalizedPoint: CGPoint, timestamp: TimeInterval) {
    let wasManual = keyboardAvoidance.isUserManuallyPanned
    keyboardAvoidance.recordCanvasTap(normalizedPoint: normalizedPoint, timestamp: timestamp)
    if keyboardAvoidance.isKeyboardVisible {
      let hasValidAX = KeyboardViewportAvoidanceCalculator.isValidCaret(latestTextInputState?.caret)
        || KeyboardViewportAvoidanceCalculator.isValidFrame(latestTextInputState?.frame)
      if wasManual || !hasValidAX {
        let previousOffset = keyboardAvoidance.currentOffsetY
        _ = recomputeKeyboardAvoidance(now: timestamp)
        if abs(keyboardAvoidance.currentOffsetY - previousOffset) > 0.5 {
          applyVideoTransform(duration: 0.24)
        }
      }
    }
  }

  @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
    guard gesture.state == .ended, interactionMode == .trackpad else { return }
    isIndirectPointerSuppressingVirtualCursor = false
    cancelPinchMomentumAndFinishIfNeeded()
    execute(actions: trackpadMachine.handleTwoFingerTap())
    if isVideoRoutedToExternalDisplay {
      touchFeedbackController?.emitPulse(atWindowPoints: activeFeedbackWindowPoints(from: gesture), style: .click)
      onExternalTrackpadOperationCompleted?()
    }
  }

  @objc private func handleTwoFingerDoubleTap(_ gesture: UITapGestureRecognizer) {
    guard gesture.state == .ended else { return }
    if interactionMode == .trackpad {
      if isLocalViewportZoomEnabled {
        return
      }
      isIndirectPointerSuppressingVirtualCursor = false
      cancelPinchMomentumAndFinishIfNeeded()
      execute(actions: trackpadMachine.handleTwoFingerDoubleTapSmartZoom())
      if isVideoRoutedToExternalDisplay {
        touchFeedbackController?.emitPulse(atWindowPoints: activeFeedbackWindowPoints(from: gesture), style: .click)
        onExternalTrackpadOperationCompleted?()
      }
      return
    }
    onToggleHUD?()
  }

  @objc private func handleSecondaryClick(_ gesture: UITapGestureRecognizer) {
    guard gesture.state == .ended, interactionMode == .trackpad else { return }
    let allowsIndirectOnly = gesture.allowedTouchTypes == [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    guard allowsIndirectOnly else { return }
    execute(actions: trackpadMachine.handleTwoFingerTap())
  }

  @objc private func handleToggleHUD(_ gesture: UITapGestureRecognizer) {
    guard gesture.state == .ended else { return }
    onToggleHUD?()
  }

  @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
    guard let phase = gesturePhase(from: gesture.state) else { return }
    cancelPinchMomentumAndFinishIfNeeded()
    switch interactionMode {
    case .touchscreen:
      let point = gesture.location(in: view)
      let rect = currentViewportCoordinateMapper().activeVideoRect()
      execute(actions: touchscreenMachine.handleLongPress(phase: phase, atViewPoint: point, inVideoRect: rect))

    case .trackpad:
      isIndirectPointerSuppressingVirtualCursor = false
      let now = CACurrentMediaTime()
      let location = gesture.location(in: view)
      let delta: CGPoint
      let velocity: CGPoint
      if phase == .began {
        lastLongPressLocation = location
        lastLongPressTimestamp = now
        delta = .zero
        velocity = .zero
      } else {
        delta = CGPoint(x: location.x - lastLongPressLocation.x, y: location.y - lastLongPressLocation.y)
        let dt = now - lastLongPressTimestamp
        velocity = (dt > 0.001 && dt < 0.2)
          ? CGPoint(x: delta.x / CGFloat(dt), y: delta.y / CGFloat(dt))
          : .zero
        lastLongPressLocation = location
        lastLongPressTimestamp = now
      }
      if phase == .ended || phase == .cancelled {
        lastLongPressLocation = .zero
        lastLongPressTimestamp = 0
      }
      let rectSize = activeTrackpadSurfaceSize()
      let actions = trackpadMachine.handleLongPressDrag(
        phase: phase,
        deltaView: delta,
        velocityView: velocity,
        viewportSize: rectSize,
        displayAspectRatio: activePointerDisplayAspectRatio()
      )
      execute(actions: actions)
      syncSmoothingDisplayLink()
      if phase == .changed {
        followTrackpadCursorForLocalZoomIfNeeded()
      }
      if isVideoRoutedToExternalDisplay {
        if phase == .began {
          touchFeedbackController?.emitPulse(atWindowPoints: activeFeedbackWindowPoints(from: gesture), style: .drag)
        } else if phase == .ended {
          onExternalTrackpadOperationCompleted?()
        }
      }
    }
  }

  @objc private func handleOneFingerPan(_ gesture: UIPanGestureRecognizer) {
    guard let phase = gesturePhase(from: gesture.state) else { return }
    cancelPinchMomentumAndFinishIfNeeded()
    switch interactionMode {
    case .touchscreen:
      if keyboardAvoidance.isKeyboardVisible && keyboardAvoidance.maxAllowedLift > 0.5 {
        handleTouchscreenPanDuringKeyboardAvoidance(gesture, phase: phase)
        return
      }
      let mapper = currentViewportCoordinateMapper()
      let pointInView = gesture.location(in: view)
      let anchor = mapper.normalizedPoint(fromViewPoint: pointInView)
      let baseSize = mapper.baseVideoRect().size
      let translation = gesture.translation(in: videoContainerView)
      let velocity = gesture.velocity(in: videoContainerView)
      execute(
        actions: touchscreenMachine.handleScroll(
          phase: phase,
          anchorNormalized: anchor,
          translation: translation,
          velocity: velocity,
          viewportSize: baseSize
        )
      )

    case .trackpad:
      isIndirectPointerSuppressingVirtualCursor = false
      let translation = gesture.translation(in: view)
      let delta: CGPoint
      if phase == .began {
        lastPanTranslation = translation
        oneFingerPanMovedSignificantly = false
        delta = .zero
      } else {
        delta = CGPoint(x: translation.x - lastPanTranslation.x, y: translation.y - lastPanTranslation.y)
        lastPanTranslation = translation
        if hypot(translation.x, translation.y) >= 12 {
          oneFingerPanMovedSignificantly = true
        }
      }
      if phase == .ended || phase == .cancelled {
        lastPanTranslation = .zero
      }
      let velocity = gesture.velocity(in: view)
      let rectSize = activeTrackpadSurfaceSize()
      let actions = trackpadMachine.handleRelativeMove(
        phase: phase,
        deltaView: delta,
        velocityView: velocity,
        viewportSize: rectSize,
        displayAspectRatio: activePointerDisplayAspectRatio()
      )
      execute(actions: actions)
      syncSmoothingDisplayLink()
      if phase == .changed {
        followTrackpadCursorForLocalZoomIfNeeded()
      }
      if phase == .ended {
        if isVideoRoutedToExternalDisplay && oneFingerPanMovedSignificantly {
          onExternalTrackpadOperationCompleted?()
        }
        oneFingerPanMovedSignificantly = false
      } else if phase == .cancelled {
        oneFingerPanMovedSignificantly = false
      }
    }
  }

  @objc private func handleThreeFingerDrag(_ gesture: UIPanGestureRecognizer) {
    guard interactionMode == .trackpad, let phase = gesturePhase(from: gesture.state) else { return }
    isIndirectPointerSuppressingVirtualCursor = false
    cancelPinchMomentumAndFinishIfNeeded()
    let translation = gesture.translation(in: view)
    let delta: CGPoint
    if phase == .began {
      lastThreeFingerTranslation = translation
      delta = .zero
    } else {
      delta = CGPoint(x: translation.x - lastThreeFingerTranslation.x, y: translation.y - lastThreeFingerTranslation.y)
      lastThreeFingerTranslation = translation
    }
    if phase == .ended || phase == .cancelled {
      lastThreeFingerTranslation = .zero
    }
    let velocity = gesture.velocity(in: view)
    let rectSize = activeTrackpadSurfaceSize()
    let actions = trackpadMachine.handleThreeFingerDrag(
      phase: phase,
      deltaView: delta,
      velocityView: velocity,
      viewportSize: rectSize,
      releaseDelayMs: phase == .ended ? 28 : 0,
      displayAspectRatio: activePointerDisplayAspectRatio()
    )
    execute(actions: actions)
    syncSmoothingDisplayLink()
    if phase == .changed {
      followTrackpadCursorForLocalZoomIfNeeded()
    }
    if isVideoRoutedToExternalDisplay {
      if phase == .began {
        touchFeedbackController?.emitPulse(atWindowPoints: activeFeedbackWindowPoints(from: gesture), style: .drag)
      } else if phase == .ended {
        onExternalTrackpadOperationCompleted?()
      }
    }
  }

  @objc private func handleScrollPan(_ gesture: UIPanGestureRecognizer) {
    guard let phase = gesturePhase(from: gesture.state) else { return }
    cancelPinchMomentumAndFinishIfNeeded()

    switch interactionMode {
    case .touchscreen:
      if isLocalViewportZoomEnabled {
        handleLocalViewportTwoFingerPan(gesture, phase: phase)
        return
      }
      let mapper = currentViewportCoordinateMapper()
      let baseSize = mapper.baseVideoRect().size
      let translation = gesture.translation(in: videoContainerView)
      let velocity = gesture.velocity(in: videoContainerView)
      let pointInView = gesture.location(in: view)
      let anchor = mapper.normalizedPoint(fromViewPoint: pointInView)
      let actions = touchscreenMachine.handleScroll(
        phase: phase,
        anchorNormalized: anchor,
        translation: translation,
        velocity: velocity,
        viewportSize: baseSize
      )
      execute(actions: actions)

    case .trackpad:
      if isLocalViewportPinchActive {
        return
      }
      isIndirectPointerSuppressingVirtualCursor = false
      let surfaceView = isVideoRoutedToExternalDisplay ? view! : videoContainerView
      let translation = gesture.translation(in: surfaceView)
      let velocity = gesture.velocity(in: surfaceView)
      let surfaceSize = activeTrackpadSurfaceSize()

      if isVideoRoutedToExternalDisplay {
        let trailingEdgeX = externalTrackpadMatRightEdgeX()
        switch phase {
        case .began:
          didTriggerRightEdgeInCurrentScroll = false
          scrollPendingRightEdgeResolution = false
          didMoveInCurrentScroll = false
          let touchPoints: [CGPoint] = (0..<min(2, gesture.numberOfTouches)).map { idx in
            gesture.location(ofTouch: idx, in: view)
          }
          let edge = trackpadMachine.handleTwoFingerRightEdgeSwipe(
            phase: .began,
            touchPoints: touchPoints,
            translation: .zero,
            trailingEdgeX: trailingEdgeX
          )
          execute(actions: edge.actions)
          if edge.result == .tracking {
            scrollPendingRightEdgeResolution = true
            return
          }

        case .changed:
          if didTriggerRightEdgeInCurrentScroll {
            return
          }
          if scrollPendingRightEdgeResolution {
            let viewTranslation = gesture.translation(in: view)
            let edge = trackpadMachine.handleTwoFingerRightEdgeSwipe(
              phase: .changed,
              touchPoints: [],
              translation: viewTranslation,
              trailingEdgeX: trailingEdgeX
            )
            switch edge.result {
            case .tracking:
              return
            case .triggeredNotificationCenter:
              scrollPendingRightEdgeResolution = false
              didTriggerRightEdgeInCurrentScroll = true
              execute(actions: edge.actions)
              touchFeedbackController?.emitPulse(
                atWindowPoints: activeFeedbackWindowPoints(from: gesture),
                style: .systemAction
              )
              onExternalTrackpadOperationCompleted?()
              onUnsupportedSystemGestureHint?("通知中心未绑定 Mac 快捷键 · 可在「系统设置 → 键盘快捷键 → 调度中心 → 显示通知中心」开启")
              return
            case .cancelled, .notEdgeGesture:
              scrollPendingRightEdgeResolution = false
              execute(actions: edge.actions)
              execute(
                actions: trackpadMachine.handleScroll(
                  phase: .began,
                  translation: .zero,
                  velocity: .zero,
                  viewportSize: surfaceSize
                )
              )
            }
          }

        case .ended, .cancelled:
          if scrollPendingRightEdgeResolution || didTriggerRightEdgeInCurrentScroll {
            let edge = trackpadMachine.handleTwoFingerRightEdgeSwipe(
              phase: phase,
              touchPoints: [],
              translation: gesture.translation(in: view),
              trailingEdgeX: trailingEdgeX
            )
            execute(actions: edge.actions)
            scrollPendingRightEdgeResolution = false
            didTriggerRightEdgeInCurrentScroll = false
            didMoveInCurrentScroll = false
            return
          }
        }
      }

      if phase == .began {
        didMoveInCurrentScroll = false
      }
      let actions = trackpadMachine.handleScroll(
        phase: phase,
        translation: translation,
        velocity: velocity,
        viewportSize: surfaceSize
      )
      if phase == .changed && !actions.isEmpty {
        didMoveInCurrentScroll = true
      }
      execute(actions: actions)
      if phase == .ended {
        if isVideoRoutedToExternalDisplay && didMoveInCurrentScroll {
          onExternalTrackpadOperationCompleted?()
        }
        didMoveInCurrentScroll = false
      } else if phase == .cancelled {
        didMoveInCurrentScroll = false
      }
    }
  }

  private func handleLocalViewportTwoFingerPan(_ gesture: UIPanGestureRecognizer, phase: GesturePhase) {
    let translation = gesture.translation(in: view)
    let now = CACurrentMediaTime()
    switch phase {
    case .began:
      isLocalViewportPanActive = true
      lastLocalViewportPanTranslation = translation

    case .changed:
      let delta = CGPoint(
        x: translation.x - lastLocalViewportPanTranslation.x,
        y: translation.y - lastLocalViewportPanTranslation.y
      )
      lastLocalViewportPanTranslation = translation
      // While a pinch gesture is actively tracking the two-finger midpoint, pinch owns pan to avoid double-counting.
      guard !isLocalViewportPinchActive, localViewportZoom.isZoomed else { return }
      let mapper = currentViewportCoordinateMapper()
      localViewportZoom.applyPanDelta(
        delta,
        viewportBounds: mapper.viewportBounds,
        baseVideoRect: mapper.baseVideoRect()
      )
      if keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: now)
      }
      applyVideoTransform(duration: 0)

    case .ended, .cancelled:
      isLocalViewportPanActive = false
      lastLocalViewportPanTranslation = .zero
      postPinchSingleTouchSuppressionUntil = max(postPinchSingleTouchSuppressionUntil, now + 0.15)
      if keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: now)
        applyVideoTransform(duration: 0)
      }
    }
  }

  @objc private func handleRotation(_ gesture: UIRotationGestureRecognizer) {
    guard interactionMode == .trackpad,
          !isLocalViewportZoomEnabled,
          let phase = gesturePhase(from: gesture.state)
    else { return }
    isIndirectPointerSuppressingVirtualCursor = false
    cancelPinchMomentumAndFinishIfNeeded()
    let pinchDelta: CGFloat = (pinchGesture.state == .began || pinchGesture.state == .changed)
      ? abs(pinchGesture.scale - 1.0)
      : 0
    let actions = trackpadMachine.handleRotation(
      phase: phase,
      rotationRadians: gesture.rotation,
      pinchScaleDelta: pinchDelta
    )
    execute(actions: actions)
    if isVideoRoutedToExternalDisplay,
       actions.contains(where: { if case .keyCombo = $0 { return true }; return false })
    {
      touchFeedbackController?.emitPulse(
        atWindowPoints: activeFeedbackWindowPoints(from: gesture),
        style: .multiFinger
      )
      onExternalTrackpadOperationCompleted?()
    }
  }

  @objc private func handleFourFinger(_ gesture: TrackpadFourFingerGestureRecognizer) {
    guard interactionMode == .trackpad, let phase = gesturePhase(from: gesture.state) else { return }
    isIndirectPointerSuppressingVirtualCursor = false
    cancelPinchMomentumAndFinishIfNeeded()
    let actions = trackpadMachine.handleFourFingerGesture(
      phase: phase,
      touchPoints: gesture.activeTouchPoints,
      timestamp: CACurrentMediaTime()
    )
    execute(actions: actions)
    if isVideoRoutedToExternalDisplay,
       actions.contains(where: { if case .keyCombo = $0 { return true }; return false })
    {
      touchFeedbackController?.emitPulse(
        atWindowPoints: activeFeedbackWindowPoints(from: gesture),
        style: .systemAction
      )
      onExternalTrackpadOperationCompleted?()
    }
  }

  private func resolvedTwoFingerMidpoint(for gesture: UIPinchGestureRecognizer) -> CGPoint? {
    guard gesture.numberOfTouches >= 2 else { return nil }
    let p0 = gesture.location(ofTouch: 0, in: view)
    let p1 = gesture.location(ofTouch: 1, in: view)
    return CGPoint(x: (p0.x + p1.x) * 0.5, y: (p0.y + p1.y) * 0.5)
  }

  @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
    guard let phase = gesturePhase(from: gesture.state) else { return }
    let now = CACurrentMediaTime()

    if isLocalViewportZoomEnabled {
      handleLocalViewportPinch(gesture, phase: phase, now: now)
      return
    }

    switch phase {
    case .began:
      if interactionMode == .trackpad && trackpadMachine.state == .rotating {
        return
      }
      cancelPinchMomentumAndFinishIfNeeded()
      pinchSettleKeyframeWorkItem?.cancel()
      pinchSettleKeyframeWorkItem = nil
      pinchHasEndedEarlyOnSingleFinger = false
      pinchDidEmitValidSamples = false
      pinchObservedTwoTouches = (gesture.numberOfTouches >= 2)
      lastPinchScaleSample = (gesture.scale.isFinite && gesture.scale > 0.001) ? gesture.scale : 1.0
      lastPinchSampleTime = now
      smoothedPinchRelativeVelocity = 0

      switch interactionMode {
      case .touchscreen:
        let pointInView = resolvedTwoFingerMidpoint(for: gesture) ?? gesture.location(in: view)
        let anchor = currentViewportCoordinateMapper().normalizedPoint(fromViewPoint: pointInView)
        activePinchAnchorNormalized = anchor
        execute(actions: touchscreenMachine.handlePinch(phase: .began, anchorNormalized: anchor, scale: gesture.scale))
      case .trackpad:
        activePinchAnchorNormalized = trackpadMachine.targetCursor
        execute(actions: trackpadMachine.handlePinch(phase: .began, scale: gesture.scale))
      }

    case .changed:
      if interactionMode == .trackpad && trackpadMachine.state == .rotating {
        return
      }
      if pinchHasEndedEarlyOnSingleFinger {
        return
      }
      if gesture.numberOfTouches >= 2 {
        pinchObservedTwoTouches = true
      }
      if pinchObservedTwoTouches && gesture.numberOfTouches < 2 {
        pinchHasEndedEarlyOnSingleFinger = true
        finishActivePinch(cancelled: false)
        return
      }

      let currentScale = gesture.scale
      if currentScale.isFinite && currentScale > 0.001 {
        let dt = now - lastPinchSampleTime
        if dt > 0.002 && dt < 0.20 {
          let instVel = (Double(currentScale / max(0.001, lastPinchScaleSample)) - 1.0) / dt
          smoothedPinchRelativeVelocity = 0.45 * smoothedPinchRelativeVelocity + 0.55 * instVel
        } else if dt >= 0.20 {
          smoothedPinchRelativeVelocity = 0
        }
        lastPinchScaleSample = currentScale
        lastPinchSampleTime = now
      }

      switch interactionMode {
      case .touchscreen:
        if let midView = resolvedTwoFingerMidpoint(for: gesture) {
          let rawAnchor = currentViewportCoordinateMapper().normalizedPoint(fromViewPoint: midView)
          if let prev = activePinchAnchorNormalized {
            if hypot(rawAnchor.x - prev.x, rawAnchor.y - prev.y) >= 0.003 {
              activePinchAnchorNormalized = CGPoint(
                x: prev.x * 0.45 + rawAnchor.x * 0.55,
                y: prev.y * 0.45 + rawAnchor.y * 0.55
              )
            }
          } else {
            activePinchAnchorNormalized = rawAnchor
          }
        }
        let anchor = activePinchAnchorNormalized
          ?? currentViewportCoordinateMapper().normalizedPoint(fromViewPoint: gesture.location(in: view))
        let actions = touchscreenMachine.handlePinch(phase: .changed, anchorNormalized: anchor, scale: currentScale)
        if !actions.isEmpty {
          pinchDidEmitValidSamples = true
        }
        execute(actions: actions)

      case .trackpad:
        let actions = trackpadMachine.handlePinch(phase: .changed, scale: currentScale)
        if !actions.isEmpty {
          pinchDidEmitValidSamples = true
        }
        execute(actions: actions)
      }

    case .ended, .cancelled:
      if pinchHasEndedEarlyOnSingleFinger {
        postPinchSingleTouchSuppressionUntil = max(postPinchSingleTouchSuppressionUntil, now + 0.14)
        pinchHasEndedEarlyOnSingleFinger = false
        pinchObservedTwoTouches = false
        return
      }
      finishActivePinch(cancelled: phase == .cancelled)
    }
  }

  private func finishActivePinch(cancelled: Bool) {
    let now = CACurrentMediaTime()
    postPinchSingleTouchSuppressionUntil = max(postPinchSingleTouchSuppressionUntil, now + 0.16)
    pinchObservedTwoTouches = false

    let frozenAnchor = activePinchAnchorNormalized
      ?? (interactionMode == .trackpad
        ? trackpadMachine.targetCursor
        : currentViewportCoordinateMapper().normalizedPoint(fromViewPoint: view.center))

    let releaseVelocity: Double
    if !cancelled && pinchDidEmitValidSamples && (now - lastPinchSampleTime) <= 0.09 {
      releaseVelocity = min(max(smoothedPinchRelativeVelocity, -2.2), 2.2)
    } else {
      releaseVelocity = 0
    }

    if abs(releaseVelocity) >= 0.35 {
      isPinchMomentumActive = true
      pinchMomentumAnchor = frozenAnchor
      pinchMomentumVelocity = releaseVelocity
      pinchMomentumLastTickTime = now
      pinchMomentumStartedAt = now
      pinchMomentumSource = (interactionMode == .trackpad) ? .trackpad : .touchscreen
      magnifyMomentumDisplayLink.startOnMain()
      return
    }

    switch interactionMode {
    case .touchscreen:
      execute(actions: touchscreenMachine.handlePinch(phase: .ended, anchorNormalized: frozenAnchor, scale: 1.0))
    case .trackpad:
      if trackpadMachine.state == .magnifying {
        execute(actions: trackpadMachine.handlePinch(phase: .ended, scale: 1.0))
      }
    }
    activePinchAnchorNormalized = nil
    let didEmit = pinchDidEmitValidSamples
    pinchDidEmitValidSamples = false
    if !cancelled && didEmit {
      if isVideoRoutedToExternalDisplay && interactionMode == .trackpad {
        onExternalTrackpadOperationCompleted?()
      }
      schedulePostPinchKeyframeRefresh()
    }
  }

  private func handleLocalViewportPinch(
    _ gesture: UIPinchGestureRecognizer,
    phase: GesturePhase,
    now: CFTimeInterval
  ) {
    switch phase {
    case .began:
      cancelPinchMomentumAndFinishIfNeeded()
      pinchSettleKeyframeWorkItem?.cancel()
      pinchSettleKeyframeWorkItem = nil
      pinchHasEndedEarlyOnSingleFinger = false
      pinchObservedTwoTouches = (gesture.numberOfTouches >= 2)
      localPinchLastScale = (gesture.scale.isFinite && gesture.scale > 0.001) ? gesture.scale : 1.0
      localPinchLastMidpoint = resolvedTwoFingerMidpoint(for: gesture) ?? gesture.location(in: view)
      if interactionMode == .touchscreen {
        localPinchActivated = true
        isLocalViewportPinchActive = true
        execute(actions: touchscreenMachine.catchMomentumIfNeeded())
      } else {
        localPinchActivated = false
        isLocalViewportPinchActive = false
      }

    case .changed:
      if pinchHasEndedEarlyOnSingleFinger {
        return
      }
      if gesture.numberOfTouches >= 2 {
        pinchObservedTwoTouches = true
      }
      if pinchObservedTwoTouches && gesture.numberOfTouches < 2 {
        pinchHasEndedEarlyOnSingleFinger = true
        finishLocalViewportPinch(cancelled: false, now: now)
        return
      }
      let currentScale = gesture.scale
      guard currentScale.isFinite, currentScale > 0.001 else { return }
      let currentMidpoint = resolvedTwoFingerMidpoint(for: gesture) ?? gesture.location(in: view)
      let prevMidpoint = localPinchLastMidpoint ?? currentMidpoint

      if !localPinchActivated {
        let threshold: CGFloat = {
          if case .scrolling = trackpadMachine.state {
            return 0.035
          }
          return 0.02
        }()
        guard abs(currentScale - 1.0) >= threshold else {
          localPinchLastMidpoint = currentMidpoint
          return
        }
        localPinchActivated = true
        isLocalViewportPinchActive = true
        execute(actions: trackpadMachine.cancelActiveScrollForLocalZoom())
      }

      let scaleRatio = currentScale / max(0.001, localPinchLastScale)
      localPinchLastScale = currentScale
      localPinchLastMidpoint = currentMidpoint

      let mapper = currentViewportCoordinateMapper()
      localViewportZoom.applyPinchStep(
        scaleRatio: scaleRatio,
        previousMidpoint: prevMidpoint,
        currentMidpoint: currentMidpoint,
        viewportBounds: mapper.viewportBounds,
        baseVideoRect: mapper.baseVideoRect(),
        keyboardOffsetY: keyboardAvoidance.currentOffsetY
      )
      if keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: now)
      }
      applyVideoTransform(duration: 0)
      notifyViewportZoomChangedIfNeeded()

    case .ended, .cancelled:
      if pinchHasEndedEarlyOnSingleFinger {
        postPinchSingleTouchSuppressionUntil = max(postPinchSingleTouchSuppressionUntil, now + 0.15)
        pinchHasEndedEarlyOnSingleFinger = false
        pinchObservedTwoTouches = false
        return
      }
      finishLocalViewportPinch(cancelled: phase == .cancelled, now: now)
    }
  }

  private func finishLocalViewportPinch(cancelled: Bool, now: CFTimeInterval) {
    postPinchSingleTouchSuppressionUntil = max(postPinchSingleTouchSuppressionUntil, now + 0.16)
    pinchObservedTwoTouches = false
    isLocalViewportPinchActive = false
    localPinchActivated = false
    localPinchLastScale = 1.0
    localPinchLastMidpoint = nil

    let didSnapReset = localViewportZoom.settleAfterPinchRelease()
    if didSnapReset {
      if !cancelled {
        HapticFeedback.shared.impact(.light)
      }
      if keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: now)
      }
      applyVideoTransform(duration: 0.22)
    }
    syncLocalViewportGestureConfiguration()
    notifyViewportZoomChangedIfNeeded()
  }

  private func handleIndirectPinch(phase: GesturePhase, anchorNormalized: CGPoint, scale: CGFloat) {
    let now = CACurrentMediaTime()

    if isLocalViewportZoomEnabled {
      switch phase {
      case .began:
        cancelPinchMomentumAndFinishIfNeeded()
        pinchSettleKeyframeWorkItem?.cancel()
        pinchSettleKeyframeWorkItem = nil
        indirectLocalPinchLastScale = (scale.isFinite && scale > 0.001) ? scale : 1.0
        indirectPinchAnchor = anchorNormalized
        indirectPinchActivated = false
      case .changed:
        guard scale.isFinite, scale > 0.001 else { return }
        if !indirectPinchActivated && abs(scale - 1.0) < 0.008 {
          return
        }
        indirectPinchActivated = true
        let ratio = scale / max(0.001, indirectLocalPinchLastScale)
        indirectLocalPinchLastScale = scale
        let mapper = currentViewportCoordinateMapper()
        let anchorView = mapper.viewPoint(fromNormalized: indirectPinchAnchor)
        localViewportZoom.applyPinchStep(
          scaleRatio: ratio,
          previousMidpoint: anchorView,
          currentMidpoint: anchorView,
          viewportBounds: mapper.viewportBounds,
          baseVideoRect: mapper.baseVideoRect(),
          keyboardOffsetY: keyboardAvoidance.currentOffsetY
        )
        if keyboardAvoidance.isKeyboardVisible {
          _ = recomputeKeyboardAvoidance(now: now)
        }
        applyVideoTransform(duration: 0)
        notifyViewportZoomChangedIfNeeded()
      case .ended, .cancelled:
        indirectLocalPinchLastScale = 1.0
        indirectPinchActivated = false
        let didSnap = localViewportZoom.settleAfterPinchRelease()
        if didSnap {
          if phase == .ended {
            HapticFeedback.shared.impact(.light)
          }
          if keyboardAvoidance.isKeyboardVisible {
            _ = recomputeKeyboardAvoidance(now: now)
          }
          applyVideoTransform(duration: 0.22)
        }
        syncLocalViewportGestureConfiguration()
        notifyViewportZoomChangedIfNeeded()
      }
      return
    }

    switch phase {
    case .began:
      if interactionMode == .trackpad && trackpadMachine.state == .rotating {
        return
      }
      cancelPinchMomentumAndFinishIfNeeded()
      pinchSettleKeyframeWorkItem?.cancel()
      pinchSettleKeyframeWorkItem = nil
      indirectPinchLastScale = (scale.isFinite && scale > 0.001) ? scale : 1.0
      indirectPinchLastSampleTime = now
      indirectPinchSmoothedVelocity = 0
      indirectPinchActivated = false
      indirectPinchDidEmitValidSamples = false
      indirectPinchAnchor = anchorNormalized
      emitMagnifyEvent(x: anchorNormalized.x, y: anchorNormalized.y, amount: 0, phase: .began)

    case .changed:
      guard scale.isFinite, scale > 0.001 else { return }
      if !indirectPinchActivated, abs(scale - 1.0) < 0.008 {
        return
      }
      indirectPinchActivated = true

      let dt = now - indirectPinchLastSampleTime
      if dt > 0.002 && dt < 0.20 {
        let instVel = (Double(scale / max(0.001, indirectPinchLastScale)) - 1.0) / dt
        indirectPinchSmoothedVelocity = 0.45 * indirectPinchSmoothedVelocity + 0.55 * instVel
      } else if dt >= 0.20 {
        indirectPinchSmoothedVelocity = 0
      }

      let rawDelta = Double((scale / max(0.001, indirectPinchLastScale)) - 1.0)
      indirectPinchLastScale = scale
      indirectPinchLastSampleTime = now
      let clampedDelta = min(max(rawDelta, -0.5), 0.5)
      guard clampedDelta != 0 else { return }
      indirectPinchDidEmitValidSamples = true
      emitMagnifyEvent(x: indirectPinchAnchor.x, y: indirectPinchAnchor.y, amount: clampedDelta, phase: .changed)

    case .ended, .cancelled:
      let cancelled = (phase == .cancelled)
      let releaseVelocity: Double
      if !cancelled && indirectPinchDidEmitValidSamples && (now - indirectPinchLastSampleTime) <= 0.09 {
        releaseVelocity = min(max(indirectPinchSmoothedVelocity, -2.2), 2.2)
      } else {
        releaseVelocity = 0
      }

      if abs(releaseVelocity) >= 0.35 {
        isPinchMomentumActive = true
        pinchMomentumAnchor = indirectPinchAnchor
        pinchMomentumVelocity = releaseVelocity
        pinchMomentumLastTickTime = now
        pinchMomentumStartedAt = now
        pinchMomentumSource = .indirectPointer
        magnifyMomentumDisplayLink.startOnMain()
        return
      }

      emitMagnifyEvent(x: indirectPinchAnchor.x, y: indirectPinchAnchor.y, amount: 0, phase: .ended)
      let didEmit = indirectPinchDidEmitValidSamples
      indirectPinchDidEmitValidSamples = false
      indirectPinchActivated = false
      indirectPinchLastScale = 1.0
      if !cancelled && didEmit {
        schedulePostPinchKeyframeRefresh()
      }
    }
  }

  private func emitMagnifyEvent(x: Double, y: Double, amount: Double, phase: MagnifyPhase) {
    #if DEBUG
    debugMagnifyEventCount += 1
    #endif
    onMagnifyEvent?(x, y, amount, phase)
  }

  private func handlePinchMomentumTick() {
    guard isPinchMomentumActive else {
      magnifyMomentumDisplayLink.stop()
      return
    }
    let now = CACurrentMediaTime()
    let dt = now - pinchMomentumLastTickTime
    pinchMomentumLastTickTime = now
    guard dt > 0, dt < 0.1 else {
      if (now - pinchMomentumStartedAt) >= 0.18 {
        finishPinchMomentumTail(triggerKeyframe: true)
      }
      return
    }

    let tau = 0.055
    let decay = exp(-dt / tau)
    let avgVelocity = pinchMomentumVelocity * 0.5 * (1.0 + decay)
    pinchMomentumVelocity *= decay
    let step = min(max(avgVelocity * dt, -0.12), 0.12)
    if abs(step) > 0.0001 {
      let anchor: CGPoint = switch pinchMomentumSource {
      case .touchscreen: pinchMomentumAnchor
      case .trackpad: trackpadMachine.targetCursor
      case .indirectPointer: indirectPointerController.lastPointerNormalized
      }
      emitMagnifyEvent(x: anchor.x, y: anchor.y, amount: step, phase: .changed)
    }

    if abs(pinchMomentumVelocity) < 0.04 || (now - pinchMomentumStartedAt) >= 0.18 {
      finishPinchMomentumTail(triggerKeyframe: true)
    }
  }

  private func finishPinchMomentumTail(triggerKeyframe: Bool) {
    magnifyMomentumDisplayLink.stop()
    let wasActive = isPinchMomentumActive
    let anchor = pinchMomentumAnchor
    let source = pinchMomentumSource
    isPinchMomentumActive = false
    pinchMomentumVelocity = 0
    activePinchAnchorNormalized = nil
    pinchObservedTwoTouches = false
    pinchHasEndedEarlyOnSingleFinger = false
    let didEmit: Bool
    if source == .indirectPointer {
      didEmit = indirectPinchDidEmitValidSamples
      indirectPinchDidEmitValidSamples = false
      indirectPinchActivated = false
      indirectPinchLastScale = 1.0
    } else {
      didEmit = pinchDidEmitValidSamples
      pinchDidEmitValidSamples = false
    }
    guard wasActive else { return }

    switch source {
    case .touchscreen:
      if case .pinching = touchscreenMachine.state {
        execute(actions: touchscreenMachine.handlePinch(phase: .ended, anchorNormalized: anchor, scale: 1.0))
      } else {
        emitMagnifyEvent(x: anchor.x, y: anchor.y, amount: 0, phase: .ended)
      }
    case .trackpad:
      if trackpadMachine.state == .magnifying {
        execute(actions: trackpadMachine.handlePinch(phase: .ended, scale: 1.0))
      } else {
        let cursor = trackpadMachine.targetCursor
        emitMagnifyEvent(x: cursor.x, y: cursor.y, amount: 0, phase: .ended)
      }
    case .indirectPointer:
      let cursor = indirectPointerController.lastPointerNormalized
      emitMagnifyEvent(x: cursor.x, y: cursor.y, amount: 0, phase: .ended)
    }

    if triggerKeyframe && didEmit {
      if isVideoRoutedToExternalDisplay && source == .trackpad {
        onExternalTrackpadOperationCompleted?()
      }
      schedulePostPinchKeyframeRefresh()
    }
  }

  private func cancelPinchMomentumAndFinishIfNeeded() {
    if isPinchMomentumActive {
      finishPinchMomentumTail(triggerKeyframe: false)
    }
  }

  private func schedulePostPinchKeyframeRefresh() {
    pinchSettleKeyframeWorkItem?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pinchSettleKeyframeWorkItem = nil
      guard !self.isPinchMomentumActive else { return }
      if case .pinching = self.touchscreenMachine.state { return }
      if self.trackpadMachine.state == .magnifying { return }
      if self.indirectPointerController.isPinching { return }
      let now = CACurrentMediaTime()
      guard now - self.lastPinchKeyframeRequestAt >= 0.85 else { return }
      self.lastPinchKeyframeRequestAt = now
      self.onNeedsKeyframe?()
    }
    pinchSettleKeyframeWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(140), execute: item)
  }

  // MARK: - UIGestureRecognizerDelegate

  public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
    if isReconfiguringMaskPresented || viewportResizeMaskView.isUserInteractionEnabled || isRotationTransitionActive {
      return false
    }
    if event.type == .scroll || event.type == .hover || event.type == .transform {
      return false
    }
    return true
  }

  public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    if gestureRecognizer !== fourFingerGesture,
       gestureRecognizer !== touchObserverGesture,
       (fourFingerGesture.state == .began || fourFingerGesture.state == .changed || touchObserverGesture.activeDirectTouchCount >= 4)
    {
      return false
    }
    if gestureRecognizer === threeFingerDragGesture,
       touchObserverGesture.activeDirectTouchCount > 0
    {
      guard touchObserverGesture.activeDirectTouchCount == 3 else {
        return false
      }
      let translation = threeFingerDragGesture.translation(in: view)
      let elapsedSinceThird = CACurrentMediaTime() - touchObserverGesture.thirdTouchBeganAt
      if elapsedSinceThird < 0.045 && hypot(translation.x, translation.y) < 12.0 {
        return false
      }
    }
    if gestureRecognizer === singleTapGesture || gestureRecognizer === oneFingerPanGesture || gestureRecognizer === longPressGesture {
      if CACurrentMediaTime() < postPinchSingleTouchSuppressionUntil {
        return false
      }
      if pinchGesture.state == .began || pinchGesture.state == .changed || isLocalViewportPinchActive || isLocalViewportPanActive {
        return false
      }
    }
    if gestureRecognizer === twoFingerScrollGesture {
      if interactionMode == .touchscreen {
        return isLocalViewportZoomEnabled && localViewportZoom.isZoomed
      }
      if isLocalViewportPinchActive {
        return false
      }
    }
    if gestureRecognizer === rotationGesture && isLocalViewportZoomEnabled {
      return false
    }
    return true
  }

  public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    if isReconfiguringMaskPresented || viewportResizeMaskView.isUserInteractionEnabled || isRotationTransitionActive {
      return false
    }
    if touch.type == .pencil && !isVideoRoutedToExternalDisplay {
      indirectPointerController.hideHardwareCursor()
      return false
    }
    if touch.type == .indirectPointer {
      return false
    }
    if gestureRecognizer === secondaryClickGesture && touch.type != .indirectPointer {
      return false
    }
    if !isVideoRoutedToExternalDisplay {
      let locationInContainer = touch.location(in: videoContainerView)
      if videoContainerView.bounds.width > 0,
         videoContainerView.bounds.height > 0,
         !videoContainerView.bounds.contains(locationInContainer)
      {
        return false
      }
    }
    if !excludedHUDRects.isEmpty {
      let location = touch.location(in: view)
      if excludedHUDRects.contains(where: { $0.contains(location) }) {
        return false
      }
    }
    if touch.type == .direct || touch.type == .pencil {
      indirectPointerController.hideHardwareCursor()
    }
    return true
  }

  public func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    if gestureRecognizer === singleTapGesture {
      return otherGestureRecognizer === oneFingerPanGesture
        || otherGestureRecognizer === longPressGesture
        || otherGestureRecognizer === fourFingerGesture
    }
    if gestureRecognizer === twoFingerTapGesture {
      return otherGestureRecognizer === twoFingerScrollGesture
        || otherGestureRecognizer === pinchGesture
        || otherGestureRecognizer === rotationGesture
        || otherGestureRecognizer === twoFingerDoubleTapGesture
        || otherGestureRecognizer === fourFingerGesture
    }
    if gestureRecognizer === threeFingerTapGesture {
      return otherGestureRecognizer === threeFingerDragGesture
        || otherGestureRecognizer === fourFingerGesture
    }
    return false
  }

  public func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    if gestureRecognizer === touchObserverGesture || otherGestureRecognizer === touchObserverGesture {
      return true
    }
    let twoFingerSimultaneous: Set<ObjectIdentifier> = [
      ObjectIdentifier(twoFingerScrollGesture),
      ObjectIdentifier(pinchGesture),
      ObjectIdentifier(rotationGesture),
    ]
    if twoFingerSimultaneous.contains(ObjectIdentifier(gestureRecognizer))
      && twoFingerSimultaneous.contains(ObjectIdentifier(otherGestureRecognizer))
    {
      return true
    }
    return false
  }

  // MARK: - Action Execution & Visual Feedback

  private func execute(actions: [GestureAction]) {
    var shouldSyncExternalCursor = false
    for action in actions {
      switch action {
      case .pointer(let x, let y, let buttons):
        if !buttons.isEmpty {
          for entry in delayedReleaseWorkItems {
            entry.work.cancel()
          }
          delayedReleaseWorkItems.removeAll()
        }
        onPointerEvent?(x, y, buttons)
        shouldSyncExternalCursor = true

      case .delayedPointerRelease(let x, let y, let delayMs):
        let workID = UUID()
        let work = DispatchWorkItem { [weak self] in
          guard let self else { return }
          self.delayedReleaseWorkItems.removeAll { $0.id == workID }
          self.onPointerEvent?(x, y, [])
          if self.isVideoRoutedToExternalDisplay {
            self.refreshMacCursorOverlay()
          }
        }
        delayedReleaseWorkItems.append((id: workID, work: work))
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)

      case .scroll(let x, let y, let dx, let dy, let phase):
        onScrollEvent?(x, y, dx, dy, phase)
        shouldSyncExternalCursor = true

      case .magnify(let x, let y, let amount, let phase):
        emitMagnifyEvent(x: x, y: y, amount: amount, phase: phase)
        shouldSyncExternalCursor = true

      case .keyCombo(let modifiers, let keysym):
        onKeyCombo?(modifiers, keysym)

      case .haptic(let style):
        switch style {
        case .light: HapticFeedback.shared.impact(.light)
        case .medium: HapticFeedback.shared.impact(.medium)
        }

      case .cursorVisual(let normalized, let style, let visible):
        renderCursorVisual(normalized: normalized, style: style, visible: visible)
      }
    }
    if shouldSyncExternalCursor && isVideoRoutedToExternalDisplay {
      refreshMacCursorOverlay()
    }
  }

  private func renderCursorVisual(normalized: CGPoint, style: CursorVisualStyle, visible: Bool) {
    if isVideoRoutedToExternalDisplay {
      trackpadPointerView.update(position: .zero, style: .hidden, visible: false)
      showTouchFeedback(at: .zero, style: .hidden, visible: false)
      refreshMacCursorOverlay()
      return
    }
    let ptInView = viewPoint(fromNormalized: normalized)
    switch style {
    case .trackpadHover, .trackpadClick, .trackpadDrag:
      trackpadPointerView.update(
        position: ptInView,
        style: style,
        visible: visible && !isIndirectPointerSuppressingVirtualCursor
      )
    case .touchTap, .touchDrag, .touchLongPress:
      showTouchFeedback(at: ptInView, style: style, visible: visible)
    case .hidden:
      if interactionMode == .trackpad {
        trackpadPointerView.update(position: ptInView, style: .hidden, visible: false)
      } else {
        showTouchFeedback(at: ptInView, style: .hidden, visible: false)
      }
    }
  }

  private func showTouchFeedback(at viewPoint: CGPoint, style: CursorVisualStyle, visible: Bool) {
    touchFeedbackHideWorkItem?.cancel()
    guard visible else {
      fadeOutTouchFeedbackLayer(duration: 0.18)
      return
    }

    let scale: CGFloat = switch style {
    case .touchLongPress: 1.45
    case .touchDrag: 1.15
    default: 1.0
    }
    let fillColor: UIColor = switch style {
    case .touchLongPress: UIColor(red: 59 / 255, green: 134 / 255, blue: 247 / 255, alpha: 0.42)
    default: UIColor.white.withAlphaComponent(0.32)
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    touchFeedbackLayer.removeAnimation(forKey: "touchFeedbackOpacityFade")
    touchFeedbackLayer.position = viewPoint
    touchFeedbackLayer.fillColor = fillColor.cgColor
    touchFeedbackLayer.transform = CATransform3DMakeScale(scale, scale, 1.0)
    touchFeedbackLayer.opacity = 1
    CATransaction.commit()

    if style == .touchTap {
      let work = DispatchWorkItem { [weak self] in
        self?.fadeOutTouchFeedbackLayer(duration: 0.25)
      }
      touchFeedbackHideWorkItem = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }
  }

  private func fadeOutTouchFeedbackLayer(duration: CFTimeInterval) {
    let currentOpacity = touchFeedbackLayer.presentation()?.opacity ?? touchFeedbackLayer.opacity
    guard currentOpacity > 0.001 else {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      touchFeedbackLayer.removeAnimation(forKey: "touchFeedbackOpacityFade")
      touchFeedbackLayer.opacity = 0
      CATransaction.commit()
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    touchFeedbackLayer.opacity = 0
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = currentOpacity
    fade.toValue = Float(0)
    fade.duration = duration
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    touchFeedbackLayer.add(fade, forKey: "touchFeedbackOpacityFade")
    CATransaction.commit()
  }

  private func handleTouchscreenPanDuringKeyboardAvoidance(
    _ gesture: UIPanGestureRecognizer,
    phase: GesturePhase
  ) {
    let translationInView = gesture.translation(in: view)
    let velocityInView = gesture.velocity(in: view)
    let mapper = currentViewportCoordinateMapper()
    let baseSize = mapper.baseVideoRect().size
    let pointInView = gesture.location(in: view)
    let anchor = mapper.normalizedPoint(fromViewPoint: pointInView)

    switch phase {
    case .began:
      lastTouchscreenPanTranslation = translationInView
      isTouchscreenPanUsingRemoteScroll = false
      touchscreenRemoteScrollOriginOffset = .zero

    case .changed:
      let deltaX = translationInView.x - lastTouchscreenPanTranslation.x
      let deltaY = translationInView.y - lastTouchscreenPanTranslation.y
      lastTouchscreenPanTranslation = translationInView

      var remainingY = deltaY
      if abs(deltaY) >= abs(deltaX) * 0.5 || keyboardAvoidance.isUserManuallyPanned {
        let pan = keyboardAvoidance.applyManualPanDelta(deltaY)
        remainingY = pan.remainingY
        if abs(pan.consumedY) > 0.01 {
          applyVideoTransform(duration: 0)
        }
      }

      if abs(remainingY) > 0.01 || abs(deltaX) > 0.01 {
        if !isTouchscreenPanUsingRemoteScroll {
          isTouchscreenPanUsingRemoteScroll = true
          touchscreenRemoteScrollOriginOffset = CGPoint(
            x: translationInView.x - deltaX,
            y: translationInView.y - remainingY
          )
          execute(
            actions: touchscreenMachine.handleScroll(
              phase: .began,
              anchorNormalized: anchor,
              translation: .zero,
              velocity: .zero,
              viewportSize: baseSize
            )
          )
        }
        let remoteTranslation = CGPoint(
          x: translationInView.x - touchscreenRemoteScrollOriginOffset.x,
          y: translationInView.y - touchscreenRemoteScrollOriginOffset.y
        )
        execute(
          actions: touchscreenMachine.handleScroll(
            phase: .changed,
            anchorNormalized: anchor,
            translation: remoteTranslation,
            velocity: velocityInView,
            viewportSize: baseSize
          )
        )
      }

    case .ended, .cancelled:
      if isTouchscreenPanUsingRemoteScroll {
        let remoteTranslation = CGPoint(
          x: translationInView.x - touchscreenRemoteScrollOriginOffset.x,
          y: translationInView.y - touchscreenRemoteScrollOriginOffset.y
        )
        execute(
          actions: touchscreenMachine.handleScroll(
            phase: phase,
            anchorNormalized: anchor,
            translation: remoteTranslation,
            velocity: velocityInView,
            viewportSize: baseSize
          )
        )
      }
      lastTouchscreenPanTranslation = .zero
      isTouchscreenPanUsingRemoteScroll = false
      touchscreenRemoteScrollOriginOffset = .zero
    }
  }

  private func handlePointerSmoothingTick() {
    guard interactionMode == .trackpad else {
      pointerDisplayLink.stop()
      return
    }
    let result = trackpadMachine.advanceSmoothingStep()
    execute(actions: result.actions)
    if !result.needsMoreSteps {
      pointerDisplayLink.stop()
    }
  }

  private func syncSmoothingDisplayLink() {
    if trackpadMachine.needsSmoothingUpdate {
      pointerDisplayLink.startOnMain()
    } else {
      pointerDisplayLink.stop()
    }
  }

  private func activeTrackpadSurfaceSize() -> CGSize {
    if isVideoRoutedToExternalDisplay {
      let matSize = (view.bounds.width > 10 && view.bounds.height > 10)
        ? view.bounds.size
        : videoContainerView.bounds.size
      return ExternalDisplayResolutionPolicy.isotropicTrackpadSurfaceSize(
        matSize: matSize,
        externalDisplaySize: externalDisplayPixelSize ?? videoView.expectedHostDisplaySize
      )
    }
    return currentViewportCoordinateMapper().baseVideoRect().size
  }

  private func activePointerDisplayAspectRatio() -> Double {
    if isVideoRoutedToExternalDisplay,
       let ext = externalDisplayPixelSize,
       ext.width > 0,
       ext.height > 0
    {
      return Double(ext.width) / Double(ext.height)
    }
    let dims = videoView.videoDimensions
    if dims.width > 1, dims.height > 1 {
      return Double(dims.width) / Double(dims.height)
    }
    if let expected = videoView.expectedHostDisplaySize, expected.width > 0, expected.height > 0 {
      return Double(expected.width) / Double(expected.height)
    }
    let videoRect = videoView.videoRect().size
    if videoRect.width > 1, videoRect.height > 1 {
      return Double(videoRect.width) / Double(videoRect.height)
    }
    if view.bounds.width > 1, view.bounds.height > 1 {
      return Double(view.bounds.width) / Double(view.bounds.height)
    }
    return 16.0 / 9.0
  }

  private func viewPoint(fromNormalized norm: CGPoint) -> CGPoint {
    if isVideoRoutedToExternalDisplay || videoView.superview !== videoContainerView {
      let rect = videoContainerView.frame
      return CGPoint(
        x: rect.minX + min(max(norm.x, 0), 1) * rect.width,
        y: rect.minY + min(max(norm.y, 0), 1) * rect.height
      )
    }
    let ptInVideo = videoView.viewPoint(fromNormalized: norm)
    return view.convert(ptInVideo, from: videoView)
  }

  private func gesturePhase(from state: UIGestureRecognizer.State) -> GesturePhase? {
    switch state {
    case .began: .began
    case .changed: .changed
    case .ended: .ended
    case .cancelled, .failed: .cancelled
    case .possible: nil
    @unknown default: nil
    }
  }

  private func activeFeedbackWindowPoints(from gesture: UIGestureRecognizer) -> [CGPoint] {
    let hostWindow = view.window
    let count = gesture.numberOfTouches
    if count > 0 {
      var points: [CGPoint] = []
      points.reserveCapacity(count)
      for idx in 0..<count {
        let pt = gesture.location(ofTouch: idx, in: hostWindow)
        if pt.x.isFinite && pt.y.isFinite {
          points.append(pt)
        }
      }
      if !points.isEmpty {
        return points
      }
    }
    if !touchObserverGesture.activeWindowTouchPoints.isEmpty {
      return touchObserverGesture.activeWindowTouchPoints
    }
    let fallback = gesture.location(in: hostWindow)
    return (fallback.x.isFinite && fallback.y.isFinite) ? [fallback] : []
  }

  private func currentTouchFeedbackStyle() -> TrackpadTouchFeedbackStyle {
    switch trackpadMachine.state {
    case .longPressDragging, .threeFingerDragging:
      .drag
    case .fourFingerGesture, .rightEdgeSwipe:
      .systemAction
    case .scrolling, .magnifying, .rotating:
      .multiFinger
    case .idle, .movingPointer, .scrollMomentum:
      .move
    }
  }

  private func externalTrackpadMatRightEdgeX() -> CGFloat {
    let bounds = view.bounds
    let isLandscape = bounds.width > bounds.height
    let trailingInset: CGFloat = if isLandscape {
      SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: view.safeAreaInsets.right) + 8
    } else {
      16
    }
    return max(0, bounds.maxX - trailingInset)
  }

  // MARK: - Testing & UI-Hook Support

  internal func invokeHUDToggleForTesting() {
    onToggleHUD?()
  }

  internal var registeredGestureRecognizersForTesting: [UIGestureRecognizer] {
    view.gestureRecognizers ?? []
  }

  internal var isTrackpadPointerVisibleForTesting: Bool {
    trackpadPointerView.layer.opacity > 0.01
  }

  internal var trackpadCursorNormalizedForTesting: CGPoint {
    trackpadMachine.smoothedCursor
  }

  internal var touchscreenStateForTesting: TouchscreenGestureStateMachine.State {
    touchscreenMachine.state
  }

  internal var trackpadStateForTesting: TrackpadGestureStateMachine.State {
    trackpadMachine.state
  }

  internal var singleTapRecognizerForTesting: UITapGestureRecognizer {
    singleTapGesture
  }

  internal var oneFingerPanRecognizerForTesting: UIPanGestureRecognizer {
    oneFingerPanGesture
  }

  internal var longPressRecognizerForTesting: UILongPressGestureRecognizer {
    longPressGesture
  }

  internal var twoFingerScrollRecognizerForTesting: UIPanGestureRecognizer {
    twoFingerScrollGesture
  }

  internal var pinchRecognizerForTesting: UIPinchGestureRecognizer {
    pinchGesture
  }

  internal var twoFingerDoubleTapRecognizerForTesting: ShortWindowTwoFingerDoubleTapRecognizer {
    twoFingerDoubleTapGesture
  }

  internal var threeFingerDragRecognizerForTesting: UIPanGestureRecognizer {
    threeFingerDragGesture
  }

  internal var twoFingerTapRecognizerForTesting: UITapGestureRecognizer {
    twoFingerTapGesture
  }

  internal var secondaryClickRecognizerForTesting: UITapGestureRecognizer {
    secondaryClickGesture
  }

  internal func simulateSingleTapHandlerForTesting(
    atViewPoint viewPoint: CGPoint,
    timestamp: TimeInterval = CACurrentMediaTime()
  ) {
    guard !isReconfiguringMaskPresented && !viewportResizeMaskView.isUserInteractionEnabled else {
      return
    }
    onCanvasTap?()
    switch interactionMode {
    case .touchscreen:
      let norm = currentViewportCoordinateMapper().normalizedPoint(fromViewPoint: viewPoint)
      #if DEBUG
      debugLastMappedTapNormalized = norm
      #endif
      recordRecentCanvasTapAndReevaluateIfNeeded(normalizedPoint: norm, timestamp: timestamp)
      execute(actions: touchscreenMachine.handleTap(at: norm, timestamp: timestamp, contentZoomScale: viewportZoomScale))
    case .trackpad:
      recordRecentCanvasTapAndReevaluateIfNeeded(normalizedPoint: trackpadMachine.targetCursor, timestamp: timestamp)
      execute(actions: trackpadMachine.handleTap(timestamp: timestamp))
    }
  }

  internal func performTouchTapForTesting(normalized: CGPoint, timestamp: TimeInterval = CACurrentMediaTime()) {
    recordRecentCanvasTapAndReevaluateIfNeeded(normalizedPoint: normalized, timestamp: timestamp)
    execute(actions: touchscreenMachine.handleTap(at: normalized, timestamp: timestamp))
  }

  #if DEBUG
  internal var debugInputAccessoryBar: InputAccessoryBar? {
    inputViewProxy.inputAccessoryView as? InputAccessoryBar
  }
  #endif

  internal func handleKeyboardFrameChangeForTesting(
    endFrameInView: CGRect,
    isHiding: Bool = false,
    duration: TimeInterval = 0,
    curveRaw: Int = UIView.AnimationCurve.easeInOut.rawValue,
    now: TimeInterval = CACurrentMediaTime()
  ) {
    applyKeyboardFrameUpdate(
      endFrameInView: endFrameInView,
      isHiding: isHiding,
      duration: duration,
      curveRaw: curveRaw,
      now: now,
      allowZeroDurationFallback: false
    )
  }

  @discardableResult
  internal func applyManualKeyboardPanForTesting(deltaY: CGFloat) -> (consumedY: CGFloat, remainingY: CGFloat) {
    let result = keyboardAvoidance.applyManualPanDelta(deltaY)
    if abs(result.consumedY) > 0.01 {
      applyVideoTransform(duration: 0)
    }
    return result
  }

  internal func simulateLocalTypingForTesting() {
    handleLocalTypingResumed()
  }

  internal func simulateLongPressRightClickAtViewPointForTesting(_ viewPoint: CGPoint) {
    let rect = currentViewportCoordinateMapper().activeVideoRect()
    execute(actions: touchscreenMachine.handleLongPress(phase: .began, atViewPoint: viewPoint, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleLongPress(phase: .ended, atViewPoint: viewPoint, inVideoRect: rect))
  }

  internal func simulateDragAtViewPointsForTesting(from startViewPoint: CGPoint, to endViewPoint: CGPoint) {
    let rect = currentViewportCoordinateMapper().activeVideoRect()
    execute(actions: touchscreenMachine.handleDrag(phase: .began, atViewPoint: startViewPoint, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleDrag(phase: .changed, atViewPoint: endViewPoint, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleDrag(phase: .ended, atViewPoint: endViewPoint, inVideoRect: rect))
  }

  internal func simulateLongPressDragAtViewPointsForTesting(from startViewPoint: CGPoint, to endViewPoint: CGPoint) {
    let rect = currentViewportCoordinateMapper().activeVideoRect()
    execute(actions: touchscreenMachine.handleLongPress(phase: .began, atViewPoint: startViewPoint, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleLongPress(phase: .changed, atViewPoint: endViewPoint, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleLongPress(phase: .ended, atViewPoint: endViewPoint, inVideoRect: rect))
  }

  #if DEBUG
  internal func resetDebugZoomCountersForTesting() {
    debugMagnifyEventCount = 0
    debugLastMappedTapNormalized = nil
  }
  #endif

  internal func performLocalViewportPinchForTesting(
    scaleRatio: CGFloat,
    fromMidpoint: CGPoint,
    toMidpoint: CGPoint,
    release: Bool = true
  ) {
    guard isLocalViewportZoomEnabled else { return }
    let mapper = currentViewportCoordinateMapper()
    localViewportZoom.applyPinchStep(
      scaleRatio: scaleRatio,
      previousMidpoint: fromMidpoint,
      currentMidpoint: toMidpoint,
      viewportBounds: mapper.viewportBounds,
      baseVideoRect: mapper.baseVideoRect(),
      keyboardOffsetY: keyboardAvoidance.currentOffsetY
    )
    if release {
      let didSnap = localViewportZoom.settleAfterPinchRelease()
      if keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: CACurrentMediaTime())
      }
      applyVideoTransform(duration: didSnap ? 0.22 : 0)
    } else {
      if keyboardAvoidance.isKeyboardVisible {
        _ = recomputeKeyboardAvoidance(now: CACurrentMediaTime())
      }
      applyVideoTransform(duration: 0)
    }
    syncLocalViewportGestureConfiguration()
    notifyViewportZoomChangedIfNeeded()
  }

  internal func performLocalViewportPanForTesting(delta: CGPoint) {
    guard isLocalViewportZoomEnabled, localViewportZoom.isZoomed else { return }
    let mapper = currentViewportCoordinateMapper()
    localViewportZoom.applyPanDelta(
      delta,
      viewportBounds: mapper.viewportBounds,
      baseVideoRect: mapper.baseVideoRect()
    )
    if keyboardAvoidance.isKeyboardVisible {
      _ = recomputeKeyboardAvoidance(now: CACurrentMediaTime())
    }
    applyVideoTransform(duration: 0)
  }

  internal func performTouchPinchRoutingForTesting(scale: CGFloat, anchorNormalized: CGPoint) {
    let mapper = currentViewportCoordinateMapper()
    if isLocalViewportZoomEnabled {
      let anchorView = mapper.viewPoint(fromNormalized: anchorNormalized)
      performLocalViewportPinchForTesting(scaleRatio: scale, fromMidpoint: anchorView, toMidpoint: anchorView, release: true)
    } else {
      performTouchPinchForTesting(scale: scale, anchor: anchorNormalized, steps: 1)
    }
  }

  internal func performTouchDoubleTapForTesting(normalized: CGPoint) {
    execute(actions: touchscreenMachine.handleExplicitDoubleTap(at: normalized))
  }

  internal func performTouchLongPressForTesting(phase: GesturePhase = .began, normalized: CGPoint) {
    execute(actions: touchscreenMachine.handleLongPress(phase: phase, at: normalized))
  }

  internal func performTouchLongPressRightClickForTesting(normalized: CGPoint) {
    execute(actions: touchscreenMachine.handleLongPress(phase: .began, at: normalized))
    execute(actions: touchscreenMachine.handleLongPress(phase: .ended, at: normalized))
  }

  internal func performTouchLongPressDragForTesting(from start: CGPoint, to end: CGPoint) {
    let rect = videoView.videoRect()
    let startPt = CGPoint(x: rect.minX + start.x * rect.width, y: rect.minY + start.y * rect.height)
    let endPt = CGPoint(x: rect.minX + end.x * rect.width, y: rect.minY + end.y * rect.height)
    execute(actions: touchscreenMachine.handleLongPress(phase: .began, atViewPoint: startPt, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleLongPress(phase: .changed, atViewPoint: endPt, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleLongPress(phase: .ended, atViewPoint: endPt, inVideoRect: rect))
  }

  internal func performTouchScrollForTesting(anchor: CGPoint, deltaY: CGFloat, velocityY: CGFloat = -600) {
    let rect = videoView.videoRect()
    execute(actions: touchscreenMachine.handleScroll(phase: .began, anchorNormalized: anchor, translation: .zero, velocity: .zero, viewportSize: rect.size))
    execute(actions: touchscreenMachine.handleScroll(phase: .changed, anchorNormalized: anchor, translation: CGPoint(x: 0, y: deltaY * 0.5), velocity: CGPoint(x: 0, y: velocityY), viewportSize: rect.size))
    execute(actions: touchscreenMachine.handleScroll(phase: .changed, anchorNormalized: anchor, translation: CGPoint(x: 0, y: deltaY), velocity: CGPoint(x: 0, y: velocityY), viewportSize: rect.size))
    execute(actions: touchscreenMachine.handleScroll(phase: .ended, anchorNormalized: anchor, translation: CGPoint(x: 0, y: deltaY), velocity: CGPoint(x: 0, y: velocityY), viewportSize: rect.size))
  }

  internal func performTouchDragForTesting(from start: CGPoint, to end: CGPoint) {
    let rect = videoView.videoRect()
    let startPt = CGPoint(x: rect.minX + start.x * rect.width, y: rect.minY + start.y * rect.height)
    let endPt = CGPoint(x: rect.minX + end.x * rect.width, y: rect.minY + end.y * rect.height)
    execute(actions: touchscreenMachine.handleDrag(phase: .began, atViewPoint: startPt, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleDrag(phase: .changed, atViewPoint: endPt, inVideoRect: rect))
    execute(actions: touchscreenMachine.handleDrag(phase: .ended, atViewPoint: endPt, inVideoRect: rect))
  }

  internal func performTouchPinchForTesting(scale: CGFloat, anchor: CGPoint, steps: Int = 1) {
    let mapper = currentViewportCoordinateMapper()
    let anchorInView = mapper.viewPoint(fromNormalized: anchor)
    let resolvedAnchor = mapper.normalizedPoint(fromViewPoint: anchorInView)
    if steps <= 1 {
      execute(actions: touchscreenMachine.handlePinch(phase: .began, anchorNormalized: resolvedAnchor, scale: 1.0))
      execute(actions: touchscreenMachine.handlePinch(phase: .changed, anchorNormalized: resolvedAnchor, scale: scale))
      execute(actions: touchscreenMachine.handlePinch(phase: .ended, anchorNormalized: resolvedAnchor, scale: scale))
      return
    }
    execute(actions: touchscreenMachine.handlePinch(phase: .began, anchorNormalized: resolvedAnchor, scale: 1.0))
    Task { @MainActor [weak self] in
      for idx in 1...steps {
        guard let self else { return }
        let progress = CGFloat(idx) / CGFloat(steps)
        let currentScale = 1.0 + (scale - 1.0) * progress
        let currentAnchor = self.currentViewportCoordinateMapper().normalizedPoint(fromViewPoint: anchorInView)
        self.execute(actions: self.touchscreenMachine.handlePinch(phase: .changed, anchorNormalized: currentAnchor, scale: currentScale))
        try? await Task.sleep(for: .milliseconds(20))
      }
      guard let self else { return }
      let finalAnchor = self.currentViewportCoordinateMapper().normalizedPoint(fromViewPoint: anchorInView)
      self.execute(actions: self.touchscreenMachine.handlePinch(phase: .ended, anchorNormalized: finalAnchor, scale: scale))
    }
  }

  internal func performTrackpadMoveForTesting(deltaView: CGPoint, velocityView: CGPoint = .zero) {
    let surfaceSize = activeTrackpadSurfaceSize()
    let aspect = activePointerDisplayAspectRatio()
    execute(actions: trackpadMachine.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: surfaceSize, displayAspectRatio: aspect))
    execute(actions: trackpadMachine.handleRelativeMove(phase: .changed, deltaView: deltaView, velocityView: velocityView, viewportSize: surfaceSize, displayAspectRatio: aspect))
    followTrackpadCursorForLocalZoomIfNeeded()
    execute(actions: trackpadMachine.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: surfaceSize, displayAspectRatio: aspect))
    while trackpadMachine.needsSmoothingUpdate {
      let step = trackpadMachine.advanceSmoothingStep()
      execute(actions: step.actions)
      if !step.needsMoreSteps { break }
    }
  }

  internal func performTrackpadLongPressDragForTesting(deltaView: CGPoint, velocityView: CGPoint = .zero) {
    let surfaceSize = activeTrackpadSurfaceSize()
    let aspect = activePointerDisplayAspectRatio()
    execute(actions: trackpadMachine.handleLongPressDrag(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: surfaceSize, displayAspectRatio: aspect))
    execute(actions: trackpadMachine.handleLongPressDrag(phase: .changed, deltaView: deltaView, velocityView: velocityView, viewportSize: surfaceSize, displayAspectRatio: aspect))
    while trackpadMachine.needsSmoothingUpdate {
      let step = trackpadMachine.advanceSmoothingStep()
      execute(actions: step.actions)
      if !step.needsMoreSteps { break }
    }
    execute(actions: trackpadMachine.handleLongPressDrag(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: surfaceSize, displayAspectRatio: aspect))
  }

  internal func performTrackpadScrollForTesting(deltaY: CGFloat, velocityY: CGFloat = -600, steps: Int = 1) {
    let rect = videoView.videoRect()
    if steps <= 1 {
      execute(actions: trackpadMachine.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: rect.size))
      execute(actions: trackpadMachine.handleScroll(phase: .changed, translation: CGPoint(x: 0, y: deltaY), velocity: CGPoint(x: 0, y: velocityY), viewportSize: rect.size))
      execute(actions: trackpadMachine.handleScroll(phase: .ended, translation: CGPoint(x: 0, y: deltaY), velocity: CGPoint(x: 0, y: velocityY), viewportSize: rect.size))
      return
    }
    execute(actions: trackpadMachine.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: rect.size))
    Task { @MainActor [weak self] in
      for idx in 1...steps {
        guard let self else { return }
        let currentRect = self.videoView.videoRect()
        let progress = CGFloat(idx) / CGFloat(steps)
        let currentY = deltaY * progress
        self.execute(actions: self.trackpadMachine.handleScroll(
          phase: .changed,
          translation: CGPoint(x: 0, y: currentY),
          velocity: CGPoint(x: 0, y: velocityY),
          viewportSize: currentRect.size
        ))
        try? await Task.sleep(for: .milliseconds(20))
      }
      guard let self else { return }
      let finalRect = self.videoView.videoRect()
      self.execute(actions: self.trackpadMachine.handleScroll(
        phase: .ended,
        translation: CGPoint(x: 0, y: deltaY),
        velocity: CGPoint(x: 0, y: velocityY),
        viewportSize: finalRect.size
      ))
    }
  }

  internal func performTrackpadMagnifyForTesting(scale: CGFloat, steps: Int = 1) {
    if steps <= 1 {
      execute(actions: trackpadMachine.handlePinch(phase: .began, scale: 1.0))
      execute(actions: trackpadMachine.handlePinch(phase: .changed, scale: scale))
      execute(actions: trackpadMachine.handlePinch(phase: .ended, scale: scale))
      return
    }
    execute(actions: trackpadMachine.handlePinch(phase: .began, scale: 1.0))
    Task { @MainActor [weak self] in
      for idx in 1...steps {
        guard let self else { return }
        let progress = CGFloat(idx) / CGFloat(steps)
        let currentScale = 1.0 + (scale - 1.0) * progress
        self.execute(actions: self.trackpadMachine.handlePinch(phase: .changed, scale: currentScale))
        try? await Task.sleep(for: .milliseconds(20))
      }
      guard let self else { return }
      self.execute(actions: self.trackpadMachine.handlePinch(phase: .ended, scale: scale))
    }
  }

  internal func performTrackpadGlideForTesting(to targetNormalized: CGPoint, steps: Int = 14) {
    let surfaceSize = activeTrackpadSurfaceSize()
    let aspect = activePointerDisplayAspectRatio()
    let refSize = TrackpadGestureStateMachine.referenceDesktopSize(forAspectRatio: aspect)
    let start = trackpadMachine.targetCursor
    let mult = trackpadMachine.effectiveMultiplier(forSpeed: 280)
    let totalDx = CGFloat((targetNormalized.x - start.x) / mult) * refSize.width
    let totalDy = CGFloat((targetNormalized.y - start.y) / mult) * refSize.height
    let stepDx = totalDx / CGFloat(max(1, steps))
    let stepDy = totalDy / CGFloat(max(1, steps))

    execute(actions: trackpadMachine.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: surfaceSize, displayAspectRatio: aspect))
    Task { @MainActor [weak self] in
      for _ in 0..<steps {
        guard let self else { return }
        let currentSurface = self.activeTrackpadSurfaceSize()
        let currentAspect = self.activePointerDisplayAspectRatio()
        let actions = self.trackpadMachine.handleRelativeMove(
          phase: .changed,
          deltaView: CGPoint(x: stepDx, y: stepDy),
          velocityView: CGPoint(x: 280, y: 0),
          viewportSize: currentSurface,
          displayAspectRatio: currentAspect
        )
        self.execute(actions: actions)
        self.followTrackpadCursorForLocalZoomIfNeeded()
        try? await Task.sleep(for: .milliseconds(16))
      }
      guard let self else { return }
      let endActions = self.trackpadMachine.handleRelativeMove(
        phase: .ended,
        deltaView: .zero,
        velocityView: .zero,
        viewportSize: self.activeTrackpadSurfaceSize(),
        displayAspectRatio: self.activePointerDisplayAspectRatio()
      )
      self.execute(actions: endActions)
      self.syncSmoothingDisplayLink()
    }
  }

  internal func performTrackpadClickForTesting() {
    execute(actions: trackpadMachine.handleTap(timestamp: CACurrentMediaTime()))
  }

  internal func performTrackpadDoubleClickForTesting() {
    execute(actions: trackpadMachine.handleDoubleClick())
  }

  internal func performTrackpadRightClickForTesting() {
    execute(actions: trackpadMachine.handleTwoFingerTap())
  }

  internal func performTrackpadThreeFingerDragForTesting(deltaView: CGPoint, velocityView: CGPoint = .zero) {
    let surfaceSize = activeTrackpadSurfaceSize()
    let aspect = activePointerDisplayAspectRatio()
    execute(actions: trackpadMachine.handleThreeFingerDrag(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: surfaceSize, displayAspectRatio: aspect))
    execute(actions: trackpadMachine.handleThreeFingerDrag(phase: .changed, deltaView: deltaView, velocityView: velocityView, viewportSize: surfaceSize, displayAspectRatio: aspect))
    execute(actions: trackpadMachine.handleThreeFingerDrag(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: surfaceSize, displayAspectRatio: aspect))
  }

  internal var macCursorOverlayViewForTesting: MacCursorOverlayView {
    macCursorOverlayView
  }

  internal var rotationRecognizerForTesting: UIRotationGestureRecognizer {
    rotationGesture
  }

  internal var fourFingerRecognizerForTesting: TrackpadFourFingerGestureRecognizer {
    fourFingerGesture
  }

  internal var touchObserverRecognizerForTesting: TrackpadTouchObservationRecognizer {
    touchObserverGesture
  }

  internal func performTrackpadHoverForTesting(phase: GesturePhase, viewPoint: CGPoint) {
    let videoRectInView = view.convert(videoView.videoRect(), from: videoView)
    let actions = trackpadMachine.handleHover(
      phase: phase,
      viewPoint: viewPoint,
      inVideoRect: videoRectInView,
      excludedViewRects: excludedHUDRects
    )
    execute(actions: actions)
  }

  internal func performTrackpadTwoFingerDoubleTapForTesting() {
    execute(actions: trackpadMachine.handleTwoFingerDoubleTapSmartZoom())
    if isVideoRoutedToExternalDisplay {
      onExternalTrackpadOperationCompleted?()
    }
  }

  internal func performTrackpadRotationForTesting(radians: CGFloat, pinchScaleDelta: CGFloat = 0) {
    let beganActions = trackpadMachine.handleRotation(phase: .began, rotationRadians: 0, pinchScaleDelta: pinchScaleDelta)
    let changedActions = trackpadMachine.handleRotation(phase: .changed, rotationRadians: radians, pinchScaleDelta: pinchScaleDelta)
    let endedActions = trackpadMachine.handleRotation(phase: .ended, rotationRadians: radians, pinchScaleDelta: pinchScaleDelta)
    let combined = beganActions + changedActions + endedActions
    execute(actions: combined)
    if isVideoRoutedToExternalDisplay,
       combined.contains(where: { if case .keyCombo = $0 { return true }; return false })
    {
      onExternalTrackpadOperationCompleted?()
    }
  }

  internal func performTrackpadFourFingerForTesting(
    startPoints: [CGPoint],
    endPoints: [CGPoint],
    timestamp: TimeInterval
  ) {
    let beganActions = trackpadMachine.handleFourFingerGesture(phase: .began, touchPoints: startPoints, timestamp: timestamp)
    let changedActions = trackpadMachine.handleFourFingerGesture(phase: .changed, touchPoints: endPoints, timestamp: timestamp)
    let endedActions = trackpadMachine.handleFourFingerGesture(phase: .ended, touchPoints: endPoints, timestamp: timestamp)
    let combined = beganActions + changedActions + endedActions
    execute(actions: combined)
    if isVideoRoutedToExternalDisplay,
       combined.contains(where: { if case .keyCombo = $0 { return true }; return false })
    {
      onExternalTrackpadOperationCompleted?()
    }
  }

  @discardableResult
  internal func performTrackpadRightEdgeSwipeForTesting(
    startPoints: [CGPoint],
    translation: CGPoint,
    trailingEdgeX: CGFloat
  ) -> TrackpadGestureStateMachine.RightEdgeSwipeResult {
    let began = trackpadMachine.handleTwoFingerRightEdgeSwipe(
      phase: .began,
      touchPoints: startPoints,
      translation: .zero,
      trailingEdgeX: trailingEdgeX
    )
    execute(actions: began.actions)
    let changed = trackpadMachine.handleTwoFingerRightEdgeSwipe(
      phase: .changed,
      touchPoints: startPoints,
      translation: translation,
      trailingEdgeX: trailingEdgeX
    )
    execute(actions: changed.actions)
    if changed.result == .triggeredNotificationCenter {
      if isVideoRoutedToExternalDisplay {
        onExternalTrackpadOperationCompleted?()
      }
      onUnsupportedSystemGestureHint?("通知中心未绑定 Mac 快捷键 · 可在「系统设置 → 键盘快捷键 → 调度中心 → 显示通知中心」开启")
    }
    let ended = trackpadMachine.handleTwoFingerRightEdgeSwipe(
      phase: .ended,
      touchPoints: startPoints,
      translation: translation,
      trailingEdgeX: trailingEdgeX
    )
    execute(actions: ended.actions)
    return changed.result
  }

  internal func simulateIndirectPointerMoveForTesting(normalized: CGPoint) {
    indirectPointerController.onCursorNormalizedMoved?(normalized)
    onPointerEvent?(Double(normalized.x), Double(normalized.y), [])
  }
}

public struct SessionCanvasRepresentable: UIViewControllerRepresentable {
  public let session: PinnaceSessionClient
  @Binding public var isKeyboardVisible: Bool
  @Binding public var videoDimensions: CGSize
  public var interactionMode: InteractionMode
  public var activeDesktopMode: DesktopMode
  public var videoScaleMode: VideoScaleMode
  public var isAutoShowKeyboardEnabled: Bool
  public var isHardwareKeyboardConnected: Bool
  public var isStylusPressureEnabled: Bool
  public var remoteCursorShape: MacCursorShape?
  public var isTrackpadPointerHidden: Bool
  public var reservedBottomViewportHeight: CGFloat
  public var enforceLandscapeSideSafeArea: Bool
  public var autoReserveBottomDockHeight: Bool
  public var shouldAutoMatchViewportSize: Bool
  public var hidesLandscapeSystemChrome: Bool
  public var isDrawerPresented: Bool
  public var isOverlayPresented: Bool
  public var isScreenLocked: Bool
  public var isReconfiguring: Bool
  public var isLaunchTransitionMask: Bool
  public var suppressLaunchVisualMask: Bool
  public var resizeMaskContent: ResizeMaskPresentationContent
  public var excludedHUDRects: [CGRect]
  public var isPointerOverHUD: Bool
  public var textInputState: TextInputState?
  public var textInputEventSequence: UInt64
  public var textInputEventKind: TextInputEventKind
  public var onToggleHUD: (() -> Void)?
  public var onCanvasTap: (() -> Void)?
  public var onManualKeyboardDismissed: (() -> Void)?
  public var onUserCanvasTap: ((CGPoint) -> Void)?
  public var onPencilBarrelDoubleTap: ((UIPencilPreferredAction) -> Void)?
  public var onSystemKeyboardVisibilityChanged: ((Bool) -> Void)?
  public var onKeyboardOverlapHeightChanged: ((CGFloat) -> Void)?
  public var onViewportPixelSizeChanged: ((DisplaySize) -> Void)?
  public var onViewportPixelSizeChangedWithReason: ((DisplaySize, String) -> Void)?
  public var onResolveResizeMaskContent: (() -> ResizeMaskPresentationContent)?
  public var onLayoutEnvironmentChanged: ((SessionSafeAreaMetrics) -> Void)?
  public var onWillTransitionSize: ((CGSize) -> Void)?
  public var isNaturalScrollingEnabled: Bool = true
  public var trackpadSensitivity: Double = AppSettings.defaultTrackpadSensitivity
  public var touchFeedbackController: TrackpadTouchFeedbackController?
  public var onExternalTrackpadOperationCompleted: (() -> Void)?
  public var onUnsupportedSystemGestureHint: ((String) -> Void)?
  public var onViewportZoomChanged: ((CGFloat, Bool) -> Void)?
  public var onControllerReady: ((SessionCanvasViewController) -> Void)?

  public init(
    session: PinnaceSessionClient,
    isKeyboardVisible: Binding<Bool>,
    videoDimensions: Binding<CGSize>,
    interactionMode: InteractionMode = .touchscreen,
    activeDesktopMode: DesktopMode = .singleApp,
    videoScaleMode: VideoScaleMode = .aspectFill,
    isTrackpadPointerHidden: Bool = false,
    reservedBottomViewportHeight: CGFloat = 0,
    enforceLandscapeSideSafeArea: Bool = false,
    autoReserveBottomDockHeight: Bool = false,
    shouldAutoMatchViewportSize: Bool = true,
    hidesLandscapeSystemChrome: Bool = false,
    isDrawerPresented: Bool = false,
    isOverlayPresented: Bool = false,
    isScreenLocked: Bool = false,
    isReconfiguring: Bool = false,
    isLaunchTransitionMask: Bool = false,
    suppressLaunchVisualMask: Bool = false,
    isAutoShowKeyboardEnabled: Bool = false,
    isHardwareKeyboardConnected: Bool = false,
    isStylusPressureEnabled: Bool = false,
    isNaturalScrollingEnabled: Bool = true,
    trackpadSensitivity: Double = AppSettings.defaultTrackpadSensitivity,
    touchFeedbackController: TrackpadTouchFeedbackController? = nil,
    remoteCursorShape: MacCursorShape? = nil,
    resizeMaskContent: ResizeMaskPresentationContent = .init(state: .statusOnly),
    excludedHUDRects: [CGRect] = [],
    isPointerOverHUD: Bool = false,
    textInputState: TextInputState? = nil,
    textInputEventSequence: UInt64 = 0,
    textInputEventKind: TextInputEventKind = .none,
    onToggleHUD: (() -> Void)? = nil,
    onCanvasTap: (() -> Void)? = nil,
    onManualKeyboardDismissed: (() -> Void)? = nil,
    onUserCanvasTap: ((CGPoint) -> Void)? = nil,
    onPencilBarrelDoubleTap: ((UIPencilPreferredAction) -> Void)? = nil,
    onSystemKeyboardVisibilityChanged: ((Bool) -> Void)? = nil,
    onKeyboardOverlapHeightChanged: ((CGFloat) -> Void)? = nil,
    onViewportPixelSizeChanged: ((DisplaySize) -> Void)? = nil,
    onViewportPixelSizeChangedWithReason: ((DisplaySize, String) -> Void)? = nil,
    onLayoutEnvironmentChanged: ((SessionSafeAreaMetrics) -> Void)? = nil,
    onWillTransitionSize: ((CGSize) -> Void)? = nil,
    onExternalTrackpadOperationCompleted: (() -> Void)? = nil,
    onUnsupportedSystemGestureHint: ((String) -> Void)? = nil,
    onViewportZoomChanged: ((CGFloat, Bool) -> Void)? = nil,
    onControllerReady: ((SessionCanvasViewController) -> Void)? = nil
  ) {
    self.session = session
    self._isKeyboardVisible = isKeyboardVisible
    self._videoDimensions = videoDimensions
    self.interactionMode = interactionMode
    self.activeDesktopMode = activeDesktopMode
    self.videoScaleMode = videoScaleMode
    self.isTrackpadPointerHidden = isTrackpadPointerHidden
    self.reservedBottomViewportHeight = autoReserveBottomDockHeight ? 0 : reservedBottomViewportHeight
    self.enforceLandscapeSideSafeArea = enforceLandscapeSideSafeArea
    self.autoReserveBottomDockHeight = autoReserveBottomDockHeight
    self.shouldAutoMatchViewportSize = shouldAutoMatchViewportSize
    self.hidesLandscapeSystemChrome = hidesLandscapeSystemChrome
    self.isDrawerPresented = isDrawerPresented
    self.isOverlayPresented = isOverlayPresented
    self.isScreenLocked = isScreenLocked
    self.isReconfiguring = isReconfiguring
    self.isLaunchTransitionMask = isLaunchTransitionMask
    self.suppressLaunchVisualMask = suppressLaunchVisualMask
    self.isAutoShowKeyboardEnabled = isAutoShowKeyboardEnabled
    self.isHardwareKeyboardConnected = isHardwareKeyboardConnected
    self.isStylusPressureEnabled = isStylusPressureEnabled
    self.isNaturalScrollingEnabled = isNaturalScrollingEnabled
    self.trackpadSensitivity = AppSettings.clampedTrackpadSensitivity(trackpadSensitivity)
    self.touchFeedbackController = touchFeedbackController
    self.remoteCursorShape = remoteCursorShape
    self.resizeMaskContent = resizeMaskContent
    self.excludedHUDRects = excludedHUDRects
    self.isPointerOverHUD = isPointerOverHUD
    self.textInputState = textInputState
    self.textInputEventSequence = textInputEventSequence
    self.textInputEventKind = textInputEventKind
    self.onToggleHUD = onToggleHUD
    self.onCanvasTap = onCanvasTap
    self.onManualKeyboardDismissed = onManualKeyboardDismissed
    self.onUserCanvasTap = onUserCanvasTap
    self.onPencilBarrelDoubleTap = onPencilBarrelDoubleTap
    self.onSystemKeyboardVisibilityChanged = onSystemKeyboardVisibilityChanged
    self.onKeyboardOverlapHeightChanged = onKeyboardOverlapHeightChanged
    self.onViewportPixelSizeChanged = onViewportPixelSizeChanged
    self.onViewportPixelSizeChangedWithReason = onViewportPixelSizeChangedWithReason
    self.onLayoutEnvironmentChanged = onLayoutEnvironmentChanged
    self.onWillTransitionSize = onWillTransitionSize
    self.onExternalTrackpadOperationCompleted = onExternalTrackpadOperationCompleted
    self.onUnsupportedSystemGestureHint = onUnsupportedSystemGestureHint
    self.onViewportZoomChanged = onViewportZoomChanged
    self.onControllerReady = onControllerReady
  }

  public func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  public func makeUIViewController(context: Context) -> SessionCanvasViewController {
    let vc = SessionCanvasViewController()
    let coordinator = context.coordinator

    vc.onPointerEvent = { [weak session] x, y, buttons in
      Task { @MainActor in session?.sendPointer(x: x, y: y, buttons: buttons) }
    }
    vc.onStylusEvent = { [weak session] x, y, pressure, tiltX, tiltY, buttons, phase in
      Task { @MainActor in
        session?.sendStylus(
          x: x,
          y: y,
          pressure: pressure,
          tiltX: tiltX,
          tiltY: tiltY,
          buttons: buttons,
          phase: phase
        )
      }
    }
    vc.onScrollEvent = { [weak session] x, y, dx, dy, phase in
      Task { @MainActor in session?.sendScroll(x: x, y: y, dx: dx, dy: dy, phase: phase) }
    }
    vc.onMagnifyEvent = { [weak session] x, y, amount, phase in
      Task { @MainActor in session?.sendMagnify(x: x, y: y, amount: amount, phase: phase) }
    }
    vc.onKeyEvent = { [weak session] sym, down in
      Task { @MainActor in session?.sendKey(keysym: sym, down: down) }
    }
    vc.onKeyCombo = { [weak session] mods, sym in
      Task { @MainActor in session?.sendKeyCombo(modifiers: mods, keysym: sym) }
    }
    vc.onTextInput = { [weak session] text in
      Task { @MainActor in session?.sendText(text) }
    }
    vc.onPasteClipboard = { [weak session] in
      if let text = UIPasteboard.general.string, !text.isEmpty {
        Task { @MainActor in session?.sendText(text) }
      }
    }
    vc.onNeedsKeyframe = { [weak session] in
      Task { @MainActor in session?.requestKeyframe() }
    }
    vc.onVideoDimensionsChanged = { dims in
      coordinator.parent.videoDimensions = dims
    }
    vc.onKeyboardStateChanged = { visible in
      if coordinator.parent.isKeyboardVisible != visible {
        coordinator.parent.isKeyboardVisible = visible
      }
    }
    vc.onSystemKeyboardVisibilityChanged = { visible in
      coordinator.parent.onSystemKeyboardVisibilityChanged?(visible)
    }
    vc.onKeyboardOverlapHeightChanged = { overlapHeight in
      coordinator.parent.onKeyboardOverlapHeightChanged?(overlapHeight)
    }
    vc.onToggleHUD = {
      coordinator.parent.onToggleHUD?()
    }
    vc.onCanvasTap = {
      coordinator.parent.onCanvasTap?()
    }
    vc.onManualKeyboardDismissed = {
      coordinator.parent.onManualKeyboardDismissed?()
    }
    vc.onUserCanvasTap = { point in
      coordinator.parent.onUserCanvasTap?(point)
    }
    vc.onPencilBarrelDoubleTap = { action in
      coordinator.parent.onPencilBarrelDoubleTap?(action)
    }
    vc.onViewportPixelSizeChanged = { pixelSize in
      coordinator.parent.onViewportPixelSizeChanged?(pixelSize)
    }
    vc.onViewportPixelSizeChangedWithReason = { pixelSize, reason in
      coordinator.parent.onViewportPixelSizeChangedWithReason?(pixelSize, reason)
    }
    vc.onResolveResizeMaskContent = { [weak session] in
      session?.resizeMaskPresentationContent ?? coordinator.parent.resizeMaskContent
    }
    vc.onLayoutEnvironmentChanged = { metrics in
      coordinator.parent.onLayoutEnvironmentChanged?(metrics)
    }
    vc.onWillTransitionSize = { size in
      coordinator.parent.onWillTransitionSize?(size)
    }
    vc.onExternalTrackpadOperationCompleted = {
      coordinator.parent.onExternalTrackpadOperationCompleted?()
    }
    vc.onUnsupportedSystemGestureHint = { message in
      coordinator.parent.onUnsupportedSystemGestureHint?(message)
    }
    vc.onViewportZoomChanged = { scale, isZoomed in
      coordinator.parent.onViewportZoomChanged?(scale, isZoomed)
    }

    vc.interactionMode = interactionMode
    vc.activeDesktopMode = activeDesktopMode
    vc.videoScaleMode = videoScaleMode
    vc.isTrackpadPointerHidden = isTrackpadPointerHidden
    vc.isNaturalScrollingEnabled = isNaturalScrollingEnabled
    vc.trackpadSensitivity = trackpadSensitivity
    vc.touchFeedbackController = touchFeedbackController
    vc.autoReserveBottomDockHeight = autoReserveBottomDockHeight
    if !autoReserveBottomDockHeight {
      vc.reservedBottomViewportHeight = reservedBottomViewportHeight
    }
    vc.enforceLandscapeSideSafeArea = enforceLandscapeSideSafeArea
    vc.shouldAutoMatchViewportSize = shouldAutoMatchViewportSize
    vc.hidesLandscapeSystemChrome = hidesLandscapeSystemChrome
    vc.isDrawerPresented = isDrawerPresented
    vc.isOverlayPresented = isOverlayPresented
    vc.isScreenLocked = isScreenLocked
    vc.suppressLaunchVisualMask = suppressLaunchVisualMask
    vc.isAutoShowKeyboardEnabled = isAutoShowKeyboardEnabled
    vc.isHardwareKeyboardConnected = isHardwareKeyboardConnected
    vc.isStylusPressureEnabled = isStylusPressureEnabled
    vc.updateRemoteCursorShape(remoteCursorShape)
    vc.excludedHUDRects = excludedHUDRects
    vc.isPointerOverHUD = isPointerOverHUD
    vc.updateResizeMaskContent(resizeMaskContent)
    vc.syncSessionReconfiguringMask(isReconfiguring, isLaunchTransition: isLaunchTransitionMask)
    vc.updateTextInputState(
      textInputState,
      eventKind: textInputEventKind,
      sequence: textInputEventSequence
    )

    // Ensure viewDidLoad() completes (wiring videoView.onNeedsKeyframe, layer health, and PiP)
    // BEFORE routing videoView to an external display or replaying buffered packets via onVideoPacket.
    vc.loadViewIfNeeded()

    let videoView = vc.videoView
    videoView.setInitialSwapchainDisplaySize(session.committedDisplaySize ?? session.displaySize)
    videoView.telemetry = session.telemetry
    videoView.onFrameEnqueuedWithDimensions = nil
    videoView.onFrameEnqueuedWithEpoch = { [weak session] dims, isKeyframe, epoch in
      Task { @MainActor in
        session?.notifyDecodedVideoFrameDimensions(dims, isKeyframe: isKeyframe, videoEpoch: epoch)
      }
    }
    session.onPrepareWindowSwitch = { [weak videoView] in
      videoView?.flushForWindowSwitch()
    }
    session.onFlushForWindowSwitch = { [weak videoView] in
      videoView?.flushForWindowSwitch() ?? 0
    }
    session.onPrepareReconnect = { [weak session, weak videoView] in
      let snapshot = videoView?.captureCurrentFrameImage()
      session?.setReconnectBridgeImageIfNeeded(snapshot)
      return videoView?.prepareForReconnect() ?? 0
    }
    session.onRecoverVideoPipeline = { [weak videoView] in
      videoView?.recoverVideoPipelineAfterReconnect()
    }
    session.onRecreateVideoSwapchain = { [weak vc] targetSize in
      vc?.prepareForCommittedDisplayMode(targetSize)
    }
    session.onDesktopModeDisplayChanged = { [weak vc] mode, displaySize in
      vc?.applyDesktopModeDisplayChange(mode: mode, displaySize: displaySize)
    }
    session.onDisplayReconfigurationSkippedOrCancelled = { [weak vc] in
      vc?.notifyReconfigurationSkippedNoOp()
    }

    onControllerReady?(vc)
    session.onVideoPacket = { packet, codec in
      videoView.enqueue(packet: packet, codec: codec)
    }
    return vc
  }

  public static func dismantleUIViewController(_ uiViewController: SessionCanvasViewController, coordinator: Coordinator) {
    ExternalDisplayCoordinator.shared.detachSession(canvas: uiViewController)
    coordinator.parent.session.onVideoPacket = nil
    coordinator.parent.session.onPrepareWindowSwitch = nil
    coordinator.parent.session.onFlushForWindowSwitch = nil
    coordinator.parent.session.onPrepareReconnect = nil
    coordinator.parent.session.onRecoverVideoPipeline = nil
    coordinator.parent.session.onRecreateVideoSwapchain = nil
    coordinator.parent.session.onDesktopModeDisplayChanged = nil
    coordinator.parent.session.onDisplayReconfigurationSkippedOrCancelled = nil
    uiViewController.videoView.onFrameEnqueuedWithDimensions = nil
    uiViewController.videoView.onFrameEnqueuedWithEpoch = nil
    uiViewController.videoView.telemetry = nil
    uiViewController.videoView.reset()
  }

  public func updateUIViewController(_ uiViewController: SessionCanvasViewController, context: Context) {
    context.coordinator.parent = self
    if uiViewController.interactionMode != interactionMode {
      uiViewController.interactionMode = interactionMode
    }
    if uiViewController.activeDesktopMode != activeDesktopMode {
      uiViewController.activeDesktopMode = activeDesktopMode
    }
    if uiViewController.videoScaleMode != videoScaleMode {
      uiViewController.videoScaleMode = videoScaleMode
    }
    if uiViewController.isTrackpadPointerHidden != isTrackpadPointerHidden {
      uiViewController.isTrackpadPointerHidden = isTrackpadPointerHidden
    }
    if uiViewController.autoReserveBottomDockHeight != autoReserveBottomDockHeight {
      uiViewController.autoReserveBottomDockHeight = autoReserveBottomDockHeight
    }
    if !autoReserveBottomDockHeight,
       abs(uiViewController.reservedBottomViewportHeight - reservedBottomViewportHeight) > 0.5
    {
      uiViewController.reservedBottomViewportHeight = reservedBottomViewportHeight
    }
    if uiViewController.enforceLandscapeSideSafeArea != enforceLandscapeSideSafeArea {
      uiViewController.enforceLandscapeSideSafeArea = enforceLandscapeSideSafeArea
    }
    if uiViewController.shouldAutoMatchViewportSize != shouldAutoMatchViewportSize {
      uiViewController.shouldAutoMatchViewportSize = shouldAutoMatchViewportSize
    }
    if uiViewController.hidesLandscapeSystemChrome != hidesLandscapeSystemChrome {
      uiViewController.hidesLandscapeSystemChrome = hidesLandscapeSystemChrome
    }
    if uiViewController.isDrawerPresented != isDrawerPresented {
      uiViewController.isDrawerPresented = isDrawerPresented
    }
    if uiViewController.isOverlayPresented != isOverlayPresented {
      uiViewController.isOverlayPresented = isOverlayPresented
    }
    if uiViewController.isScreenLocked != isScreenLocked {
      uiViewController.isScreenLocked = isScreenLocked
    }
    if uiViewController.suppressLaunchVisualMask != suppressLaunchVisualMask {
      uiViewController.suppressLaunchVisualMask = suppressLaunchVisualMask
    }
    if uiViewController.isAutoShowKeyboardEnabled != isAutoShowKeyboardEnabled {
      uiViewController.isAutoShowKeyboardEnabled = isAutoShowKeyboardEnabled
    }
    if uiViewController.isHardwareKeyboardConnected != isHardwareKeyboardConnected {
      uiViewController.isHardwareKeyboardConnected = isHardwareKeyboardConnected
    }
    if uiViewController.isStylusPressureEnabled != isStylusPressureEnabled {
      uiViewController.isStylusPressureEnabled = isStylusPressureEnabled
    }
    if uiViewController.isNaturalScrollingEnabled != isNaturalScrollingEnabled {
      uiViewController.isNaturalScrollingEnabled = isNaturalScrollingEnabled
    }
    if abs(uiViewController.trackpadSensitivity - trackpadSensitivity) > 0.0001 {
      uiViewController.trackpadSensitivity = trackpadSensitivity
    }
    if uiViewController.touchFeedbackController !== touchFeedbackController {
      uiViewController.touchFeedbackController = touchFeedbackController
    }
    uiViewController.updateRemoteCursorShape(remoteCursorShape)
    uiViewController.videoView.setInitialSwapchainDisplaySize(session.committedDisplaySize ?? session.displaySize)
    uiViewController.updateResizeMaskContent(resizeMaskContent)
    uiViewController.syncSessionReconfiguringMask(isReconfiguring, isLaunchTransition: isLaunchTransitionMask)
    uiViewController.updateTextInputState(
      textInputState,
      eventKind: textInputEventKind,
      sequence: textInputEventSequence
    )
    uiViewController.excludedHUDRects = excludedHUDRects
    if uiViewController.isPointerOverHUD != isPointerOverHUD {
      uiViewController.isPointerOverHUD = isPointerOverHUD
    }
    let currentFirstResponder = uiViewController.isInputFirstResponder
    if isKeyboardVisible {
      if uiViewController.isRemoteKeyboardInputBlocked {
        uiViewController.setSoftKeyboardVisible(false)
        let coordinator = context.coordinator
        DispatchQueue.main.async {
          if coordinator.parent.isKeyboardVisible {
            coordinator.parent.isKeyboardVisible = false
          }
        }
      } else if !currentFirstResponder && !uiViewController.isAwaitingSoftKeyboard {
        uiViewController.setSoftKeyboardVisible(true)
      }
    } else if currentFirstResponder || uiViewController.isAwaitingSoftKeyboard {
      uiViewController.setSoftKeyboardVisible(false)
    }
  }

  public final class Coordinator {
    var parent: SessionCanvasRepresentable
    init(parent: SessionCanvasRepresentable) {
      self.parent = parent
    }
  }
}
