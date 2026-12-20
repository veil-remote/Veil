import Foundation
import Observation
import PinnaceProtocol

public enum InteractionMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case touchscreen
  case trackpad

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .touchscreen: "触摸屏"
    case .trackpad: "触控板"
    }
  }

  public var shortTitle: String {
    switch self {
    case .touchscreen: "触摸"
    case .trackpad: "触控板"
    }
  }

  public var symbolName: String {
    switch self {
    case .touchscreen: "cursorarrow"
    case .trackpad: "rectangle.and.hand.point.up.left.fill"
    }
  }

  public var toastMessage: String {
    switch self {
    case .touchscreen: "已切换至触摸模式 · 直接点按 / 长按右键"
    case .trackpad: "已切换至触控板模式 · 相对指针 / 双指右键"
    }
  }

  public var toggled: InteractionMode {
    self == .touchscreen ? .trackpad : .touchscreen
  }
}

public enum VideoScaleMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case aspectFill
  case aspectFit

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .aspectFill: "铺满全屏"
    case .aspectFit: "完整适配"
    }
  }
}

public enum AudioQualityPreference: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case auto
  case pcmLossless
  case opusHigh
  case opusStandard
  case legacyAACELD

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .auto: "自动（局域网无损）"
    case .pcmLossless: "无损 PCM"
    case .opusHigh: "Opus 高音质"
    case .opusStandard: "Opus 标准"
    case .legacyAACELD: "兼容 AAC-ELD"
    }
  }

  public var shortTitle: String {
    switch self {
    case .auto: "自动"
    case .pcmLossless: "无损 PCM"
    case .opusHigh: "Opus 192k"
    case .opusStandard: "Opus 128k"
    case .legacyAACELD: "AAC-ELD"
    }
  }

  public var protocolProfile: AudioProfile {
    switch self {
    case .auto: .auto
    case .pcmLossless: .pcmLossless
    case .opusHigh: .opusHigh
    case .opusStandard: .opusStandard
    case .legacyAACELD: .legacyAACELD
    }
  }

  public init(profile: AudioProfile) {
    switch profile {
    case .auto: self = .auto
    case .pcmLossless: self = .pcmLossless
    case .opusHigh: self = .opusHigh
    case .opusStandard: self = .opusStandard
    case .legacyAACELD: self = .legacyAACELD
    }
  }
}

public extension AudioDeliveryMode {
  static var allDisplayCases: [AudioDeliveryMode] {
    [.qualityPriority, .lowLatency]
  }

  var displayTitle: String {
    switch self {
    case .qualityPriority: "音质优先（可靠零丢包）"
    case .lowLatency: "低延迟"
    }
  }

  var shortDisplayTitle: String {
    switch self {
    case .qualityPriority: "音质优先"
    case .lowLatency: "低延迟"
    }
  }

  var compactBadgeLabel: String {
    switch self {
    case .qualityPriority: "可靠"
    case .lowLatency: "低延迟"
    }
  }

  var storageKey: String {
    switch self {
    case .lowLatency: "lowLatency"
    case .qualityPriority: "qualityPriority"
    }
  }

  init?(storageKey: String) {
    switch storageKey {
    case "lowLatency": self = .lowLatency
    case "qualityPriority": self = .qualityPriority
    default: return nil
    }
  }
}

public struct CustomShortcutModifiers: OptionSet, Codable, Equatable, Hashable, Sendable {
  public let rawValue: UInt8

  public init(rawValue: UInt8) {
    self.rawValue = rawValue & 0b1111
  }

  public static let control = CustomShortcutModifiers(rawValue: 1 << 0)
  public static let option = CustomShortcutModifiers(rawValue: 1 << 1)
  public static let shift = CustomShortcutModifiers(rawValue: 1 << 2)
  public static let command = CustomShortcutModifiers(rawValue: 1 << 3)

  public static let orderedOptions: [(modifier: CustomShortcutModifiers, symbol: String, name: String, accessibilityLabel: String)] = [
    (.control, "⌃", "Control", "Control"),
    (.option, "⌥", "Option", "Option"),
    (.shift, "⇧", "Shift", "Shift"),
    (.command, "⌘", "Command", "Command"),
  ]

  /// Apple HIG canonical modifier order: ⌃⌥⇧⌘.
  public var symbolPrefix: String {
    var result = ""
    if contains(.control) { result.append("⌃") }
    if contains(.option) { result.append("⌥") }
    if contains(.shift) { result.append("⇧") }
    if contains(.command) { result.append("⌘") }
    return result
  }

  /// Protocol X11 keysyms in canonical Apple HIG order.
  public var keysyms: [UInt32] {
    var result: [UInt32] = []
    if contains(.control) { result.append(Keysym.controlLeft) }
    if contains(.option) { result.append(Keysym.optionLeft) }
    if contains(.shift) { result.append(Keysym.shiftLeft) }
    if contains(.command) { result.append(Keysym.commandLeft) }
    return result
  }

  public var count: Int {
    rawValue.nonzeroBitCount
  }

  private enum CodingKeys: String, CodingKey {
    case rawValue
  }

  public init(from decoder: Decoder) throws {
    if let single = try? decoder.singleValueContainer(),
       let value = try? single.decode(UInt8.self)
    {
      self.init(rawValue: value)
      return
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let value = try container.decode(UInt8.self, forKey: .rawValue)
    self.init(rawValue: value)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue & 0b1111)
  }
}

public enum CustomShortcutKeyCategory: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
  case letters
  case digits
  case editingAndNavigation
  case symbols
  case functionKeys

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .letters: "字母"
    case .digits: "数字"
    case .editingAndNavigation: "控制与方向"
    case .symbols: "符号"
    case .functionKeys: "功能键"
    }
  }

  public var keys: [CustomShortcutKey] {
    CustomShortcutKey.allCases.filter { $0.category == self }
  }
}

public enum CustomShortcutKey: String, CaseIterable, Identifiable, Codable, Equatable, Hashable, Sendable {
  // Letters (A–Z)
  case a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z

  // Digits (0–9)
  case digit0 = "0"
  case digit1 = "1"
  case digit2 = "2"
  case digit3 = "3"
  case digit4 = "4"
  case digit5 = "5"
  case digit6 = "6"
  case digit7 = "7"
  case digit8 = "8"
  case digit9 = "9"

  // Control / Editing / Navigation
  case returnKey = "return"
  case tab
  case space
  case backspace
  case forwardDelete
  case escape
  case up
  case down
  case left
  case right
  case home
  case end
  case pageUp
  case pageDown

  // Symbols
  case minus
  case equal
  case leftBracket
  case rightBracket
  case backslash
  case semicolon
  case quote
  case comma
  case period
  case slash
  case grave

  // Function keys (F1–F12)
  case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

  public var id: String { rawValue }

  public var category: CustomShortcutKeyCategory {
    switch self {
    case .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m,
         .n, .o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z:
      .letters
    case .digit0, .digit1, .digit2, .digit3, .digit4,
         .digit5, .digit6, .digit7, .digit8, .digit9:
      .digits
    case .returnKey, .tab, .space, .backspace, .forwardDelete, .escape,
         .up, .down, .left, .right, .home, .end, .pageUp, .pageDown:
      .editingAndNavigation
    case .minus, .equal, .leftBracket, .rightBracket, .backslash,
         .semicolon, .quote, .comma, .period, .slash, .grave:
      .symbols
    case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12:
      .functionKeys
    }
  }

  public var keycapSymbol: String {
    switch self {
    case .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m,
         .n, .o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z:
      rawValue.uppercased()
    case .digit0, .digit1, .digit2, .digit3, .digit4,
         .digit5, .digit6, .digit7, .digit8, .digit9:
      rawValue
    case .returnKey: "↩"
    case .tab: "⇥"
    case .space: "␣"
    case .backspace: "⌫"
    case .forwardDelete: "⌦"
    case .escape: "Esc"
    case .up: "↑"
    case .down: "↓"
    case .left: "←"
    case .right: "→"
    case .home: "↖"
    case .end: "↘"
    case .pageUp: "⇞"
    case .pageDown: "⇟"
    case .minus: "-"
    case .equal: "="
    case .leftBracket: "["
    case .rightBracket: "]"
    case .backslash: "\\"
    case .semicolon: ";"
    case .quote: "'"
    case .comma: ","
    case .period: "."
    case .slash: "/"
    case .grave: "`"
    case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12:
      rawValue.uppercased()
    }
  }

  public var pickerTitle: String {
    switch self {
    case .returnKey: "Return (↩)"
    case .tab: "Tab (⇥)"
    case .space: "空格 (␣)"
    case .backspace: "退格 (⌫)"
    case .forwardDelete: "向前删除 (⌦)"
    case .escape: "Esc"
    case .up: "上方向键 (↑)"
    case .down: "下方向键 (↓)"
    case .left: "左方向键 (←)"
    case .right: "右方向键 (→)"
    case .home: "Home (↖)"
    case .end: "End (↘)"
    case .pageUp: "Page Up (⇞)"
    case .pageDown: "Page Down (⇟)"
    default: keycapSymbol
    }
  }

  public var compactGridTitle: String {
    switch self {
    case .returnKey: "↩ Return"
    case .tab: "⇥ Tab"
    case .space: "␣ 空格"
    case .backspace: "⌫ 退格"
    case .forwardDelete: "⌦ 删右"
    case .escape: "Esc"
    case .up: "↑"
    case .down: "↓"
    case .left: "←"
    case .right: "→"
    case .home: "↖ Home"
    case .end: "↘ End"
    case .pageUp: "⇞ PgUp"
    case .pageDown: "⇟ PgDn"
    default: keycapSymbol
    }
  }

  /// Protocol X11 keysym mapping matching `Vendor/PinnaceProtocol/Sources/PinnaceProtocol/Models/InputEvents.swift`.
  /// Letters always map to lowercase ASCII (`0x61...0x7A`) because Shift is sent separately via `Keysym.shiftLeft`.
  public var keysym: UInt32 {
    switch self {
    case .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m,
         .n, .o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z,
         .digit0, .digit1, .digit2, .digit3, .digit4,
         .digit5, .digit6, .digit7, .digit8, .digit9:
      UInt32(rawValue.unicodeScalars.first!.value)
    case .returnKey: Keysym.returnKey
    case .tab: Keysym.tab
    case .space: UInt32(UnicodeScalar(" ").value)
    case .backspace: Keysym.backSpace
    case .forwardDelete: Keysym.delete
    case .escape: Keysym.escape
    case .up: Keysym.up
    case .down: Keysym.down
    case .left: Keysym.left
    case .right: Keysym.right
    case .home: Keysym.home
    case .end: Keysym.end
    case .pageUp: Keysym.pageUp
    case .pageDown: Keysym.pageDown
    case .minus: UInt32(UnicodeScalar("-").value)
    case .equal: UInt32(UnicodeScalar("=").value)
    case .leftBracket: UInt32(UnicodeScalar("[").value)
    case .rightBracket: UInt32(UnicodeScalar("]").value)
    case .backslash: UInt32(UnicodeScalar("\\").value)
    case .semicolon: UInt32(UnicodeScalar(";").value)
    case .quote: UInt32(UnicodeScalar("'").value)
    case .comma: UInt32(UnicodeScalar(",").value)
    case .period: UInt32(UnicodeScalar(".").value)
    case .slash: UInt32(UnicodeScalar("/").value)
    case .grave: UInt32(UnicodeScalar("`").value)
    case .f1: Keysym.f1
    case .f2: Keysym.f2
    case .f3: Keysym.f3
    case .f4: Keysym.f4
    case .f5: Keysym.f5
    case .f6: Keysym.f6
    case .f7: Keysym.f7
    case .f8: Keysym.f8
    case .f9: Keysym.f9
    case .f10: Keysym.f10
    case .f11: Keysym.f11
    case .f12: Keysym.f12
    }
  }
}

public struct CustomMacShortcut: Codable, Equatable, Hashable, Sendable {
  public var modifiers: CustomShortcutModifiers
  public var key: CustomShortcutKey
  public var customName: String

  enum CodingKeys: String, CodingKey {
    case modifiers
    case key
    case customName
  }

  public init(
    modifiers: CustomShortcutModifiers,
    key: CustomShortcutKey,
    customName: String = ""
  ) {
    self.modifiers = modifiers
    self.key = key
    self.customName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.modifiers = try container.decodeIfPresent(CustomShortcutModifiers.self, forKey: .modifiers) ?? []
    self.key = try container.decode(CustomShortcutKey.self, forKey: .key)
    let rawName = try container.decodeIfPresent(String.self, forKey: .customName) ?? ""
    self.customName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(modifiers, forKey: .modifiers)
    try container.encode(key, forKey: .key)
    try container.encode(normalizedCustomName, forKey: .customName)
  }

  public var normalizedCustomName: String {
    customName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public var keycapLabel: String {
    modifiers.symbolPrefix + key.keycapSymbol
  }

  public var displayTitle: String {
    let trimmed = normalizedCustomName
    return trimmed.isEmpty ? keycapLabel : "\(trimmed) (\(keycapLabel))"
  }

  public var shortName: String {
    let trimmed = normalizedCustomName
    return trimmed.isEmpty ? keycapLabel : trimmed
  }

  public var protocolKeyCombo: (modifiers: [UInt32], keysym: UInt32) {
    (modifiers.keysyms, key.keysym)
  }

  public func normalized() -> CustomMacShortcut {
    CustomMacShortcut(modifiers: modifiers, key: key, customName: normalizedCustomName)
  }
}

public enum IslandShortcutAction: Identifiable, Codable, Equatable, Hashable, Sendable {
  case none
  case copy
  case paste
  case undo
  case appSwitch
  case spotlight
  case screenshot
  case escape
  case keyboard
  case appLibrary
  case toggleHostMute
  case disconnect
  case custom(CustomMacShortcut)

  public static let presetCases: [IslandShortcutAction] = [
    .none,
    .copy,
    .paste,
    .undo,
    .appSwitch,
    .spotlight,
    .screenshot,
    .escape,
    .keyboard,
    .appLibrary,
    .toggleHostMute,
    .disconnect,
  ]

  public static var allCases: [IslandShortcutAction] {
    presetCases
  }

  public var presetRawValue: String? {
    switch self {
    case .none: "none"
    case .copy: "copy"
    case .paste: "paste"
    case .undo: "undo"
    case .appSwitch: "appSwitch"
    case .spotlight: "spotlight"
    case .screenshot: "screenshot"
    case .escape: "escape"
    case .keyboard: "keyboard"
    case .appLibrary: "appLibrary"
    case .toggleHostMute: "toggleHostMute"
    case .disconnect: "disconnect"
    case .custom: nil
    }
  }

  public init?(presetRawValue: String) {
    switch presetRawValue {
    case "none": self = .none
    case "copy": self = .copy
    case "paste": self = .paste
    case "undo": self = .undo
    case "appSwitch": self = .appSwitch
    case "spotlight": self = .spotlight
    case "screenshot": self = .screenshot
    case "escape": self = .escape
    case "keyboard": self = .keyboard
    case "appLibrary": self = .appLibrary
    case "toggleHostMute": self = .toggleHostMute
    case "disconnect": self = .disconnect
    default: return nil
    }
  }

  private enum CodingKeys: String, CodingKey {
    case type
    case modifiers
    case key
    case customName
    case custom
  }

  public init(from decoder: Decoder) throws {
    if let single = try? decoder.singleValueContainer(),
       let raw = try? single.decode(String.self)
    {
      guard let preset = Self(presetRawValue: raw) else {
        throw DecodingError.dataCorruptedError(
          in: single,
          debugDescription: "Unknown IslandShortcutAction preset string: \(raw)"
        )
      }
      self = preset
      return
    }

    let container = try decoder.container(keyedBy: CodingKeys.self)
    if let nested = try container.decodeIfPresent(CustomMacShortcut.self, forKey: .custom) {
      self = .custom(nested.normalized())
      return
    }
    let type = try container.decode(String.self, forKey: .type)
    if type == "custom" {
      let modifiers = try container.decodeIfPresent(CustomShortcutModifiers.self, forKey: .modifiers) ?? []
      let key = try container.decode(CustomShortcutKey.self, forKey: .key)
      let name = try container.decodeIfPresent(String.self, forKey: .customName) ?? ""
      self = .custom(CustomMacShortcut(modifiers: modifiers, key: key, customName: name))
      return
    }
    if let preset = Self(presetRawValue: type) {
      self = preset
      return
    }
    throw DecodingError.dataCorruptedError(
      forKey: .type,
      in: container,
      debugDescription: "Unknown IslandShortcutAction type: \(type)"
    )
  }

  public func encode(to encoder: Encoder) throws {
    if let raw = presetRawValue {
      var container = encoder.singleValueContainer()
      try container.encode(raw)
      return
    }
    guard case .custom(let shortcut) = self else { return }
    let normalized = shortcut.normalized()
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode("custom", forKey: .type)
    try container.encode(normalized.modifiers, forKey: .modifiers)
    try container.encode(normalized.key, forKey: .key)
    try container.encode(normalized.customName, forKey: .customName)
  }

  public var id: String {
    if let raw = presetRawValue {
      return raw
    }
    if case .custom(let shortcut) = self {
      return "custom:\(shortcut.modifiers.rawValue):\(shortcut.key.rawValue):\(shortcut.normalizedCustomName)"
    }
    return "custom"
  }

  public var isCustom: Bool {
    if case .custom = self { return true }
    return false
  }

  public var customShortcut: CustomMacShortcut? {
    if case .custom(let shortcut) = self { return shortcut }
    return nil
  }

  public var isVisible: Bool {
    self != .none
  }

  public var shortName: String {
    switch self {
    case .none: "不显示"
    case .copy: "复制"
    case .paste: "粘贴"
    case .undo: "撤销"
    case .appSwitch: "切换应用"
    case .spotlight: "聚焦搜索"
    case .screenshot: "截屏分享"
    case .escape: "Esc"
    case .keyboard: "键盘"
    case .appLibrary: "应用库"
    case .toggleHostMute: "静音 Mac"
    case .disconnect: "断开连接"
    case .custom(let shortcut): shortcut.shortName
    }
  }

  public var title: String {
    switch self {
    case .none: "无（不显示）"
    case .copy: "复制 (⌘C)"
    case .paste: "粘贴 (⌘V)"
    case .undo: "撤销 (⌘Z)"
    case .appSwitch: "切换应用 (⌘⇥)"
    case .spotlight: "聚焦搜索 (⌘␣)"
    case .screenshot: "截屏分享 (⇧⌘4)"
    case .escape: "Esc"
    case .keyboard: "键盘"
    case .appLibrary: "应用库"
    case .toggleHostMute: "静音 Mac"
    case .disconnect: "断开连接"
    case .custom(let shortcut): shortcut.displayTitle
    }
  }

  public var accessibilityLabel: String {
    switch self {
    case .none: "不显示"
    case .copy: "复制"
    case .paste: "粘贴"
    case .undo: "撤销"
    case .appSwitch: "切换应用"
    case .spotlight: "聚焦搜索"
    case .screenshot: "截屏分享"
    case .escape: "Esc"
    case .keyboard: "切换键盘"
    case .appLibrary: "打开应用库"
    case .toggleHostMute: "切换 Mac 静音或同响"
    case .disconnect: "断开连接"
    case .custom(let shortcut): shortcut.displayTitle
    }
  }

  public var keycapLabel: String {
    switch self {
    case .none: ""
    case .copy: "⌘C"
    case .paste: "⌘V"
    case .undo: "⌘Z"
    case .escape: "Esc"
    case .appSwitch: "⌘⇥"
    case .spotlight: "⌘␣"
    case .screenshot: "⇧⌘4"
    case .keyboard: "键盘"
    case .appLibrary: "应用"
    case .disconnect: "断开"
    case .toggleHostMute: "静音"
    case .custom(let shortcut): shortcut.keycapLabel
    }
  }

  public func keycapLabel(muteHostAudio: Bool) -> String {
    guard self == .toggleHostMute else { return keycapLabel }
    return muteHostAudio ? "静音" : "同响"
  }

  public var keyCombo: (modifiers: [UInt32], keysym: UInt32)? {
    switch self {
    case .copy:
      ([Keysym.commandLeft], UInt32(UnicodeScalar("c").value))
    case .paste:
      ([Keysym.commandLeft], UInt32(UnicodeScalar("v").value))
    case .undo:
      ([Keysym.commandLeft], UInt32(UnicodeScalar("z").value))
    case .appSwitch:
      ([Keysym.commandLeft], Keysym.tab)
    case .spotlight:
      ([Keysym.commandLeft], UInt32(UnicodeScalar(" ").value))
    case .custom(let shortcut):
      shortcut.modifiers.isEmpty ? nil : shortcut.protocolKeyCombo
    case .none, .keyboard, .screenshot, .disconnect, .appLibrary, .escape, .toggleHostMute:
      nil
    }
  }

  public var singleKeyTap: UInt32? {
    switch self {
    case .escape:
      Keysym.escape
    case .custom(let shortcut) where shortcut.modifiers.isEmpty:
      shortcut.key.keysym
    default:
      nil
    }
  }
}

public enum IslandShortcutSlotCount: Int, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
  case two = 2
  case four = 4

  public var id: Int { rawValue }

  public var title: String {
    switch self {
    case .two: "2 个"
    case .four: "4 个"
    }
  }
}

public enum IslandShortcutSlot: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case topOuter
  case topInner
  case bottomInner
  case bottomOuter

  public var id: String { rawValue }

  public func displayTitle(for slotCount: IslandShortcutSlotCount) -> String {
    switch (slotCount, self) {
    case (.two, .topInner): "岛上方"
    case (.two, .bottomInner): "岛下方"
    case (_, .topOuter): "岛上方 · 外侧"
    case (_, .topInner): "岛上方 · 贴岛"
    case (_, .bottomInner): "岛下方 · 贴岛"
    case (_, .bottomOuter): "岛下方 · 外侧"
    }
  }

  public var buttonAccessibilityIdentifier: String {
    switch self {
    case .topOuter: "landscapeIslandTopOuterShortcutButton"
    case .topInner: "landscapeIslandTopShortcutButton"
    case .bottomInner: "landscapeIslandBottomShortcutButton"
    case .bottomOuter: "landscapeIslandBottomOuterShortcutButton"
    }
  }

  public var pickerAccessibilityIdentifier: String {
    switch self {
    case .topOuter: "editHostIslandTopOuterSlotPicker"
    case .topInner: "editHostIslandTopSlotPicker"
    case .bottomInner: "editHostIslandBottomSlotPicker"
    case .bottomOuter: "editHostIslandBottomOuterSlotPicker"
    }
  }

  public var diagramSlotAccessibilityIdentifier: String {
    "editHostIslandDiagramSlot_\(rawValue)"
  }
}

public struct HostIslandShortcuts: Codable, Equatable, Hashable, Sendable {
  public static let defaultTopOuterAction: IslandShortcutAction = .undo
  public static let defaultBottomOuterAction: IslandShortcutAction = .appSwitch

  public var slotCount: IslandShortcutSlotCount
  public var topSlot: IslandShortcutAction
  public var bottomSlot: IslandShortcutAction
  public var topOuterSlot: IslandShortcutAction
  public var bottomOuterSlot: IslandShortcutAction

  public static let `default` = HostIslandShortcuts()
  public static let disabled = HostIslandShortcuts(
    slotCount: .two,
    topSlot: .none,
    bottomSlot: .none,
    topOuterSlot: .none,
    bottomOuterSlot: .none
  )

  enum CodingKeys: String, CodingKey {
    case slotCount
    case topSlot
    case bottomSlot
    case topOuterSlot
    case bottomOuterSlot
  }

  public init(
    slotCount: IslandShortcutSlotCount = .two,
    topSlot: IslandShortcutAction = .copy,
    bottomSlot: IslandShortcutAction = .paste,
    topOuterSlot: IslandShortcutAction = .undo,
    bottomOuterSlot: IslandShortcutAction = .appSwitch
  ) {
    self.slotCount = slotCount
    self.topSlot = topSlot
    self.bottomSlot = bottomSlot
    self.topOuterSlot = topOuterSlot
    self.bottomOuterSlot = bottomOuterSlot
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let decodedCount = (try? container.decodeIfPresent(Int.self, forKey: .slotCount))
      .flatMap(IslandShortcutSlotCount.init(rawValue:))
    self.slotCount = decodedCount ?? .two
    self.topSlot = (try? container.decodeIfPresent(IslandShortcutAction.self, forKey: .topSlot)) ?? .copy
    self.bottomSlot = (try? container.decodeIfPresent(IslandShortcutAction.self, forKey: .bottomSlot)) ?? .paste
    self.topOuterSlot = (try? container.decodeIfPresent(IslandShortcutAction.self, forKey: .topOuterSlot)) ?? Self.defaultTopOuterAction
    self.bottomOuterSlot = (try? container.decodeIfPresent(IslandShortcutAction.self, forKey: .bottomOuterSlot)) ?? Self.defaultBottomOuterAction
  }

  public var activeSlots: [IslandShortcutSlot] {
    switch slotCount {
    case .two:
      [.topInner, .bottomInner]
    case .four:
      [.topOuter, .topInner, .bottomInner, .bottomOuter]
    }
  }

  public func action(for slot: IslandShortcutSlot) -> IslandShortcutAction {
    switch slot {
    case .topOuter: topOuterSlot
    case .topInner: topSlot
    case .bottomInner: bottomSlot
    case .bottomOuter: bottomOuterSlot
    }
  }

  public mutating func setAction(_ action: IslandShortcutAction, for slot: IslandShortcutSlot) {
    switch slot {
    case .topOuter: topOuterSlot = action
    case .topInner: topSlot = action
    case .bottomInner: bottomSlot = action
    case .bottomOuter: bottomOuterSlot = action
    }
  }

  public func updating(slot: IslandShortcutSlot, to action: IslandShortcutAction) -> HostIslandShortcuts {
    var copy = self
    copy.setAction(action, for: slot)
    return copy
  }

  public func updating(slotCount: IslandShortcutSlotCount) -> HostIslandShortcuts {
    var copy = self
    copy.slotCount = slotCount
    return copy
  }

  public var visibleActiveSlots: [IslandShortcutSlot] {
    activeSlots.filter { action(for: $0).isVisible }
  }

  public var hasAnyVisibleSlot: Bool {
    !visibleActiveSlots.isEmpty
  }
}

public enum HostQualityMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case auto
  case high
  case balanced
  case smooth
  case custom

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .auto: "自动"
    case .high: "高画质"
    case .balanced: "均衡"
    case .smooth: "流畅省流"
    case .custom: "自定义"
    }
  }

  public var shortTitle: String {
    switch self {
    case .auto: "自动"
    case .high: "高画质"
    case .balanced: "均衡"
    case .smooth: "省流"
    case .custom: "自定义"
    }
  }

  public var subtitle: String {
    switch self {
    case .auto: "启用自适应画质调节，原生分辨率与帧率"
    case .high: "固定 100% 缩放 · 20 Mbps · 60 fps"
    case .balanced: "固定 85% 缩放 · 10 Mbps · 60 fps"
    case .smooth: "固定 65% 缩放 · 4 Mbps · 30 fps"
    case .custom: "手动指定清晰度缩放、帧率与码率上限"
    }
  }
}

public enum HostQualityScaleOption: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case auto
  case native100
  case scale75
  case scale50

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .auto: "自动"
    case .native100: "100%"
    case .scale75: "75%"
    case .scale50: "50%"
    }
  }

  public var scaleValue: Double? {
    switch self {
    case .auto: nil
    case .native100: 1.0
    case .scale75: 0.75
    case .scale50: 0.50
    }
  }
}

public enum HostQualityFPSOption: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case auto
  case fps60
  case fps30

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .auto: "自动"
    case .fps60: "60 fps"
    case .fps30: "30 fps"
    }
  }

  public var fpsValue: Int? {
    switch self {
    case .auto: nil
    case .fps60: 60
    case .fps30: 30
    }
  }
}

public enum HostQualityBitrateOption: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case auto
  case mbps20
  case mbps12
  case mbps6
  case mbps3

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .auto: "自动"
    case .mbps20: "20 Mbps"
    case .mbps12: "12 Mbps"
    case .mbps6: "6 Mbps"
    case .mbps3: "3 Mbps"
    }
  }

  public var bitrateBps: Int? {
    switch self {
    case .auto: nil
    case .mbps20: 20_000_000
    case .mbps12: 12_000_000
    case .mbps6: 6_000_000
    case .mbps3: 3_000_000
    }
  }
}

public struct ResolvedHostStreamQuality: Equatable, Sendable {
  public let usesAdaptiveQuality: Bool
  public let maxBitrateBps: Int
  public let maxFPS: Int
  public let encodingScale: Double

  public init(
    usesAdaptiveQuality: Bool,
    maxBitrateBps: Int,
    maxFPS: Int,
    encodingScale: Double
  ) {
    self.usesAdaptiveQuality = usesAdaptiveQuality
    self.maxBitrateBps = maxBitrateBps
    self.maxFPS = maxFPS
    self.encodingScale = encodingScale
  }
}

public struct HostQualitySettings: Codable, Equatable, Hashable, Sendable {
  public var mode: HostQualityMode
  public var customScale: HostQualityScaleOption
  public var customFPS: HostQualityFPSOption
  public var customBitrate: HostQualityBitrateOption

  public static let `default` = HostQualitySettings()

  public init(
    mode: HostQualityMode = .auto,
    customScale: HostQualityScaleOption = .auto,
    customFPS: HostQualityFPSOption = .auto,
    customBitrate: HostQualityBitrateOption = .auto
  ) {
    self.mode = mode
    self.customScale = customScale
    self.customFPS = customFPS
    self.customBitrate = customBitrate
  }

  public func resolved(adaptiveDataSaverEnabled: Bool) -> ResolvedHostStreamQuality {
    let defaultBitrate = adaptiveDataSaverEnabled ? 8_000_000 : 20_000_000
    switch mode {
    case .auto:
      return ResolvedHostStreamQuality(
        usesAdaptiveQuality: true,
        maxBitrateBps: defaultBitrate,
        maxFPS: 60,
        encodingScale: 1.0
      )
    case .high:
      return ResolvedHostStreamQuality(
        usesAdaptiveQuality: false,
        maxBitrateBps: 20_000_000,
        maxFPS: 60,
        encodingScale: 1.0
      )
    case .balanced:
      return ResolvedHostStreamQuality(
        usesAdaptiveQuality: false,
        maxBitrateBps: 10_000_000,
        maxFPS: 60,
        encodingScale: 0.85
      )
    case .smooth:
      return ResolvedHostStreamQuality(
        usesAdaptiveQuality: false,
        maxBitrateBps: 4_000_000,
        maxFPS: 30,
        encodingScale: 0.65
      )
    case .custom:
      return ResolvedHostStreamQuality(
        usesAdaptiveQuality: false,
        maxBitrateBps: customBitrate.bitrateBps ?? defaultBitrate,
        maxFPS: customFPS.fpsValue ?? 60,
        encodingScale: customScale.scaleValue ?? 1.0
      )
    }
  }
}

@MainActor
@Observable
public final class AppSettings {
  private static let presetDefaultsKey = "defaultDisplayPreset"
  private static let interactionDefaultsKey = "defaultInteractionMode"
  private static let deviceInteractionDefaultsKey = "deviceInteractionModes"
  public static let deviceIslandShortcutsDefaultsKey = "veil.deviceIslandShortcuts"
  public static let deviceQualitySettingsDefaultsKey = "veil.deviceQualitySettings"
  private static let pointerHiddenDefaultsKey = "trackpadPointerHidden"
  private static let adaptiveDataSaverDefaultsKey = "adaptiveDataSaver"
  private static let videoScaleModeDefaultsKey = "videoScaleMode"
  private static let autoShowKeyboardDefaultsKey = "autoShowKeyboardOnTextInput"
  public static let clipboardSyncEnabledDefaultsKey = "veil.clipboardSyncEnabled"
  public static let clipboardImageAutoSyncEnabledDefaultsKey = "veil.clipboardImageAutoSyncEnabled"
  public static let naturalScrollingEnabledDefaultsKey = "veil.trackpad.naturalScrollingEnabled"
  public static let trackpadSensitivityDefaultsKey = "veil.trackpad.sensitivity"
  public static let defaultTrackpadSensitivity: Double = 1.0
  public static let trackpadSensitivityRange: ClosedRange<Double> = 0.4...2.0
  public static let trackpadSensitivityStep: Double = 0.05
  public static let preferredAudioProfileDefaultsKey = "veil.audio.preferredProfile"
  public static let audioDeliveryModeDefaultsKey = "veil.audio.deliveryMode"
  public static let muteHostAudioDefaultsKey = "veil.audio.muteHostAudio"
  public static let allowAudioMixWithOthersDefaultsKey = "veil.audio.allowMixWithOthers"

  @ObservationIgnored
  private let defaults: UserDefaults

  public var defaultDisplayPreset: DisplayPreset {
    didSet {
      defaults.set(defaultDisplayPreset.rawValue, forKey: Self.presetDefaultsKey)
    }
  }

  public var interactionMode: InteractionMode {
    didSet {
      defaults.set(interactionMode.rawValue, forKey: Self.interactionDefaultsKey)
    }
  }

  public private(set) var deviceInteractionModes: [String: InteractionMode] = [:]
  public private(set) var deviceIslandShortcuts: [String: HostIslandShortcuts] = [:]
  public private(set) var deviceQualitySettings: [String: HostQualitySettings] = [:]

  public var isTrackpadPointerHidden: Bool {
    didSet {
      defaults.set(isTrackpadPointerHidden, forKey: Self.pointerHiddenDefaultsKey)
    }
  }

  public var adaptiveDataSaver: Bool {
    didSet {
      defaults.set(adaptiveDataSaver, forKey: Self.adaptiveDataSaverDefaultsKey)
    }
  }

  public var videoScaleMode: VideoScaleMode {
    didSet {
      defaults.set(videoScaleMode.rawValue, forKey: Self.videoScaleModeDefaultsKey)
    }
  }

  public var autoShowKeyboardOnTextInput: Bool {
    didSet {
      defaults.set(autoShowKeyboardOnTextInput, forKey: Self.autoShowKeyboardDefaultsKey)
    }
  }

  public var clipboardSyncEnabled: Bool {
    didSet {
      defaults.set(clipboardSyncEnabled, forKey: Self.clipboardSyncEnabledDefaultsKey)
    }
  }

  public var isNaturalScrollingEnabled: Bool {
    didSet {
      defaults.set(isNaturalScrollingEnabled, forKey: Self.naturalScrollingEnabledDefaultsKey)
    }
  }

  public var trackpadSensitivity: Double {
    didSet {
      let clamped = Self.clampedTrackpadSensitivity(trackpadSensitivity)
      if clamped != trackpadSensitivity {
        trackpadSensitivity = clamped
        return
      }
      defaults.set(trackpadSensitivity, forKey: Self.trackpadSensitivityDefaultsKey)
    }
  }

  public static func clampedTrackpadSensitivity(_ value: Double) -> Double {
    guard value.isFinite else { return defaultTrackpadSensitivity }
    return min(max(value, trackpadSensitivityRange.lowerBound), trackpadSensitivityRange.upperBound)
  }

  public static func trackpadSensitivityLabel(for value: Double) -> String {
    let v = clampedTrackpadSensitivity(value)
    if abs(v - defaultTrackpadSensitivity) < 0.025 {
      return "1.0x（Mac 默认）"
    }
    let hundredths = Int((v * 100.0).rounded())
    let formatted = (hundredths % 10 == 0)
      ? String(format: "%.1fx", Double(hundredths) / 100.0)
      : String(format: "%.2fx", Double(hundredths) / 100.0)
    let tier: String = if v < 0.75 {
      "精细"
    } else if v < defaultTrackpadSensitivity {
      "较慢"
    } else if v <= 1.35 {
      "偏快"
    } else {
      "快速"
    }
    return "\(formatted) \(tier)"
  }

  public var preferredAudioProfile: AudioQualityPreference {
    didSet {
      defaults.set(preferredAudioProfile.rawValue, forKey: Self.preferredAudioProfileDefaultsKey)
    }
  }

  public var audioDeliveryMode: AudioDeliveryMode {
    didSet {
      defaults.set(audioDeliveryMode.storageKey, forKey: Self.audioDeliveryModeDefaultsKey)
    }
  }

  public var muteHostAudio: Bool {
    didSet {
      defaults.set(muteHostAudio, forKey: Self.muteHostAudioDefaultsKey)
    }
  }

  public var allowAudioMixWithOthers: Bool {
    didSet {
      defaults.set(allowAudioMixWithOthers, forKey: Self.allowAudioMixWithOthersDefaultsKey)
    }
  }

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults

    if let raw = defaults.string(forKey: Self.presetDefaultsKey),
       let preset = DisplayPreset(rawValue: raw)
    {
      self.defaultDisplayPreset = preset
    } else {
      self.defaultDisplayPreset = .matchScreen
    }

    if let rawMode = defaults.string(forKey: Self.interactionDefaultsKey),
       let mode = InteractionMode(rawValue: rawMode)
    {
      self.interactionMode = mode
    } else {
      self.interactionMode = .touchscreen
    }

    if let rawDict = defaults.dictionary(forKey: Self.deviceInteractionDefaultsKey) as? [String: String] {
      var parsed: [String: InteractionMode] = [:]
      for (key, value) in rawDict where !key.isEmpty {
        if let mode = InteractionMode(rawValue: value) {
          parsed[key] = mode
        }
      }
      self.deviceInteractionModes = parsed
    }

    if let data = defaults.data(forKey: Self.deviceIslandShortcutsDefaultsKey),
       let decoded = try? JSONDecoder().decode([String: HostIslandShortcuts].self, from: data)
    {
      self.deviceIslandShortcuts = decoded.filter { !$0.key.isEmpty }
    }

    if let data = defaults.data(forKey: Self.deviceQualitySettingsDefaultsKey),
       let decoded = try? JSONDecoder().decode([String: HostQualitySettings].self, from: data)
    {
      self.deviceQualitySettings = decoded.filter { !$0.key.isEmpty }
    }

    self.isTrackpadPointerHidden = defaults.bool(forKey: Self.pointerHiddenDefaultsKey)
    self.adaptiveDataSaver = defaults.bool(forKey: Self.adaptiveDataSaverDefaultsKey)

    if let rawScale = defaults.string(forKey: Self.videoScaleModeDefaultsKey),
       let scaleMode = VideoScaleMode(rawValue: rawScale)
    {
      self.videoScaleMode = scaleMode
    } else {
      self.videoScaleMode = .aspectFit
    }

    if defaults.object(forKey: Self.autoShowKeyboardDefaultsKey) != nil {
      self.autoShowKeyboardOnTextInput = defaults.bool(forKey: Self.autoShowKeyboardDefaultsKey)
    } else {
      self.autoShowKeyboardOnTextInput = true
    }

    if defaults.object(forKey: Self.clipboardSyncEnabledDefaultsKey) != nil {
      self.clipboardSyncEnabled = defaults.bool(forKey: Self.clipboardSyncEnabledDefaultsKey)
    } else {
      self.clipboardSyncEnabled = true
    }

    if defaults.object(forKey: Self.naturalScrollingEnabledDefaultsKey) != nil {
      self.isNaturalScrollingEnabled = defaults.bool(forKey: Self.naturalScrollingEnabledDefaultsKey)
    } else {
      self.isNaturalScrollingEnabled = true
    }

    if defaults.object(forKey: Self.trackpadSensitivityDefaultsKey) != nil {
      self.trackpadSensitivity = Self.clampedTrackpadSensitivity(
        defaults.double(forKey: Self.trackpadSensitivityDefaultsKey)
      )
    } else {
      self.trackpadSensitivity = Self.defaultTrackpadSensitivity
    }

    if let rawAudioProfile = defaults.string(forKey: Self.preferredAudioProfileDefaultsKey),
       let audioPref = AudioQualityPreference(rawValue: rawAudioProfile)
    {
      self.preferredAudioProfile = audioPref
    } else {
      self.preferredAudioProfile = .auto
    }

    if let rawDelivery = defaults.object(forKey: Self.audioDeliveryModeDefaultsKey) as? String,
       let mode = AudioDeliveryMode(storageKey: rawDelivery)
    {
      self.audioDeliveryMode = mode
    } else if defaults.object(forKey: Self.audioDeliveryModeDefaultsKey) != nil,
              let mode = AudioDeliveryMode(rawValue: defaults.integer(forKey: Self.audioDeliveryModeDefaultsKey))
    {
      self.audioDeliveryMode = mode
    } else {
      self.audioDeliveryMode = .qualityPriority
    }

    if defaults.object(forKey: Self.muteHostAudioDefaultsKey) != nil {
      self.muteHostAudio = defaults.bool(forKey: Self.muteHostAudioDefaultsKey)
    } else {
      self.muteHostAudio = true
    }

    if defaults.object(forKey: Self.allowAudioMixWithOthersDefaultsKey) != nil {
      self.allowAudioMixWithOthers = defaults.bool(forKey: Self.allowAudioMixWithOthersDefaultsKey)
    } else {
      self.allowAudioMixWithOthers = false
    }
  }

  public func interactionMode(for hostKey: String?) -> InteractionMode {
    guard let hostKey, !hostKey.isEmpty else { return interactionMode }
    return deviceInteractionModes[hostKey] ?? interactionMode
  }

  public func customInteractionMode(for hostKey: String) -> InteractionMode? {
    guard !hostKey.isEmpty else { return nil }
    return deviceInteractionModes[hostKey]
  }

  public func setInteractionMode(_ mode: InteractionMode, for hostKey: String?) {
    guard let hostKey, !hostKey.isEmpty else {
      interactionMode = mode
      return
    }
    deviceInteractionModes[hostKey] = mode
    persistDeviceInteractionModes()
  }

  public func clearCustomInteractionMode(for hostKey: String) {
    guard !hostKey.isEmpty, deviceInteractionModes.removeValue(forKey: hostKey) != nil else { return }
    persistDeviceInteractionModes()
  }

  public func islandShortcuts(for hostKey: String?) -> HostIslandShortcuts {
    guard let hostKey, !hostKey.isEmpty else { return .default }
    return deviceIslandShortcuts[hostKey] ?? .default
  }

  public func setIslandShortcuts(_ shortcuts: HostIslandShortcuts, for hostKey: String) {
    guard !hostKey.isEmpty else { return }
    deviceIslandShortcuts[hostKey] = shortcuts
    persistDeviceIslandShortcuts()
  }

  @discardableResult
  public func updateIslandShortcut(
    slot: IslandShortcutSlot,
    to action: IslandShortcutAction,
    for hostKey: String
  ) -> HostIslandShortcuts? {
    guard !hostKey.isEmpty else { return nil }
    let updated = islandShortcuts(for: hostKey).updating(slot: slot, to: action)
    setIslandShortcuts(updated, for: hostKey)
    return updated
  }

  public func clearIslandShortcuts(for hostKey: String) {
    guard !hostKey.isEmpty, deviceIslandShortcuts.removeValue(forKey: hostKey) != nil else { return }
    persistDeviceIslandShortcuts()
  }

  public func qualitySettings(for hostKey: String?) -> HostQualitySettings {
    guard let hostKey, !hostKey.isEmpty else { return .default }
    return deviceQualitySettings[hostKey] ?? .default
  }

  public func setQualitySettings(_ quality: HostQualitySettings, for hostKey: String) {
    guard !hostKey.isEmpty else { return }
    deviceQualitySettings[hostKey] = quality
    persistDeviceQualitySettings()
  }

  public func clearQualitySettings(for hostKey: String) {
    guard !hostKey.isEmpty, deviceQualitySettings.removeValue(forKey: hostKey) != nil else { return }
    persistDeviceQualitySettings()
  }

  public func hydrateDeviceModes(from hosts: [TrustedHost]) {
    hydrateDeviceSettings(from: hosts)
  }

  public func hydrateDeviceSettings(from hosts: [TrustedHost]) {
    var updatedModes = false
    var updatedShortcuts = false
    var updatedQuality = false
    for host in hosts {
      guard !host.hostKey.isEmpty else { continue }
      if deviceInteractionModes[host.hostKey] == nil, let hostMode = host.interactionMode {
        deviceInteractionModes[host.hostKey] = hostMode
        updatedModes = true
      }
      if deviceIslandShortcuts[host.hostKey] == nil, host.hasCustomIslandShortcuts {
        deviceIslandShortcuts[host.hostKey] = host.resolvedIslandShortcuts
        updatedShortcuts = true
      }
      if deviceQualitySettings[host.hostKey] == nil, let hostQuality = host.qualitySettings {
        deviceQualitySettings[host.hostKey] = hostQuality
        updatedQuality = true
      }
    }
    if updatedModes {
      persistDeviceInteractionModes()
    }
    if updatedShortcuts {
      persistDeviceIslandShortcuts()
    }
    if updatedQuality {
      persistDeviceQualitySettings()
    }
  }

  private func persistDeviceInteractionModes() {
    let encoded = deviceInteractionModes.mapValues(\.rawValue)
    defaults.set(encoded, forKey: Self.deviceInteractionDefaultsKey)
  }

  private func persistDeviceIslandShortcuts() {
    if let data = try? JSONEncoder().encode(deviceIslandShortcuts) {
      defaults.set(data, forKey: Self.deviceIslandShortcutsDefaultsKey)
    }
  }

  private func persistDeviceQualitySettings() {
    if let data = try? JSONEncoder().encode(deviceQualitySettings) {
      defaults.set(data, forKey: Self.deviceQualitySettingsDefaultsKey)
    }
  }
}
