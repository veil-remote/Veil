import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Main-actor hook allowing floating HUD controls (such as Control Center)
/// to request a live-frame screenshot capture from the active `SessionContainerView`.
@MainActor
public final class ScreenshotShareCoordinator {
  public static let shared = ScreenshotShareCoordinator()

  public var onRequestCapture: (@MainActor () -> Void)?

  private init() {}

  public func requestCapture() {
    onRequestCapture?()
  }

  public func clearHandler() {
    onRequestCapture = nil
  }
}

/// Payload handed to `SessionContainerView` to launch the screenshot annotate & share sheet.
public struct ScreenshotAnnotateSession: Identifiable {
  public let id = UUID()
  public let image: UIImage

  public init(image: UIImage) {
    self.image = image
  }
}

public enum ScreenshotAnnotationTool: String, CaseIterable, Identifiable, Sendable {
  case redBox
  case yellowHighlighter

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .redBox: "红框"
    case .yellowHighlighter: "荧光笔"
    }
  }

  public var symbolName: String {
    switch self {
    case .redBox: "rectangle.dashed"
    case .yellowHighlighter: "highlighter"
    }
  }
}

/// Annotation stroke stored in normalized `[0, 1] × [0, 1]` coordinates relative to the full original screenshot
/// so non-destructive crop/uncrop and layout rotation preserve exact placement.
public struct ScreenshotAnnotationStroke: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let tool: ScreenshotAnnotationTool
  public var points: [CGPoint]

  public init(id: UUID = UUID(), tool: ScreenshotAnnotationTool, points: [CGPoint]) {
    self.id = id
    self.tool = tool
    self.points = points
  }

  public var normalizedBoundingRect: CGRect {
    guard let first = points.first else { return .null }
    var minX = first.x
    var maxX = first.x
    var minY = first.y
    var maxY = first.y
    for pt in points.dropFirst() {
      minX = min(minX, pt.x)
      maxX = max(maxX, pt.x)
      minY = min(minY, pt.y)
      maxY = max(maxY, pt.y)
    }
    return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
  }
}

public enum ScreenshotAnnotationRenderer {
  public static let fullImageNormalizedRect = CGRect(x: 0, y: 0, width: 1, height: 1)

  public static func clampedNormalizedRect(_ rect: CGRect) -> CGRect {
    let minX = min(max(rect.minX, 0), 0.96)
    let minY = min(max(rect.minY, 0), 0.96)
    let maxX = max(min(rect.maxX, 1), minX + 0.04)
    let maxY = max(min(rect.maxY, 1), minY + 0.04)
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  public static func isCropped(_ rect: CGRect) -> Bool {
    rect.minX > 0.005 || rect.minY > 0.005 || rect.width < 0.99 || rect.height < 0.99
  }

  public static func normalizedUpImage(_ image: UIImage) -> UIImage {
    guard image.imageOrientation != .up else { return image }
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
    return renderer.image { _ in
      image.draw(in: CGRect(origin: .zero, size: image.size))
    }
  }

  public static func croppedPreviewImage(from sourceImage: UIImage, cropRect: CGRect) -> UIImage {
    let clampedCrop = clampedNormalizedRect(cropRect)
    guard isCropped(clampedCrop) else { return sourceImage }
    let upright = normalizedUpImage(sourceImage)
    guard let cgImage = upright.cgImage else { return sourceImage }

    let pixelWidth = CGFloat(cgImage.width)
    let pixelHeight = CGFloat(cgImage.height)
    let cropPixelRect = CGRect(
      x: floor(clampedCrop.minX * pixelWidth),
      y: floor(clampedCrop.minY * pixelHeight),
      width: max(2, floor(clampedCrop.width * pixelWidth)),
      height: max(2, floor(clampedCrop.height * pixelHeight))
    ).intersection(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

    guard !cropPixelRect.isNull, let croppedCG = cgImage.cropping(to: cropPixelRect) else {
      return sourceImage
    }
    return UIImage(cgImage: croppedCG, scale: upright.scale, orientation: .up)
  }

  public static func renderAnnotatedPNG(
    sourceImage: UIImage,
    cropRect: CGRect,
    strokes: [ScreenshotAnnotationStroke],
    maxPixelDimension: CGFloat = 2560
  ) -> (image: UIImage, pngData: Data)? {
    let baseImage = croppedPreviewImage(from: sourceImage, cropRect: cropRect)
    let rawPixelW = max(2, baseImage.size.width * baseImage.scale)
    let rawPixelH = max(2, baseImage.size.height * baseImage.scale)
    let longestEdge = max(rawPixelW, rawPixelH)
    let downscale = longestEdge > maxPixelDimension ? (maxPixelDimension / longestEdge) : 1.0
    let outputSize = CGSize(
      width: max(2, (rawPixelW * downscale).rounded()),
      height: max(2, (rawPixelH * downscale).rounded())
    )

    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)

    let clampedCrop = clampedNormalizedRect(cropRect)
    let mapPoint: (CGPoint) -> CGPoint = { norm in
      let localX = (norm.x - clampedCrop.minX) / max(0.001, clampedCrop.width)
      let localY = (norm.y - clampedCrop.minY) / max(0.001, clampedCrop.height)
      return CGPoint(x: localX * outputSize.width, y: localY * outputSize.height)
    }

    let minOutputSide = min(outputSize.width, outputSize.height)
    let renderedImage = renderer.image { ctx in
      let cg = ctx.cgContext
      baseImage.draw(in: CGRect(origin: .zero, size: outputSize))

      let highlighters = strokes.filter { $0.tool == .yellowHighlighter }
      for stroke in highlighters where !stroke.points.isEmpty {
        let pts = stroke.points.map(mapPoint)
        let path = smoothBezierPath(points: pts)
        cg.saveGState()
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.setLineWidth(max(14, minOutputSide * 0.032))
        cg.setStrokeColor(UIColor(red: 1.0, green: 0.86, blue: 0.16, alpha: 0.44).cgColor)
        cg.addPath(path.cgPath)
        cg.strokePath()
        cg.restoreGState()
      }

      let boxes = strokes.filter { $0.tool == .redBox }
      let boxStrokeWidth = max(4.0, minOutputSide * 0.0085)
      let boxCornerRadius = max(6.0, minOutputSide * 0.012)
      for stroke in boxes where stroke.points.count >= 2 {
        let p0 = mapPoint(stroke.points[0])
        let p1 = mapPoint(stroke.points[stroke.points.count - 1])
        let rect = CGRect(
          x: min(p0.x, p1.x),
          y: min(p0.y, p1.y),
          width: abs(p1.x - p0.x),
          height: abs(p1.y - p0.y)
        )
        guard rect.width >= 2, rect.height >= 2 else { continue }
        let rounded = UIBezierPath(roundedRect: rect, cornerRadius: min(boxCornerRadius, min(rect.width, rect.height) * 0.35))

        cg.saveGState()
        cg.setFillColor(UIColor(red: 1.0, green: 0.25, blue: 0.22, alpha: 0.05).cgColor)
        cg.addPath(rounded.cgPath)
        cg.fillPath()

        cg.setLineWidth(boxStrokeWidth + 2.0)
        cg.setStrokeColor(UIColor.black.withAlphaComponent(0.34).cgColor)
        cg.addPath(rounded.cgPath)
        cg.strokePath()

        cg.setLineWidth(boxStrokeWidth)
        cg.setStrokeColor(UIColor(red: 1.0, green: 0.25, blue: 0.22, alpha: 1.0).cgColor)
        cg.addPath(rounded.cgPath)
        cg.strokePath()
        cg.restoreGState()
      }
    }

    guard let pngData = renderedImage.pngData() else { return nil }
    return (renderedImage, pngData)
  }

  private static func smoothBezierPath(points: [CGPoint]) -> UIBezierPath {
    let path = UIBezierPath()
    guard let first = points.first else { return path }
    if points.count == 1 {
      path.move(to: first)
      path.addLine(to: CGPoint(x: first.x + 0.5, y: first.y + 0.5))
      return path
    }
    path.move(to: first)
    if points.count == 2 {
      path.addLine(to: points[1])
      return path
    }
    for idx in 1..<points.count {
      let prev = points[idx - 1]
      let curr = points[idx]
      let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
      path.addQuadCurve(to: mid, controlPoint: prev)
    }
    if let last = points.last {
      path.addLine(to: last)
    }
    return path
  }
}

private struct PNGImageExportDocument: FileDocument, Sendable {
  static let readableContentTypes: [UTType] = [.png]

  var pngData: Data

  init(pngData: Data) {
    self.pngData = pngData
  }

  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.pngData = data
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: pngData)
  }
}

private struct RenderedSharePayload: Identifiable {
  let id = UUID()
  let image: UIImage
}

/// Interactive pure-black screenshot markup and sharing sheet.
/// Supports rectangle boxing, yellow freehand highlighter, non-destructive crop-to-selection,
/// undo/clear, pasteboard copy, PNG file saving, and native system share sheet.
public struct ScreenshotAnnotateShareView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  public let image: UIImage

  @State private var selectedTool: ScreenshotAnnotationTool = .redBox
  @State private var strokes: [ScreenshotAnnotationStroke] = []
  @State private var activeStroke: ScreenshotAnnotationStroke? = nil
  @State private var cropNormalizedRect: CGRect = ScreenshotAnnotationRenderer.fullImageNormalizedRect
  @State private var feedbackBanner: (message: String, isError: Bool)? = nil
  @State private var feedbackDismissTask: Task<Void, Never>? = nil
  @State private var activeSharePayload: RenderedSharePayload? = nil
  @State private var exportDocument: PNGImageExportDocument? = nil
  @State private var exportFileName: String = "Veil-Screenshot.png"
  @State private var isExportingPNG: Bool = false

  public init(image: UIImage) {
    self.image = image
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var isCropped: Bool {
    ScreenshotAnnotationRenderer.isCropped(cropNormalizedRect)
  }

  private var displayPreviewImage: UIImage {
    ScreenshotAnnotationRenderer.croppedPreviewImage(from: image, cropRect: cropNormalizedRect)
  }

  private var candidateCropTargetRect: CGRect? {
    if let lastBox = strokes.last(where: { $0.tool == .redBox }) {
      let boxRect = lastBox.normalizedBoundingRect
      if boxRect.width >= 0.04, boxRect.height >= 0.04 {
        return paddedNormalizedCropRect(from: boxRect)
      }
    }
    var unionRect = CGRect.null
    for stroke in strokes {
      let rect = stroke.normalizedBoundingRect
      guard !rect.isNull else { continue }
      unionRect = unionRect.isNull ? rect : unionRect.union(rect)
    }
    guard !unionRect.isNull, unionRect.width >= 0.04 || unionRect.height >= 0.04 else {
      return nil
    }
    return paddedNormalizedCropRect(from: unionRect)
  }

  private var canToggleCrop: Bool {
    isCropped || candidateCropTargetRect != nil
  }

  private var allDisplayedStrokes: [ScreenshotAnnotationStroke] {
    if let activeStroke {
      return strokes + [activeStroke]
    }
    return strokes
  }

  public var body: some View {
    VStack(spacing: 0) {
      topHeaderBar

      if isCompactLandscape {
        HStack(spacing: 14) {
          annotationCanvas
            .frame(maxWidth: .infinity, maxHeight: .infinity)

          VStack(spacing: 12) {
            markupToolbar
            if let feedbackBanner {
              feedbackBannerView(feedbackBanner)
            }
            actionButtonsRow
          }
          .frame(width: 318)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
      } else {
        VStack(spacing: 12) {
          annotationCanvas
            .frame(maxWidth: .infinity, maxHeight: .infinity)

          markupToolbar
          if let feedbackBanner {
            feedbackBannerView(feedbackBanner)
          }
          actionButtonsRow
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
      }
    }
    .background(Color.black.ignoresSafeArea())
    .preferredColorScheme(.dark)
    .animation(VeilMotion.control, value: feedbackBanner?.message)
    .animation(VeilMotion.control, value: isCropped)
    .animation(VeilMotion.dismiss, value: strokes.isEmpty && activeStroke == nil)
    .sheet(item: $activeSharePayload) { payload in
      ActivityShareSheetRepresentable(activityItems: [payload.image])
        .ignoresSafeArea()
    }
    .fileExporter(
      isPresented: $isExportingPNG,
      document: exportDocument,
      contentType: .png,
      defaultFilename: exportFileName
    ) { result in
      exportDocument = nil
      switch result {
      case .success:
        showFeedback("已保存截屏图片", isError: false)
      case .failure(let error):
        if (error as? CocoaError)?.code == .userCancelled {
          return
        }
        showFeedback("保存图片失败，请重试", isError: true)
      }
    }
    .onAppear {
      HapticFeedback.shared.prepare()
    }
    .onDisappear {
      feedbackDismissTask?.cancel()
      feedbackDismissTask = nil
    }
  }

  private var topHeaderBar: some View {
    SystemGlassContainer(spacing: 10) {
      ZStack {
        Text("截屏圈选")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.white)

        HStack(spacing: 10) {
          Button {
            HapticFeedback.shared.impact(.light)
            dismiss()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(.white)
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true)
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("关闭")
          .accessibilityIdentifier("annotateCloseButton")

          Spacer()

          Button {
            HapticFeedback.shared.impact(.light)
            withAnimation(VeilMotion.control) {
              _ = strokes.popLast()
            }
          } label: {
            Image(systemName: "arrow.uturn.backward")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(strokes.isEmpty ? Color.white.opacity(0.32) : Color.white)
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true)
          }
          .buttonStyle(.veilCompactIcon)
          .disabled(strokes.isEmpty)
          .accessibilityLabel("撤销")
          .accessibilityIdentifier("annotateUndoButton")

          Button {
            HapticFeedback.shared.impact(.light)
            withAnimation(VeilMotion.control) {
              strokes.removeAll()
              activeStroke = nil
              cropNormalizedRect = ScreenshotAnnotationRenderer.fullImageNormalizedRect
            }
          } label: {
            Image(systemName: "trash")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle((strokes.isEmpty && !isCropped) ? Color.white.opacity(0.32) : Color.white)
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true)
          }
          .buttonStyle(.veilCompactIcon)
          .disabled(strokes.isEmpty && !isCropped)
          .accessibilityLabel("清除标注")
          .accessibilityIdentifier("annotateClearButton")
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, 10)
  }

  private var annotationCanvas: some View {
    let preview = displayPreviewImage

    return GeometryReader { geo in
      let fittedRect = AVMakeRect(
        aspectRatio: preview.size,
        insideRect: CGRect(origin: .zero, size: geo.size)
      )

      ZStack {
        Color(white: 0.05)

        if fittedRect.width > 4, fittedRect.height > 4 {
          Image(uiImage: preview)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: fittedRect.width, height: fittedRect.height)
            .overlay {
              annotationOverlayCanvas(imageSize: fittedRect.size)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
            )
            .position(x: fittedRect.midX, y: fittedRect.midY)
            .gesture(
              DragGesture(minimumDistance: 0)
                .onChanged { value in
                  handleCanvasDragChanged(location: value.location, imageRect: fittedRect)
                }
                .onEnded { value in
                  handleCanvasDragEnded(location: value.location, imageRect: fittedRect)
                }
            )
        }

        if strokes.isEmpty && activeStroke == nil {
          VStack {
            Spacer()
            Text("拖动画面圈选红框或涂鸦高亮")
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.88))
              .padding(.horizontal, 12)
              .padding(.vertical, 6)
              .background(Color.black.opacity(0.72), in: Capsule())
              .padding(.bottom, 14)
          }
          .allowsHitTesting(false)
          .transition(.opacity)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    .accessibilityIdentifier("annotateDrawingCanvas")
  }

  private func annotationOverlayCanvas(imageSize: CGSize) -> some View {
    Canvas { context, size in
      let minSide = min(size.width, size.height)
      let crop = cropNormalizedRect
      let mapToCanvas: (CGPoint) -> CGPoint = { norm in
        let lx = (norm.x - crop.minX) / max(0.001, crop.width)
        let ly = (norm.y - crop.minY) / max(0.001, crop.height)
        return CGPoint(x: lx * size.width, y: ly * size.height)
      }

      for stroke in allDisplayedStrokes where stroke.tool == .yellowHighlighter && !stroke.points.isEmpty {
        let pts = stroke.points.map(mapToCanvas)
        var path = Path()
        if pts.count == 1 {
          path.move(to: pts[0])
          path.addLine(to: CGPoint(x: pts[0].x + 0.5, y: pts[0].y + 0.5))
        } else {
          path.move(to: pts[0])
          for idx in 1..<pts.count {
            let prev = pts[idx - 1]
            let curr = pts[idx]
            let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
            path.addQuadCurve(to: mid, control: prev)
          }
          if let last = pts.last {
            path.addLine(to: last)
          }
        }
        context.stroke(
          path,
          with: .color(Color(red: 1.0, green: 0.86, blue: 0.16).opacity(0.46)),
          style: StrokeStyle(lineWidth: max(12, minSide * 0.036), lineCap: .round, lineJoin: .round)
        )
      }

      let boxLineWidth = max(2.8, minSide * 0.009)
      let boxRadius = max(5.0, minSide * 0.014)
      for stroke in allDisplayedStrokes where stroke.tool == .redBox && stroke.points.count >= 2 {
        let p0 = mapToCanvas(stroke.points[0])
        let p1 = mapToCanvas(stroke.points[stroke.points.count - 1])
        let rect = CGRect(
          x: min(p0.x, p1.x),
          y: min(p0.y, p1.y),
          width: abs(p1.x - p0.x),
          height: abs(p1.y - p0.y)
        )
        guard rect.width >= 2, rect.height >= 2 else { continue }
        let radius = min(boxRadius, min(rect.width, rect.height) * 0.35)
        let rounded = Path(roundedRect: rect, cornerRadius: radius)

        context.fill(rounded, with: .color(Color(red: 1.0, green: 0.25, blue: 0.22).opacity(0.06)))
        context.stroke(
          rounded,
          with: .color(Color.black.opacity(0.36)),
          lineWidth: boxLineWidth + 1.8
        )
        context.stroke(
          rounded,
          with: .color(Color(red: 1.0, green: 0.25, blue: 0.22)),
          lineWidth: boxLineWidth
        )
      }
    }
    .frame(width: imageSize.width, height: imageSize.height)
    .allowsHitTesting(false)
  }

  private var markupToolbar: some View {
    HStack(spacing: 8) {
      toolPillButton(.redBox, dotColor: Color(red: 1.0, green: 0.25, blue: 0.22))
      toolPillButton(.yellowHighlighter, dotColor: Color(red: 1.0, green: 0.86, blue: 0.16))

      Spacer(minLength: 4)

      Button {
        HapticFeedback.shared.impact(.light)
        withAnimation(VeilMotion.control) {
          if isCropped {
            cropNormalizedRect = ScreenshotAnnotationRenderer.fullImageNormalizedRect
          } else if let target = candidateCropTargetRect {
            cropNormalizedRect = target
          }
        }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: isCropped ? "arrow.up.left.and.arrow.down.right" : "crop")
            .font(.system(size: 12.5, weight: .semibold))
          Text(isCropped ? "还原全图" : "裁剪到圈选")
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
        }
        .foregroundStyle(canToggleCrop ? (isCropped ? Color.black : Color.white) : Color.white.opacity(0.35))
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(
          isCropped ? Color.white : Color.white.opacity(canToggleCrop ? 0.12 : 0.06),
          in: Capsule()
        )
      }
      .buttonStyle(.veilControl)
      .disabled(!canToggleCrop)
      .accessibilityIdentifier("annotateCropToggleButton")
    }
  }

  private func toolPillButton(_ tool: ScreenshotAnnotationTool, dotColor: Color) -> some View {
    let isSelected = selectedTool == tool
    return Button {
      HapticFeedback.shared.impact(.light)
      withAnimation(VeilMotion.control) {
        selectedTool = tool
      }
    } label: {
      HStack(spacing: 6) {
        Circle()
          .fill(dotColor)
          .frame(width: 8, height: 8)
        Image(systemName: tool.symbolName)
          .font(.system(size: 12.5, weight: .semibold))
        Text(tool.title)
          .font(.system(size: 13, weight: .semibold))
          .lineLimit(1)
      }
      .foregroundStyle(isSelected ? Color.black : Color.white)
      .padding(.horizontal, 12)
      .frame(height: 36)
      .background(
        isSelected ? Color.white : Color.white.opacity(0.12),
        in: Capsule()
      )
    }
    .buttonStyle(.veilControl)
    .accessibilityIdentifier("annotateTool_\(tool.rawValue)")
  }

  private func feedbackBannerView(_ banner: (message: String, isError: Bool)) -> some View {
    HStack(spacing: 8) {
      Image(systemName: banner.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
        .font(.system(size: 13))
        .foregroundStyle(banner.isError ? Color(red: 1.0, green: 0.45, blue: 0.38) : VeilSurface.onlineGreen)

      Text(banner.message)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.92))
        .lineLimit(2)

      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .transition(.opacity)
  }

  private var actionButtonsRow: some View {
    HStack(spacing: 10) {
      Button {
        HapticFeedback.shared.impact(.light)
        copyAnnotatedImageToPasteboard()
      } label: {
        Label("复制", systemImage: "doc.on.doc")
          .font(.system(size: 15, weight: .semibold))
          .lineLimit(1)
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .frame(height: 46)
          .background(Color.white.opacity(0.14), in: Capsule())
      }
      .buttonStyle(.veilControl)
      .accessibilityLabel("复制图片")
      .accessibilityIdentifier("annotateCopyImageButton")

      Button {
        HapticFeedback.shared.impact(.light)
        saveAnnotatedImageToFiles()
      } label: {
        Label("保存", systemImage: "square.and.arrow.down")
          .font(.system(size: 15, weight: .semibold))
          .lineLimit(1)
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .frame(height: 46)
          .background(Color.white.opacity(0.14), in: Capsule())
      }
      .buttonStyle(.veilControl)
      .accessibilityLabel("保存图片")
      .accessibilityIdentifier("annotateSaveImageButton")

      Button {
        HapticFeedback.shared.impact(.medium)
        shareViaSystemSheet()
      } label: {
        Label("分享", systemImage: "square.and.arrow.up")
          .font(.system(size: 15, weight: .semibold))
          .lineLimit(1)
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .frame(height: 46)
          .background(Color.accentColor, in: Capsule())
      }
      .buttonStyle(.veilControl)
      .accessibilityLabel("系统分享")
      .accessibilityIdentifier("annotateSystemShareButton")
    }
  }

  // MARK: - Drawing & Export

  private func normalizedOriginalPoint(for locationInImage: CGPoint, imageRect: CGRect) -> CGPoint {
    let localX = min(max(locationInImage.x / max(1, imageRect.width), 0), 1)
    let localY = min(max(locationInImage.y / max(1, imageRect.height), 0), 1)
    return CGPoint(
      x: cropNormalizedRect.minX + localX * cropNormalizedRect.width,
      y: cropNormalizedRect.minY + localY * cropNormalizedRect.height
    )
  }

  private func handleCanvasDragChanged(location: CGPoint, imageRect: CGRect) {
    let point = normalizedOriginalPoint(for: location, imageRect: imageRect)
    if activeStroke == nil {
      activeStroke = ScreenshotAnnotationStroke(
        tool: selectedTool,
        points: selectedTool == .redBox ? [point, point] : [point]
      )
      return
    }
    guard var current = activeStroke else { return }
    switch current.tool {
    case .redBox:
      if current.points.count >= 2 {
        current.points[1] = point
      } else {
        current.points.append(point)
      }
    case .yellowHighlighter:
      if let last = current.points.last {
        let dx = point.x - last.x
        let dy = point.y - last.y
        if hypot(dx, dy) >= 0.004 {
          current.points.append(point)
        }
      } else {
        current.points.append(point)
      }
    }
    activeStroke = current
  }

  private func handleCanvasDragEnded(location: CGPoint, imageRect: CGRect) {
    handleCanvasDragChanged(location: location, imageRect: imageRect)
    guard let finished = activeStroke else { return }
    activeStroke = nil

    switch finished.tool {
    case .redBox:
      let rect = finished.normalizedBoundingRect
      if rect.width >= 0.015 || rect.height >= 0.015 {
        strokes.append(finished)
      }
    case .yellowHighlighter:
      if !finished.points.isEmpty {
        strokes.append(finished)
      }
    }
  }

  private func paddedNormalizedCropRect(from rect: CGRect) -> CGRect {
    let marginX = max(0.04, rect.width * 0.12)
    let marginY = max(0.04, rect.height * 0.12)
    let expanded = CGRect(
      x: rect.minX - marginX,
      y: rect.minY - marginY,
      width: rect.width + marginX * 2,
      height: rect.height + marginY * 2
    )
    return ScreenshotAnnotationRenderer.clampedNormalizedRect(expanded)
  }

  private func renderAnnotatedImage() -> (image: UIImage, pngData: Data)? {
    guard let rendered = ScreenshotAnnotationRenderer.renderAnnotatedPNG(
      sourceImage: image,
      cropRect: cropNormalizedRect,
      strokes: strokes
    ) else {
      showFeedback("生成标注图片失败，请重试", isError: true)
      return nil
    }
    return rendered
  }

  private func copyAnnotatedImageToPasteboard() {
    guard let rendered = renderAnnotatedImage() else { return }
    UIPasteboard.general.setItems([[UTType.png.identifier: rendered.pngData]], options: [:])
    showFeedback("已复制图片到剪贴板", isError: false)
  }

  private func saveAnnotatedImageToFiles() {
    guard let rendered = renderAnnotatedImage() else { return }
    exportDocument = PNGImageExportDocument(pngData: rendered.pngData)
    exportFileName = Self.makeExportFileName()
    isExportingPNG = true
  }

  private func shareViaSystemSheet() {
    guard let rendered = renderAnnotatedImage() else { return }
    activeSharePayload = RenderedSharePayload(image: rendered.image)
  }

  private func showFeedback(_ message: String, isError: Bool) {
    feedbackDismissTask?.cancel()
    withAnimation(VeilMotion.control) {
      feedbackBanner = (message, isError)
    }
    feedbackDismissTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(2.2))
      guard !Task.isCancelled else { return }
      withAnimation(VeilMotion.dismiss) {
        feedbackBanner = nil
      }
      feedbackDismissTask = nil
    }
  }

  private static func makeExportFileName() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return "Veil-Screenshot-\(formatter.string(from: Date())).png"
  }
}

private struct ActivityShareSheetRepresentable: UIViewControllerRepresentable {
  let activityItems: [Any]

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    if let popover = controller.popoverPresentationController {
      let scene = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first
      let anchorView = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
      popover.sourceView = anchorView
      if let anchorView {
        popover.sourceRect = CGRect(
          x: anchorView.bounds.midX,
          y: anchorView.bounds.maxY - 64,
          width: 1,
          height: 1
        )
      }
      popover.permittedArrowDirections = [.down]
    }
    return controller
  }

  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
