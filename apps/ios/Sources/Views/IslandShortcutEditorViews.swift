import PinnaceProtocol
import SwiftUI
import UIKit

// MARK: - Diagram Model (Pure & Testable)

public struct IslandShortcutDiagramSlotItem: Identifiable, Equatable, Sendable {
  public let slot: IslandShortcutSlot
  public let action: IslandShortcutAction
  public let positionLabel: String
  public let keycapText: String
  public let actionShortName: String
  public let isNone: Bool
  public let isCustom: Bool
  public let accessibilityIdentifier: String
  public let accessibilityLabel: String

  public var id: IslandShortcutSlot { slot }
}

public struct IslandShortcutDiagramModel: Equatable, Sendable {
  public let slotCount: IslandShortcutSlotCount
  public let topSlots: [IslandShortcutDiagramSlotItem]
  public let bottomSlots: [IslandShortcutDiagramSlotItem]

  public var orderedActiveSlots: [IslandShortcutDiagramSlotItem] {
    topSlots + bottomSlots
  }

  public static func resolve(
    shortcuts: HostIslandShortcuts,
    muteHostAudio: Bool = true
  ) -> IslandShortcutDiagramModel {
    func makeItem(for slot: IslandShortcutSlot) -> IslandShortcutDiagramSlotItem {
      let action = shortcuts.action(for: slot)
      let positionLabel = slot.displayTitle(for: shortcuts.slotCount)
      let isNone = !action.isVisible
      let keycapText = isNone ? "无" : action.keycapLabel(muteHostAudio: muteHostAudio)
      let shortName = action.shortName
      let a11yLabel = isNone
        ? "\(positionLabel)，不显示"
        : "\(positionLabel)，\(action.accessibilityLabel)"
      return IslandShortcutDiagramSlotItem(
        slot: slot,
        action: action,
        positionLabel: positionLabel,
        keycapText: keycapText,
        actionShortName: shortName,
        isNone: isNone,
        isCustom: action.isCustom,
        accessibilityIdentifier: slot.diagramSlotAccessibilityIdentifier,
        accessibilityLabel: a11yLabel
      )
    }

    let topList: [IslandShortcutSlot] = shortcuts.slotCount == .four
      ? [.topOuter, .topInner]
      : [.topInner]
    let bottomList: [IslandShortcutSlot] = shortcuts.slotCount == .four
      ? [.bottomInner, .bottomOuter]
      : [.bottomInner]

    return IslandShortcutDiagramModel(
      slotCount: shortcuts.slotCount,
      topSlots: topList.map(makeItem(for:)),
      bottomSlots: bottomList.map(makeItem(for:))
    )
  }
}

// MARK: - Interactive Landscape Dynamic Island Diagram

public struct IslandShortcutDiagramView: View {
  @Environment(\.colorScheme) private var colorScheme

  public let shortcuts: HostIslandShortcuts
  public let muteHostAudio: Bool
  public let onSelectSlot: (IslandShortcutSlot) -> Void

  private let bezelLaneWidth: CGFloat = 56
  private let keycapDiameter: CGFloat = 40

  public init(
    shortcuts: HostIslandShortcuts,
    muteHostAudio: Bool = true,
    onSelectSlot: @escaping (IslandShortcutSlot) -> Void
  ) {
    self.shortcuts = shortcuts
    self.muteHostAudio = muteHostAudio
    self.onSelectSlot = onSelectSlot
  }

  private var keycapFillColor: Color {
    colorScheme == .dark
      ? Color(red: 52 / 255, green: 52 / 255, blue: 58 / 255)
      : Color(red: 28 / 255, green: 28 / 255, blue: 32 / 255)
  }

  public var body: some View {
    let model = IslandShortcutDiagramModel.resolve(
      shortcuts: shortcuts,
      muteHostAudio: muteHostAudio
    )

    ZStack {
      // Right schematic desktop canvas behind slot annotation rows.
      HStack(spacing: 0) {
        Spacer().frame(width: bezelLaneWidth)
        RoundedRectangle(cornerRadius: 15, style: .continuous)
          .fill(VeilSurface.groupedSheetCardBackground)
      }
      .padding(8)

      VStack(spacing: 8) {
        ForEach(model.topSlots) { item in
          diagramSlotRow(item)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }

        dynamicIslandRow

        ForEach(model.bottomSlots) { item in
          diagramSlotRow(item)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }
      }
      .padding(8)
    }
    .background(
      RoundedRectangle(cornerRadius: 22, style: .continuous)
        .fill(VeilSurface.groupedSheetSubcardBackground)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 22, style: .continuous)
        .strokeBorder(VeilSurface.hairlineBorder, lineWidth: 0.75)
    )
    .animation(VeilMotion.control, value: shortcuts.slotCount)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editHostIslandDiagram")
  }

  private var dynamicIslandRow: some View {
    HStack(spacing: 0) {
      ZStack {
        Capsule()
          .fill(Color.black)
          .frame(width: 22, height: 64)
          .overlay(alignment: .top) {
            Circle()
              .fill(Color(white: 0.14))
              .frame(width: 5, height: 5)
              .padding(.top, 11)
          }
      }
      .frame(width: bezelLaneWidth, height: 66)

      HStack(spacing: 8) {
        Rectangle()
          .fill(VeilSurface.hairlineBorder)
          .frame(width: 8, height: 1)

        Text("灵动岛")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.tertiary)

        Spacer(minLength: 0)
      }
      .padding(.leading, 4)
      .padding(.trailing, 14)
      .frame(height: 66)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("灵动岛位置示意")
  }

  private func diagramSlotRow(_ item: IslandShortcutDiagramSlotItem) -> some View {
    let presentation = LandscapeIslandShortcutButtonPresentation.resolve(
      for: item.action,
      diameter: keycapDiameter,
      muteHostAudio: muteHostAudio
    )
    let isDisconnect = item.action == .disconnect
    let isActiveMute = item.action == .toggleHostMute && !muteHostAudio
    let keycapTextColor: Color = if isDisconnect {
      Color(red: 1.0, green: 0.33, blue: 0.29)
    } else if isActiveMute {
      Color(red: 0.42, green: 0.74, blue: 1.0)
    } else {
      .white
    }

    return Button {
      HapticFeedback.shared.impact(.light)
      onSelectSlot(item.slot)
    } label: {
      HStack(spacing: 0) {
        ZStack {
          if item.isNone {
            Circle()
              .strokeBorder(
                Color(uiColor: .tertiaryLabel),
                style: StrokeStyle(lineWidth: 1.25, dash: [4, 3])
              )
              .frame(width: keycapDiameter, height: keycapDiameter)

            Text("无")
              .font(.system(size: 12, weight: .medium, design: .rounded))
              .foregroundStyle(.secondary)
          } else {
            Circle()
              .fill(keycapFillColor)
              .frame(width: keycapDiameter, height: keycapDiameter)

            Text(presentation.label)
              .font(.system(size: presentation.fontSize, weight: .semibold, design: .rounded))
              .monospacedDigit()
              .lineLimit(1)
              .minimumScaleFactor(presentation.minimumScaleFactor)
              .allowsTightening(true)
              .foregroundStyle(keycapTextColor)
              .padding(.horizontal, presentation.label.count >= 4 ? 2 : 3)
              .frame(width: keycapDiameter, height: keycapDiameter)
          }
        }
        .frame(width: bezelLaneWidth, height: 48)

        HStack(spacing: 8) {
          Rectangle()
            .fill(VeilSurface.hairlineBorder)
            .frame(width: 8, height: 1)

          VStack(alignment: .leading, spacing: 1) {
            Text(item.actionShortName)
              .font(.system(size: 14.5, weight: .medium))
              .foregroundStyle(item.isNone ? .secondary : .primary)
              .lineLimit(1)

            Text(item.positionLabel)
              .font(.system(size: 11, weight: .regular))
              .foregroundStyle(.tertiary)
              .lineLimit(1)
          }

          Spacer(minLength: 8)

          Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(.leading, 4)
        .padding(.trailing, 14)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.veilRow)
    .accessibilityIdentifier(item.accessibilityIdentifier)
    .accessibilityLabel(item.accessibilityLabel)
  }
}

// MARK: - Unified Slot Editor Draft (Pure & Testable)

public struct IslandShortcutSlotEditorDraft: Equatable, Sendable {
  public var modifiers: CustomShortcutModifiers
  public var key: CustomShortcutKey
  public var customName: String

  public init(
    modifiers: CustomShortcutModifiers = [.command],
    key: CustomShortcutKey = .w,
    customName: String = ""
  ) {
    self.modifiers = modifiers
    self.key = key
    self.customName = customName
  }

  public init(action: IslandShortcutAction) {
    switch action {
    case .custom(let shortcut):
      self.modifiers = shortcut.modifiers
      self.key = shortcut.key
      self.customName = shortcut.normalizedCustomName
    case .copy:
      self.modifiers = [.command]
      self.key = .c
      self.customName = ""
    case .paste:
      self.modifiers = [.command]
      self.key = .v
      self.customName = ""
    case .undo:
      self.modifiers = [.command]
      self.key = .z
      self.customName = ""
    case .appSwitch:
      self.modifiers = [.command]
      self.key = .tab
      self.customName = ""
    case .spotlight:
      self.modifiers = [.command]
      self.key = .space
      self.customName = ""
    case .escape:
      self.modifiers = []
      self.key = .escape
      self.customName = ""
    default:
      self.modifiers = [.command]
      self.key = .w
      self.customName = ""
    }
  }

  public mutating func toggleModifier(_ modifier: CustomShortcutModifiers) {
    if modifiers.contains(modifier) {
      modifiers.remove(modifier)
    } else {
      modifiers.insert(modifier)
    }
  }

  public var customShortcut: CustomMacShortcut {
    CustomMacShortcut(
      modifiers: modifiers,
      key: key,
      customName: customName.trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }
}

// MARK: - Unified Slot Editor Sheet

public struct IslandShortcutSlotEditorSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  public let slot: IslandShortcutSlot
  public let slotCount: IslandShortcutSlotCount
  public let currentAction: IslandShortcutAction
  public let muteHostAudio: Bool
  public let onSave: (IslandShortcutAction) -> Void

  @State private var draft: IslandShortcutSlotEditorDraft
  @State private var selectedCategory: CustomShortcutKeyCategory

  public init(
    slot: IslandShortcutSlot,
    slotCount: IslandShortcutSlotCount,
    currentAction: IslandShortcutAction,
    muteHostAudio: Bool = true,
    onSave: @escaping (IslandShortcutAction) -> Void
  ) {
    self.slot = slot
    self.slotCount = slotCount
    self.currentAction = currentAction
    self.muteHostAudio = muteHostAudio
    self.onSave = onSave
    let initialDraft = IslandShortcutSlotEditorDraft(action: currentAction)
    self._draft = State(initialValue: initialDraft)
    self._selectedCategory = State(initialValue: initialDraft.key.category)
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var previewFillColor: Color {
    colorScheme == .dark
      ? Color(red: 52 / 255, green: 52 / 255, blue: 58 / 255)
      : Color(red: 28 / 255, green: 28 / 255, blue: 32 / 255)
  }

  public var body: some View {
    VStack(spacing: 0) {
      headerBar

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 18) {
          previewSection
          customComboSection
          presetsSection
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 28)
        .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
        .frame(maxWidth: .infinity)
      }
      .veilCrispSheetScrollView()
    }
    .veilSolidGroupedSheetCanvas()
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
        .accessibilityIdentifier("islandShortcutEditorCancelButton")

        Spacer()

        Text(slot.displayTitle(for: slotCount))
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)

        Spacer()

        Button {
          saveCustomShortcut()
        } label: {
          if #available(iOS 26.0, *) {
            Image(systemName: "checkmark")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(Color.white)
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true, tint: Color.accentColor)
          } else {
            Image(systemName: "checkmark")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(Color.white)
              .frame(width: 36, height: 36)
              .background(Circle().fill(Color.accentColor))
          }
        }
        .buttonStyle(.veilCompactIcon)
        .accessibilityLabel("保存自定义快捷键")
        .accessibilityIdentifier("islandShortcutEditorHeaderSaveButton")
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, isCompactLandscape ? 6 : 10)
    .background(VeilSurface.groupedSheetBackground)
  }

  // MARK: - Preview Section

  private var previewSection: some View {
    let shortcut = draft.customShortcut
    let basePresentation = LandscapeIslandShortcutButtonPresentation.resolve(
      for: .custom(shortcut),
      diameter: 42,
      muteHostAudio: muteHostAudio
    )
    let previewFontSize = min(17, basePresentation.fontSize * 1.15)

    return HStack(spacing: 14) {
      ZStack {
        Circle()
          .fill(previewFillColor)
          .frame(width: 48, height: 48)

        Text(basePresentation.label)
          .font(.system(size: previewFontSize, weight: .semibold, design: .rounded))
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.62)
          .allowsTightening(true)
          .foregroundStyle(.white)
          .padding(.horizontal, basePresentation.label.count >= 4 ? 2 : 4)
          .frame(width: 48, height: 48)
      }
      .animation(VeilMotion.control, value: shortcut.keycapLabel)

      VStack(alignment: .leading, spacing: 3) {
        Text(shortcut.displayTitle)
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)

        Text(shortcut.modifiers.isEmpty ? "单键触发" : "组合快捷键")
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
      }

      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 14)
    .background(
      VeilSurface.groupedSheetCardBackground,
      in: RoundedRectangle(cornerRadius: 20, style: .continuous)
    )
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("customShortcutPreviewCard")
  }

  // MARK: - Custom Combo Section

  private var customComboSection: some View {
    let shortcut = draft.customShortcut
    let gridColumns: [GridItem] = selectedCategory == .editingAndNavigation
      ? [GridItem(.adaptive(minimum: 74), spacing: 8)]
      : [GridItem(.adaptive(minimum: 46), spacing: 8)]

    return VStack(alignment: .leading, spacing: 6) {
      Text("自定义快捷键组合")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        // Modifiers
        VStack(alignment: .leading, spacing: 10) {
          Text("修饰键（可多选或全不选）")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)

          HStack(spacing: 8) {
            ForEach(CustomShortcutModifiers.orderedOptions, id: \.symbol) { option in
              let isSelected = draft.modifiers.contains(option.modifier)
              Button {
                HapticFeedback.shared.impact(.light)
                withAnimation(VeilMotion.control) {
                  draft.toggleModifier(option.modifier)
                }
              } label: {
                VStack(spacing: 2) {
                  Text(option.symbol)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                  Text(option.name)
                    .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                  isSelected ? Color.accentColor : VeilSurface.groupedSheetSubcardBackground,
                  in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
              }
              .buttonStyle(.veilControl)
              .accessibilityLabel("\(option.accessibilityLabel) 修饰键")
              .accessibilityAddTraits(isSelected ? .isSelected : [])
              .accessibilityIdentifier("customShortcutModifier_\(option.name)")
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)

        Divider().padding(.leading, 16)

        // Key Picker
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text("主按键")
              .font(.system(size: 15))
              .foregroundStyle(.primary)
            Spacer()
            Text(draft.key.pickerTitle)
              .font(.system(size: 14, weight: .semibold, design: .rounded))
              .foregroundStyle(Color.accentColor)
          }

          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(CustomShortcutKeyCategory.allCases) { category in
                let isActive = selectedCategory == category
                Button {
                  HapticFeedback.shared.impact(.light)
                  withAnimation(VeilMotion.control) {
                    selectedCategory = category
                  }
                } label: {
                  Text(category.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isActive ? Color.white : Color.secondary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(
                      isActive ? Color.accentColor : VeilSurface.groupedSheetSubcardBackground,
                      in: Capsule()
                    )
                }
                .buttonStyle(.veilControl)
                .accessibilityIdentifier("customShortcutCategory_\(category.rawValue)")
              }
            }
          }

          LazyVGrid(columns: gridColumns, spacing: 8) {
            ForEach(selectedCategory.keys) { candidateKey in
              let isSelected = draft.key == candidateKey
              Button {
                HapticFeedback.shared.impact(.light)
                withAnimation(VeilMotion.control) {
                  draft.key = candidateKey
                }
              } label: {
                Text(candidateKey.compactGridTitle)
                  .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                  .monospacedDigit()
                  .lineLimit(1)
                  .minimumScaleFactor(0.75)
                  .foregroundStyle(isSelected ? Color.white : Color.primary)
                  .frame(maxWidth: .infinity)
                  .frame(height: 36)
                  .padding(.horizontal, 4)
                  .background(
                    isSelected ? Color.accentColor : VeilSurface.groupedSheetSubcardBackground,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                  )
              }
              .buttonStyle(.veilTile)
              .accessibilityLabel(candidateKey.pickerTitle)
              .accessibilityAddTraits(isSelected ? .isSelected : [])
              .accessibilityIdentifier("customShortcutKey_\(candidateKey.rawValue)")
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)

        Divider().padding(.leading, 16)

        // Optional Name Input
        HStack(spacing: 12) {
          Text("名称")
            .font(.system(size: 16))
            .foregroundStyle(.primary)

          TextField("选填，如「关闭标签页」", text: $draft.customName)
            .font(.system(size: 15.5))
            .multilineTextAlignment(.trailing)
            .submitLabel(.done)
            .foregroundStyle(.primary)
            .accessibilityIdentifier("customShortcutNameField")

          if !draft.customName.isEmpty {
            Button {
              withAnimation(VeilMotion.clearButton) {
                draft.customName = ""
              }
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.tertiary)
            }
            .buttonStyle(.veilCompactIcon)
            .accessibilityLabel("清除名称")
          }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        Divider().padding(.leading, 16)

        // Save Custom Button
        Button {
          saveCustomShortcut()
        } label: {
          Text("保存自定义组合（\(shortcut.keycapLabel)）")
            .font(.system(size: 15.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
              Color.accentColor,
              in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
        .buttonStyle(.veilControl)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityIdentifier("customShortcutSaveButton")
      }
      .background(
        VeilSurface.groupedSheetCardBackground,
        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
      )
    }
  }

  // MARK: - Presets Section

  private var presetsSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("快捷预设")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        ForEach(Array(IslandShortcutAction.presetCases.enumerated()), id: \.element.id) { index, preset in
          let isSelected = preset == currentAction
          Button {
            HapticFeedback.shared.impact(.light)
            onSave(preset)
            dismiss()
          } label: {
            HStack(spacing: 12) {
              Text(preset.isVisible ? preset.keycapLabel(muteHostAudio: muteHostAudio) : "无")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle(preset.isVisible ? Color.primary : Color.secondary)
                .frame(width: 44, height: 28)
                .background(
                  VeilSurface.groupedSheetSubcardBackground,
                  in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

              Text(preset.title)
                .font(.system(size: 15.5))
                .foregroundStyle(.primary)

              Spacer(minLength: 8)

              if isSelected {
                Image(systemName: "checkmark")
                  .font(.system(size: 14, weight: .semibold))
                  .foregroundStyle(Color.accentColor)
              }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
          }
          .buttonStyle(.veilRow)
          .accessibilityIdentifier("islandShortcutPreset_\(preset.id)")

          if index + 1 < IslandShortcutAction.presetCases.count {
            Divider().padding(.leading, 72)
          }
        }
      }
      .background(
        VeilSurface.groupedSheetCardBackground,
        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
      )
    }
  }

  private func saveCustomShortcut() {
    HapticFeedback.shared.impact(.light)
    onSave(.custom(draft.customShortcut))
    dismiss()
  }
}
