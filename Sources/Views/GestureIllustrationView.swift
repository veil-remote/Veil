import PinnaceProtocol
import SwiftUI

/// Reduces real `[GestureAction]` output into visual illustration state for Settings gesture previews.
private struct GesturePreviewModel: Equatable {
  var showTrackpadPointer: Bool
  var pointerNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5)
  var pointerStyle: CursorVisualStyle = .trackpadHover
  var pointerTrail: [CGPoint] = []
  var fingerPoints: [CGPoint] = []
  var fingerTrail: [CGPoint] = []
  var touchVisualPoint: CGPoint?
  var touchVisualStyle: CursorVisualStyle = .hidden
  var isLeftPressed: Bool = false
  var clickPulseCount: Int = 0
  var contextMenuAnchor: CGPoint?
  var dragOrigin: CGPoint?
  var dragCurrent: CGPoint?
  var scrollOffsetY: CGFloat = 0
  var zoomScale: CGFloat = 1.0
  var isHapticPulsing: Bool = false

  mutating func apply(frame: GestureDemoFrame) {
    fingerPoints = frame.fingerPoints
    if frame.fingerPoints.count == 1, let pt = frame.fingerPoints.first {
      fingerTrail.append(pt)
    }

    for action in frame.actions {
      switch action {
      case .pointer(let x, let y, let buttons):
        let pt = CGPoint(x: x, y: y)
        if showTrackpadPointer {
          pointerNormalized = pt
          pointerTrail.append(pt)
        }
        if buttons.contains(.right) {
          contextMenuAnchor = pt
          clickPulseCount += 1
        } else if buttons.contains(.left) {
          if !isLeftPressed {
            clickPulseCount += 1
            dragOrigin = pt
          }
          isLeftPressed = true
          dragCurrent = pt
        } else {
          isLeftPressed = false
        }

      case .delayedPointerRelease:
        break

      case .scroll(_, _, _, let dy, let phase):
        if phase == .changed {
          scrollOffsetY += CGFloat(dy) * 140
        }

      case .magnify(_, _, let amount, let phase):
        if phase == .changed {
          zoomScale = min(max(zoomScale + CGFloat(amount), 0.75), 1.45)
        }

      case .keyCombo:
        break

      case .haptic:
        isHapticPulsing = true

      case .cursorVisual(let normalized, let style, let visible):
        switch style {
        case .touchTap, .touchDrag, .touchLongPress:
          touchVisualStyle = visible ? style : .hidden
          touchVisualPoint = visible ? normalized : nil
        case .trackpadHover, .trackpadClick, .trackpadDrag:
          pointerStyle = style
          pointerNormalized = normalized
        case .hidden:
          touchVisualStyle = .hidden
          touchVisualPoint = nil
        }
      }
    }
  }
}

/// Crisp vector macOS-style arrow cursor drawn entirely in SwiftUI.
private struct CursorArrowShape: Shape {
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + h * 0.86))
    path.addLine(to: CGPoint(x: rect.minX + w * 0.28, y: rect.minY + h * 0.65))
    path.addLine(to: CGPoint(x: rect.minX + w * 0.48, y: rect.minY + h * 0.98))
    path.addLine(to: CGPoint(x: rect.minX + w * 0.66, y: rect.minY + h * 0.90))
    path.addLine(to: CGPoint(x: rect.minX + w * 0.46, y: rect.minY + h * 0.57))
    path.addLine(to: CGPoint(x: rect.minX + w * 0.82, y: rect.minY + h * 0.56))
    path.closeSubpath()
    return path
  }
}

/// Interactive single-shot animated SwiftUI preview driven directly by real `GestureAction` frames.
public struct GestureIllustrationView: View {
  public let behavior: GestureAction.Behavior
  public let replayToken: Int

  @State private var model: GesturePreviewModel

  private let folderBlue = Color(red: 88 / 255, green: 168 / 255, blue: 250 / 255)
  private let docGray = Color(red: 170 / 255, green: 174 / 255, blue: 182 / 255)
  private let lineGray = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.14)
        : UIColor(red: 224 / 255, green: 226 / 255, blue: 232 / 255, alpha: 1)
    }
  )
  private let borderGray = VeilSurface.hairlineBorder
  private let canvasFill = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 38 / 255, green: 38 / 255, blue: 44 / 255, alpha: 1)
        : UIColor.white
    }
  )
  private let accentBlue = Color(red: 52 / 255, green: 132 / 255, blue: 245 / 255)

  public init(behavior: GestureAction.Behavior, replayToken: Int = 0) {
    self.behavior = behavior
    self.replayToken = replayToken
    self._model = State(
      initialValue: GesturePreviewModel(showTrackpadPointer: behavior.interactionMode == .trackpad)
    )
  }

  public var body: some View {
    GeometryReader { geo in
      let w = geo.size.width
      let h = geo.size.height

      ZStack(alignment: .top) {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(canvasFill)
          .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
              .stroke(borderGray, lineWidth: 1.2)
          )
          .shadow(color: .black.opacity(0.06), radius: 8, y: 3)

        VStack(spacing: 0) {
          Capsule()
            .fill(Color(uiColor: .tertiaryLabel).opacity(0.45))
            .frame(width: 26, height: 3.5)
            .padding(.top, 8)
            .padding(.bottom, 7)

          Divider().opacity(0.55)

          ZStack {
            mockContent(width: w, height: h - 22)
            actionOverlay(width: w, height: h - 22)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
      }
    }
    .task(id: "\(behavior.rawValue)-\(replayToken)") {
      var nextModel = GesturePreviewModel(showTrackpadPointer: behavior.interactionMode == .trackpad)
      model = nextModel
      let frames = GestureAction.simulateDemoFrames(for: behavior)
      for frame in frames {
        try? await Task.sleep(for: .milliseconds(frame.delayMs))
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.24)) {
          nextModel.apply(frame: frame)
          model = nextModel
        }
      }
    }
  }

  private var highlightedFolderIndex: Int? {
    let activePoint: CGPoint? = if model.showTrackpadPointer {
      model.pointerNormalized
    } else {
      model.touchVisualPoint
    }
    guard let pt = activePoint, pt.y <= 0.42 else { return nil }
    let col = min(max(Int(pt.x * 3.0), 0), 2)
    let row = pt.y < 0.24 ? 0 : 1
    return row * 3 + col
  }

  @ViewBuilder
  private func mockContent(width: CGFloat, height: CGFloat) -> some View {
    let isScrollingOnly = abs(model.scrollOffsetY) > 2 && !model.showTrackpadPointer
    VStack(spacing: 10) {
      if !isScrollingOnly {
        iconGridSection
      }
      documentLinesSection(lineCount: isScrollingOnly ? 18 : 11)
    }
    .padding(.horizontal, 12)
    .padding(.top, 12)
    .scaleEffect(model.zoomScale, anchor: .center)
    .offset(y: model.scrollOffsetY)
  }

  private var iconGridSection: some View {
    let highlighted = highlightedFolderIndex
    let isActivelyDragging = model.isLeftPressed && model.dragOrigin != nil && model.dragCurrent != nil && model.dragOrigin != model.dragCurrent

    return LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
      spacing: 8
    ) {
      ForEach(0..<6, id: \.self) { index in
        let isHighlighted = highlighted == index
        VStack(spacing: 3) {
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(isHighlighted ? accentBlue.opacity(0.16) : Color.clear)
            .frame(height: 30)
            .overlay {
              Image(systemName: index == 3 ? "doc.fill" : "folder.fill")
                .font(.system(size: 20))
                .foregroundStyle(index == 3 ? docGray : folderBlue)
                .opacity(isActivelyDragging && index == 2 ? 0.45 : 1.0)
            }
          Capsule()
            .fill(isHighlighted ? accentBlue.opacity(0.60) : accentBlue.opacity(0.20))
            .frame(width: 22, height: 2.5)
        }
      }
    }
  }

  private func documentLinesSection(lineCount: Int) -> some View {
    VStack(alignment: .leading, spacing: 6.5) {
      ForEach(0..<lineCount, id: \.self) { idx in
        let widthFactor: CGFloat = switch idx % 4 {
        case 0: 0.72
        case 1: 0.96
        case 2: 0.88
        default: 0.62
        }
        GeometryReader { lineGeo in
          Capsule()
            .fill(lineGray)
            .frame(width: lineGeo.size.width * widthFactor, height: 4.5)
        }
        .frame(height: 4.5)
      }
    }
  }

  @ViewBuilder
  private func actionOverlay(width: CGFloat, height: CGFloat) -> some View {
    let toView: (CGPoint) -> CGPoint = { norm in
      CGPoint(x: norm.x * width, y: norm.y * height)
    }

    ZStack {
      // Trail line from real pointer or single-finger motion
      if model.showTrackpadPointer, model.pointerTrail.count >= 2 {
        dashedPath(points: model.pointerTrail.map(toView))
      } else if !model.showTrackpadPointer, model.fingerTrail.count >= 2 {
        dashedPath(points: model.fingerTrail.map(toView))
      }

      // Context menu surfaced by real `.pointer(..., buttons: .right)`
      if let anchor = model.contextMenuAnchor {
        let menuCenter = CGPoint(
          x: min(max(anchor.x * width + 18, 42), width - 42),
          y: min(max(anchor.y * height + 34, 40), height - 34)
        )
        miniContextMenu(at: menuCenter)
      }

      // Drag ghost icon driven by real `.pointer(..., buttons: .left)` motion
      if let origin = model.dragOrigin, let current = model.dragCurrent, origin != current {
        Image(systemName: "folder.fill")
          .font(.system(size: 18))
          .foregroundStyle(folderBlue.opacity(0.85))
          .position(toView(current))
      }

      // Trackpad arrow pointer driven by `.pointer` / `.cursorVisual`
      if model.showTrackpadPointer {
        let ptrPt = toView(model.pointerNormalized)
        if model.clickPulseCount > 0 {
          Circle()
            .stroke(accentBlue.opacity(0.65), lineWidth: 1.6)
            .frame(width: 22, height: 22)
            .position(ptrPt)
        }
        CursorArrowShape()
          .fill(Color.black)
          .overlay(CursorArrowShape().stroke(Color.white, lineWidth: 1.2))
          .frame(width: 12, height: 16)
          .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
          .position(x: ptrPt.x + 4, y: ptrPt.y + 6)
      }

      // Finger touch point indicators
      ForEach(Array(model.fingerPoints.enumerated()), id: \.offset) { _, norm in
        let pt = toView(norm)
        ZStack {
          if model.clickPulseCount >= 2 && !model.showTrackpadPointer {
            Circle()
              .stroke(accentBlue.opacity(0.45), lineWidth: 1.5)
              .frame(width: 34, height: 34)
              .position(pt)
          }
          if model.clickPulseCount >= 1 || model.isHapticPulsing {
            Circle()
              .stroke(accentBlue.opacity(0.55), lineWidth: 1.8)
              .frame(width: 26, height: 26)
              .position(pt)
          }
          Circle()
            .fill(Color.black.opacity(0.62))
            .overlay(
              Circle().stroke(
                (model.isLeftPressed || model.touchVisualStyle == .touchLongPress || model.touchVisualStyle == .touchDrag)
                  ? accentBlue
                  : Color.white,
                lineWidth: 2
              )
            )
            .frame(width: 17, height: 17)
            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            .position(pt)
        }
      }
    }
  }

  private func dashedPath(points: [CGPoint]) -> some View {
    Path { path in
      guard let first = points.first else { return }
      path.move(to: first)
      for pt in points.dropFirst() {
        path.addLine(to: pt)
      }
    }
    .stroke(accentBlue.opacity(0.65), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [3, 3]))
  }

  private func miniContextMenu(at center: CGPoint) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Capsule().fill(accentBlue.opacity(0.7)).frame(width: 42, height: 4)
      Capsule().fill(lineGray).frame(width: 52, height: 4)
      Capsule().fill(lineGray).frame(width: 36, height: 4)
    }
    .padding(8)
    .background(canvasFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .stroke(borderGray, lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
    .position(center)
  }
}
