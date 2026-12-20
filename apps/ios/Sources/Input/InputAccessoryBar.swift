import PinnaceProtocol
import UIKit

/// Compact Liquid Glass keyboard shortcut bar docked above the keyboard:
/// a horizontally scrolling strip of `Esc`/`Tab`/latchable `⌃⌥⌘⇧`/`⌘C`/`⌘V`/
/// paste/arrow chips, plus a circular dismiss pill pinned to the trailing edge.
final class InputAccessoryBar: UIInputView, UIScrollViewDelegate {
  struct Handlers {
    var onKeyTap: (UInt32) -> Void
    var onModifierChanged: (UInt32, Bool) -> Void
    var onShortcutCombo: ([UInt32], UInt32) -> Void
    var onPasteClipboard: () -> Void
    var onDismiss: () -> Void
  }

  private static let glassTint = UIColor.black.withAlphaComponent(0.36)
  private static let pressedFill = UIColor.white.withAlphaComponent(0.22)
  private static let selectedFill = UIColor(red: 0.23, green: 0.55, blue: 0.98, alpha: 0.88)
  private static let chipVerticalInset: CGFloat = 4
  private static let edgeFadeWidth: CGFloat = 16

  private final class ChipScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
      view is UIButton ? true : super.touchesShouldCancel(in: view)
    }
  }

  private let handlers: Handlers
  /// Injectable so tests can record impacts without a Taptic Engine.
  var haptics: HapticFeedback = .shared { didSet { haptics.prepare() } }

  private(set) var modifierButtons: [UInt32: UIButton] = [:]
  private(set) var latchedModifiers: [UInt32] = []

  /// Every shortcut chip in the scrolling strip, in left-to-right order (read by the tests).
  private(set) var shortcutButtons: [UIButton] = []
  private(set) var scrollView: UIScrollView = ChipScrollView()
  private(set) var scrollCluster = GlassMaterialView(
    cornerRadius: InputAccessoryBarLayout.clusterCornerRadius,
    style: .regular,
    tint: glassTint,
    isInteractive: false
  )
  private(set) var dismissCluster = GlassMaterialView(
    cornerRadius: InputAccessoryBarLayout.clusterCornerRadius,
    style: .regular,
    tint: glassTint,
    isInteractive: true
  )
  private(set) var dismissButton = UIButton(type: .system)
  private let scrollMaskContainer = UIView()
  private let edgeFadeMask = CAGradientLayer()
  private let stack = UIStackView()

  init(handlers: Handlers) {
    self.handlers = handlers
    super.init(
      frame: CGRect(x: 0, y: 0, width: 390, height: InputAccessoryBarLayout.height),
      inputViewStyle: .keyboard
    )
    allowsSelfSizing = true
    overrideUserInterfaceStyle = .dark
    setupUI()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: InputAccessoryBarLayout.height)
  }

  /// Frames applied by the most recent layout pass (read by the tests).
  private(set) var appliedFrames = InputAccessoryBarLayout.Frames(
    scrollCluster: .zero,
    dismissCluster: .zero,
    separator: .zero
  )

  override func layoutSubviews() {
    super.layoutSubviews()
    let frames = InputAccessoryBarLayout.frames(in: bounds, safeAreaInsets: safeAreaInsets)
    appliedFrames = frames
    scrollCluster.frame = frames.scrollCluster
    dismissCluster.frame = frames.dismissCluster
    scrollMaskContainer.frame = scrollCluster.contentView.bounds
    scrollView.frame = scrollMaskContainer.bounds
    updateScrollEdgeMask()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01, bounds.contains(point) else {
      return super.hitTest(point, with: event)
    }

    // Expand vertical hit zones across the bar's 46pt height so 36pt glass pills
    // remain comfortable to tap without shrinking their visual proportions.
    let dismissHitFrame = dismissCluster.frame.insetBy(dx: -3, dy: -5)
    if dismissHitFrame.contains(point) {
      return dismissButton
    }

    let scrollHitFrame = scrollCluster.frame.insetBy(dx: 0, dy: -5)
    if scrollHitFrame.contains(point) {
      let clampedPoint = CGPoint(
        x: min(max(point.x, scrollCluster.frame.minX), scrollCluster.frame.maxX - 1),
        y: min(max(point.y, scrollCluster.frame.minY), scrollCluster.frame.maxY - 1)
      )
      return super.hitTest(clampedPoint, with: event)
    }

    return super.hitTest(point, with: event)
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    setNeedsLayout()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    haptics.prepare()
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    updateScrollEdgeMask()
  }

  func consumeLatchedModifiers() -> [UInt32] {
    let active = latchedModifiers
    guard !active.isEmpty else { return [] }
    latchedModifiers.removeAll()
    for mod in active {
      updateModifierButton(mod, selected: false)
    }
    return active
  }

  // MARK: - View construction

  private func setupUI() {
    scrollCluster.translatesAutoresizingMaskIntoConstraints = true
    dismissCluster.translatesAutoresizingMaskIntoConstraints = true

    scrollMaskContainer.backgroundColor = .clear
    scrollMaskContainer.clipsToBounds = true
    scrollMaskContainer.layer.cornerRadius = InputAccessoryBarLayout.clusterCornerRadius
    scrollMaskContainer.layer.cornerCurve = .continuous

    edgeFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
    edgeFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    scrollMaskContainer.layer.mask = edgeFadeMask

    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceHorizontal = true
    scrollView.delaysContentTouches = false
    scrollView.canCancelContentTouches = true
    scrollView.contentInset = InputAccessoryBarLayout.scrollContentInset
    scrollView.backgroundColor = .clear
    scrollView.delegate = self

    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false

    addSubview(scrollCluster)
    scrollCluster.contentView.addSubview(scrollMaskContainer)
    scrollMaskContainer.addSubview(scrollView)
    scrollView.addSubview(stack)

    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      stack.heightAnchor.constraint(
        equalToConstant: InputAccessoryBarLayout.contentHeight
      ),
    ])

    addSubview(dismissCluster)
    dismissCluster.contentView.addSubview(dismissButton)
    configureDismissButton()

    buildShortcutChips()
  }

  private func updateScrollEdgeMask() {
    let width = scrollMaskContainer.bounds.width
    let height = scrollMaskContainer.bounds.height
    edgeFadeMask.frame = CGRect(x: 0, y: 0, width: width, height: height)

    guard width > Self.edgeFadeWidth * 2 + 4 else {
      edgeFadeMask.colors = [UIColor.white.cgColor, UIColor.white.cgColor]
      edgeFadeMask.locations = [0, 1]
      return
    }

    let minOffsetX = -scrollView.contentInset.left
    let maxOffsetX = max(minOffsetX, scrollView.contentSize.width + scrollView.contentInset.right - width)
    let canScrollLeft = scrollView.contentOffset.x > minOffsetX + 2
    let canScrollRight = scrollView.contentOffset.x < maxOffsetX - 2

    let fadeFraction = NSNumber(value: Double(min(0.12, Self.edgeFadeWidth / width)))
    let rightFadeStart = NSNumber(value: 1.0 - fadeFraction.doubleValue)
    let opaque = UIColor.white.cgColor
    let clear = UIColor.clear.cgColor

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    edgeFadeMask.colors = [
      canScrollLeft ? clear : opaque,
      opaque,
      opaque,
      canScrollRight ? clear : opaque,
    ]
    edgeFadeMask.locations = [0, fadeFraction, rightFadeStart, 1]
    CATransaction.commit()
  }

  /// Verifies the dismiss pill can never be overlapped by the scrolling strip or slide away with it.
  func validateLayout() -> Bool {
    let frames = InputAccessoryBarLayout.frames(in: bounds, safeAreaInsets: safeAreaInsets)
    guard frames.dismissCluster.width >= InputAccessoryBarLayout.dismissWidth - 0.5 else { return false }
    guard frames.scrollCluster.maxX <= frames.dismissCluster.minX + 0.5 else { return false }
    return frames.dismissCluster.maxX <= bounds.maxX + 0.5
  }

  private func configureDismissButton() {
    dismissButton.translatesAutoresizingMaskIntoConstraints = false
    var config = UIButton.Configuration.plain()
    config.image = UIImage(systemName: "keyboard.chevron.compact.down")
    config.baseForegroundColor = .white
    config.contentInsets = .zero
    config.background.backgroundColor = .clear
    config.background.strokeColor = .clear
    config.background.strokeWidth = 0
    config.background.visualEffect = nil
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
      pointSize: 15,
      weight: .semibold
    )
    dismissButton.configuration = config
    dismissButton.backgroundColor = .clear
    dismissButton.configurationUpdateHandler = { btn in
      guard var updated = btn.configuration else { return }
      updated.background.backgroundColor = .clear
      updated.background.strokeColor = .clear
      updated.background.strokeWidth = 0
      updated.background.visualEffect = nil
      updated.baseForegroundColor = btn.isHighlighted
        ? UIColor.white.withAlphaComponent(0.60)
        : .white
      btn.configuration = updated
    }
    dismissButton.accessibilityIdentifier = "input-accessory.dismiss"
    dismissButton.accessibilityLabel = "收起键盘"
    dismissButton.addAction(
      UIAction { [weak self] _ in
        self?.haptics.impact(.soft)
        self?.handlers.onDismiss()
      },
      for: .touchUpInside
    )

    NSLayoutConstraint.activate([
      dismissButton.topAnchor.constraint(equalTo: dismissCluster.contentView.topAnchor),
      dismissButton.bottomAnchor.constraint(equalTo: dismissCluster.contentView.bottomAnchor),
      dismissButton.leadingAnchor.constraint(equalTo: dismissCluster.contentView.leadingAnchor),
      dismissButton.trailingAnchor.constraint(equalTo: dismissCluster.contentView.trailingAnchor),
    ])
  }

  private func buildShortcutChips() {
    addChip(title: "Esc", identifier: "input-accessory.chip.escape") { [weak self] in
      self?.handlers.onKeyTap(Keysym.escape)
    }
    addChip(title: "Tab", identifier: "input-accessory.chip.tab") { [weak self] in
      self?.handlers.onKeyTap(Keysym.tab)
    }

    let modifiers: [(String, UInt32)] = [
      ("⌃", Keysym.controlLeft),
      ("⌥", Keysym.optionLeft),
      ("⌘", Keysym.commandLeft),
      ("⇧", Keysym.shiftLeft),
    ]
    for (title, keysym) in modifiers {
      let btn = makeActionButton(title: title, identifier: "input-accessory.modifier.\(keysym)") { [weak self] in
        self?.toggleModifier(keysym)
      }
      modifierButtons[keysym] = btn
      stack.addArrangedSubview(btn)
      shortcutButtons.append(btn)
    }

    addChip(title: "⌘C", identifier: "input-accessory.chip.copy") { [weak self] in
      self?.handlers.onShortcutCombo([Keysym.commandLeft], UInt32(UnicodeScalar("c").value))
    }
    addChip(title: "⌘V", identifier: "input-accessory.chip.pasteShortcut") { [weak self] in
      self?.handlers.onShortcutCombo([Keysym.commandLeft], UInt32(UnicodeScalar("v").value))
    }
    addChip(title: "粘贴", identifier: "input-accessory.chip.pasteClipboard") { [weak self] in
      self?.handlers.onPasteClipboard()
    }

    let arrows: [(String, UInt32)] = [
      ("←", Keysym.left),
      ("↓", Keysym.down),
      ("↑", Keysym.up),
      ("→", Keysym.right),
    ]
    for (title, keysym) in arrows {
      addChip(title: title, identifier: "input-accessory.chip.arrow.\(keysym)") { [weak self] in
        self?.handlers.onKeyTap(keysym)
      }
    }
  }

  private func addChip(title: String, identifier: String, action: @escaping () -> Void) {
    let button = makeActionButton(title: title, identifier: identifier, action: action)
    stack.addArrangedSubview(button)
    shortcutButtons.append(button)
  }

  private func toggleModifier(_ keysym: UInt32) {
    // The chip's own action already fired the impact; a second one would double-buzz.
    if let idx = latchedModifiers.firstIndex(of: keysym) {
      latchedModifiers.remove(at: idx)
      updateModifierButton(keysym, selected: false)
      handlers.onModifierChanged(keysym, false)
    } else {
      latchedModifiers.append(keysym)
      updateModifierButton(keysym, selected: true)
      handlers.onModifierChanged(keysym, true)
    }
  }

  private func updateModifierButton(_ keysym: UInt32, selected: Bool) {
    guard let btn = modifierButtons[keysym] else { return }
    btn.isSelected = selected
    btn.setNeedsUpdateConfiguration()
    btn.updateConfiguration()
  }

  private func makeActionButton(
    title: String,
    systemImage: String? = nil,
    identifier: String? = nil,
    action: @escaping () -> Void
  ) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.baseForegroundColor = UIColor.white.withAlphaComponent(0.94)
    config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
    config.cornerStyle = .capsule
    config.background.backgroundColor = .clear
    config.background.strokeColor = .clear
    config.background.strokeWidth = 0
    config.background.visualEffect = nil
    config.background.backgroundInsets = NSDirectionalEdgeInsets(
      top: Self.chipVerticalInset,
      leading: 0,
      bottom: Self.chipVerticalInset,
      trailing: 0
    )
    config.title = systemImage == nil ? title : nil
    if let systemImage {
      config.image = UIImage(systemName: systemImage)
    }
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var attrs = incoming
      attrs.font = .systemFont(ofSize: 13.5, weight: .medium)
      return attrs
    }

    let button = UIButton(
      configuration: config,
      primaryAction: UIAction { [weak self] _ in
        self?.haptics.impact(.light)
        action()
      }
    )
    button.backgroundColor = .clear
    button.configurationUpdateHandler = { btn in
      guard var updated = btn.configuration else { return }
      if btn.isSelected {
        updated.background.backgroundColor = btn.isHighlighted
          ? Self.selectedFill.withAlphaComponent(0.76)
          : Self.selectedFill
        updated.baseForegroundColor = .white
      } else if btn.isHighlighted {
        updated.background.backgroundColor = Self.pressedFill
        updated.baseForegroundColor = .white
      } else {
        updated.background.backgroundColor = .clear
        updated.baseForegroundColor = UIColor.white.withAlphaComponent(0.94)
      }
      updated.background.strokeColor = .clear
      updated.background.strokeWidth = 0
      updated.background.visualEffect = nil
      btn.configuration = updated
    }
    button.accessibilityIdentifier = identifier
    button.accessibilityLabel = identifier.map { _ in title }
    button.heightAnchor.constraint(equalToConstant: InputAccessoryBarLayout.contentHeight).isActive = true
    button.widthAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
    return button
  }
}
